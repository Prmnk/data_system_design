# Real-Time Geo Supply & Demand with Apache Flink

A system design case study: compute **supply (available drivers) and demand (riders asking for rides) per geographic cell, continuously, for every city of a global ride-hailing platform**, and serve it to a pricing service and to driver apps.

This is a practice design for system design preparation. The numbers are illustrative, and the design is not a description of any company's production system.

---

## Problem

> A ride-hailing company wants to show riders and drivers how busy each area of a city is, in near real time, and feed the same signal into dynamic pricing.
>
> Design a system that computes **supply and demand per geographic area, continuously, across all cities**, and makes it available to the pricing service and to driver apps.

The solution states its assumptions up front ([Problem statement and assumptions](docs/01-problem-statement.md)), then works through requirements, estimation, design, failure handling and operations. The hard parts are stream processing correctness (deduplication, event time, late data), state and fault tolerance, hot keys, serving at very high read QPS, and multi-zone / multi-region resilience.

---

## Design at a glance

```mermaid
flowchart LR
    subgraph Apps["Mobile apps"]
        DA["Driver app<br/>ping every ~4 s"]
        RA["Rider app<br/>quotes, requests"]
    end

    GW["Mobile gateway"]

    subgraph K["Regional Kafka (input)"]
        P["driver-pings"]
        ST["driver-status"]
        Q["fare-quotes"]
        R["ride-requests"]
    end

    subgraph F["Flink (regional)"]
        SJ["Supply job<br/>dedupe per driver,<br/>count per cell"]
        DJ["Demand job<br/>distinct riders and<br/>requests per cell"]
    end

    subgraph O["Regional Kafka (output, compacted, key = cell)"]
        CS["cell-supply"]
        CD["cell-demand"]
    end

    PR["Pricing service<br/>in-memory map per cell"]
    HM["Heatmap API"]
    LAKE["Data lake<br/>history and audit"]

    DA --> GW
    RA --> GW
    GW --> P & ST & Q & R
    P --> SJ
    ST --> SJ
    Q --> DJ
    R --> DJ
    SJ --> CS
    DJ --> CD
    O --> PR
    O --> HM
    O --> LAKE
    HM -->|"heatmap for driver apps"| GW
```

**Output contract:** for each H3 cell (resolution ~8), a **1-minute sliding window updated every 15 seconds**, containing: available drivers (distinct by driver), quoting riders (distinct by rider), ride requests (distinct by request ID), and the window end time.

---

## Key decisions

| Decision | Choice | Why |
| --- | --- | --- |
| Area model | H3 hexagonal cells, resolution ~8 | Uniform neighbours, cheap k-ring lookups, open-source library |
| Window | 1-minute sliding window, 15 s slide, event time | Matches the "per-minute picture, updated every 15–30 s" requirement |
| Supply dedupe | Two stages: latest state per driver per window, then re-key by cell | Drivers move between cells; counting per cell alone double-counts |
| Demand dedupe | Single stage: `COUNT DISTINCT` per cell | Retries of one request share a cell, so dedupe and count collapse into one shuffle |
| Engine | Apache Flink | Event-time windows and watermarks, large keyed state, checkpointed exactly-once state at this throughput |
| Serving for pricing | Compacted topic → in-memory map inside pricing | ~1M reads/s with single-digit ms; zero network hops; built-in "last known value" fallback |
| Serving for apps | Heatmap API over the same topics | App reads are far fewer and tolerate ~1 minute staleness |
| State backend | Heap for this job (small, short-lived state); RocksDB as platform default | ~3–4 GB global state, cleared as windows close |
| Zone resilience | Two identical jobs in different zones writing idempotent upserts | No restart gap on zone loss; no cross-zone shuffle traffic |
| Region resilience | Independent stack per region; traffic shifts on region loss | State covers ~70 s, so a new region rebuilds correct signals within one window |

---

## Contents

| # | Document | What it covers |
| --- | --- | --- |
| 1 | [Problem statement and assumptions](docs/01-problem-statement.md) | The problem and the assumptions the design is built on |
| 2 | [Requirements](docs/02-requirements.md) | Functional, non-functional, output contract, out of scope |
| 3 | [Capacity estimation](docs/03-capacity-estimation.md) | Throughput, storage, cells, partitions, state size |
| 4 | [High-level design](docs/04-high-level-design.md) | Components, data flow, APIs, schemas |
| 5 | [Stream processing design](docs/05-stream-processing.md) | Supply and demand pipelines, windows, watermarks, late data |
| 6 | [Storage and serving](docs/06-storage-and-serving.md) | Output topics, pricing read path, heatmap API, history and audit |
| 7 | [Scaling and hot spots](docs/07-scaling-and-hot-spots.md) | Partitioning, parallelism, skew, salting, split distinct aggregation |
| 8 | [Fault tolerance](docs/08-fault-tolerance.md) | Checkpoints, recovery, state backends, exactly-once |
| 9 | [Multi-zone and multi-region](docs/09-multi-zone-multi-region.md) | Zone loss, region loss, capacity headroom |
| 10 | [Operations](docs/10-operations.md) | SLOs, metrics, alerts, deployments, upgrades, cost |
| 11 | [Trade-offs and alternatives](docs/11-trade-offs.md) | What else was considered and why it lost |
| 12 | [Summary and extensions](docs/12-summary-and-extensions.md) | The design in brief, what changes at 10x, extensions |

**Code**
- [`sql/`](sql/) – Flink SQL for sources, the supply job, the demand job and sinks
- [`schemas/`](schemas/) – Avro schemas for input events and output records

---

## Tech referenced

Apache Kafka, Apache Flink (SQL and DataStream), Uber H3 (geospatial indexing), Apache Avro, Kubernetes with the Flink Kubernetes Operator, object storage (S3) for checkpoints, a data lake table format (Hudi/Iceberg/Delta) for history.
