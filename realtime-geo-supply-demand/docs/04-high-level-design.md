# 4. High-level design

[← Capacity estimation](03-capacity-estimation.md) · [Back to README](../README.md) · [Next: Stream processing →](05-stream-processing.md)

Design the logical components first, then choose technology against the requirements.

## Logical components

```mermaid
flowchart LR
    IN["Input streams<br/>pings, status,<br/>quotes, requests"]
    GEO["Geo-tagging<br/>lat/lng → H3 cell"]
    S1["Supply stage 1<br/>latest state<br/>per driver per window"]
    S2["Supply stage 2<br/>count available<br/>drivers per cell"]
    D1["Demand<br/>distinct riders and<br/>requests per cell"]
    PUB["Publish<br/>latest value per cell"]
    SERVE["Serving<br/>pricing, heatmap"]
    HIST["History and audit"]

    IN --> GEO
    GEO -->|"keyed by driver"| S1
    S1 -->|"re-keyed by cell"| S2
    GEO -->|"keyed by cell"| D1
    S2 --> PUB
    D1 --> PUB
    PUB --> SERVE
    PUB --> HIST
```

| Component | Responsibility | Keyed by | State |
| --- | --- | --- | --- |
| Geo-tagging | Parse events, compute H3 cell from pickup / driver location | none | none |
| Supply stage 1 | Keep each driver's **latest** cell and status per window | driver ID | one row per (window, driver) |
| Supply stage 2 | Count drivers whose latest status is `AVAILABLE` per cell | H3 cell | one counter per (window, cell) |
| Demand | Count distinct riders (quotes) and distinct request IDs (requests) per cell | H3 cell | sets of IDs per (window, cell) |
| Publish | Write the latest value per cell, versioned by window end | H3 cell | none |
| Serving | Pricing in-memory map; heatmap API | – | latest value per cell |
| History | Append every window's result for analysis and audit | – | lake tables |

## Technology choices

| Component | Choice | Reasoning |
| --- | --- | --- |
| Input | Existing regional Kafka topics | Already there; no new ingestion |
| Processing | Apache Flink (SQL, with DataStream for anything SQL can't express) | Event-time windows and watermarks; large keyed state; checkpointed state with Kafka offsets; proven at ~100K+ events/s per job |
| Output transport | Kafka, **compacted** topics keyed by cell | Decouples processing from many consumers; compaction keeps only the latest value per cell; consumers can bootstrap by reading the topic from the start |
| Pricing serving | In-memory map inside each pricing instance, fed by the output topics | ~2M reads/s at single-digit ms; no network hop; last known value is always present |
| Heatmap serving | Small read service over the same topics (in-memory or a KV store) | App reads tolerate ~1 min staleness; owned API for the gateway |
| History | Kafka → lake table (Hudi/Iceberg/Delta), partitioned by date/hour/region | Cheap, queryable history for modelling and audit |
| Orchestration | Flink Kubernetes Operator, application mode (one cluster per job) | Isolation between jobs; declarative upgrades with savepoints |

## End-to-end data flow

```mermaid
sequenceDiagram
    autonumber
    participant D as Driver app
    participant G as Mobile gateway
    participant K as Kafka (input)
    participant F as Flink supply job
    participant O as Kafka (cell-supply)
    participant P as Pricing service
    participant R as Rider app

    D->>G: location ping (driver_id, lat, lng, status, ts)
    G->>K: produce to driver-pings (key = driver_id)
    K->>F: consume
    Note over F: map to H3 cell<br/>keep latest state per driver per window<br/>re-key by cell, count available drivers
    F->>O: upsert (key = cell, window_end, available_drivers)
    O->>P: consume, update in-memory map
    R->>G: request fare quote
    G->>P: price(pickup cell)
    Note over P: read cell + neighbours from memory<br/>check freshness (window_end age)
    P-->>R: fare (with or without surge)
```

## APIs

**Pricing (in-process library, no network call)**

```text
SignalsCache.get(cell_id) -> CellSignal | null
SignalsCache.getRing(cell_id, k) -> list<CellSignal>

CellSignal {
  cell_id            string   // H3 index
  window_end         timestamp
  available_drivers  int
  quoting_riders     int
  ride_requests      int
  age_seconds        int      // now - window_end, computed on read
}
```

Pricing applies its own freshness rule: use the value if `age_seconds ≤ 60`; if older, keep using it for up to 5 minutes; after that, treat the cell as "no surge".

**Heatmap (HTTP, called by the mobile gateway)**

```http
GET /v1/signals?city_id=blr&resolution=8
GET /v1/signals?cells=88618c4a1bfffff,88618c4a13fffff
GET /v1/signals/ring?cell=88618c4a1bfffff&k=2
```

```json
{
  "window_end": "2026-11-15T19:45:15Z",
  "cells": [
    { "cell": "88618c4a1bfffff", "available_drivers": 14, "quoting_riders": 61, "ride_requests": 9 }
  ]
}
```

A city snapshot is cached for a few seconds at the API layer; thousands of drivers in a city share the same response.

**Audit (batch / SQL over the lake)**

```sql
SELECT * FROM cell_signals_history
WHERE cell = :cell AND window_end <= :quote_time
ORDER BY window_end DESC LIMIT 1;
```

Pricing also logs the `window_end` it used with each quote, so audit is a direct lookup.

## Data model

See [`schemas/`](../schemas/) for full Avro schemas.

| Topic | Key | Value | Cleanup |
| --- | --- | --- | --- |
| `driver-pings` (input) | driver_id | driver_id, lat, lng, status, event_time | delete, short retention |
| `driver-status` (input) | driver_id | driver_id, lat, lng, status, event_time | delete |
| `fare-quotes` (input) | rider_id | quote_id, rider_id, pickup lat/lng, event_time | delete |
| `ride-requests` (input) | rider_id | request_id, rider_id, pickup lat/lng, event_time | delete |
| `cell-supply` (output) | cell | cell, window_end, available_drivers | **compact** |
| `cell-demand` (output) | cell | cell, window_end, quoting_riders, ride_requests | **compact** |

**Why two output topics, not one:** if the supply and demand jobs both upserted the same key in one topic, each write would overwrite the other job's fields. Two topics keyed by cell keep each job's output intact; consumers merge them per cell in memory.
