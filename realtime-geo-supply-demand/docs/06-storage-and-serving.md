# 6. Storage and serving

[← Stream processing](05-stream-processing.md) · [Back to README](../README.md) · [Next: Scaling and hot spots →](07-scaling-and-hot-spots.md)

Different consumers have very different access patterns, so publish once to Kafka and fan out to a store that fits each consumer.

```mermaid
flowchart LR
    F["Flink jobs"] --> CS["cell-supply<br/>(compacted)"]
    F --> CD["cell-demand<br/>(compacted)"]

    CS --> PM["Pricing instances<br/>in-memory map"]
    CD --> PM
    CS --> HS["Heatmap service<br/>in-memory or KV"]
    CD --> HS
    HS --> GW["Mobile gateway"]
    CS --> LK["Lake writer"]
    CD --> LK
    LK --> LT["cell_signals_history<br/>(lake table)"]
    LT --> OL["Optional: OLAP store<br/>(Pinot/Druid) for dashboards"]
```

## 6.1 Output topics

- Two compacted topics, keyed by cell: `cell-supply` and `cell-demand`.
- **Compaction** keeps the latest record per key, so the topic size is bounded by the number of active cells (a few million records), not by time.
- Every record carries `window_end`, which acts as a version: consumers ignore a record older than the one they already hold (protects against out-of-order delivery after a failover).
- The upsert sink means **rewrites are idempotent**: replaying a window after a restart, or two jobs writing the same window, produces the same final value.

## 6.2 Pricing read path

**Requirement:** up to ~2M cell reads/s globally at single-digit ms, on the rider's request path.

**Design:** every pricing instance consumes the output topics for its region and keeps a map `cell → CellSignal` in memory.

- **Size:** a few million cells × ~100 bytes ≈ a few hundred MB per instance. Fits comfortably. A pricing instance can also subscribe only to the partitions for the cities it serves.
- **Bootstrap:** on start-up, read the compacted topics from the beginning to rebuild the map, then follow live updates. Mark the instance ready only once it has caught up.
- **Reads:** a hash lookup, microseconds, no network hop. A quote reads the pickup cell plus its H3 neighbours (k-ring) for smoothing.
- **Freshness enforcement:** `age = now − window_end`.
  - `age ≤ 60 s`: use as is.
  - `60 s < age ≤ 5 min`: keep using the last known value, emit a staleness metric.
  - `age > 5 min` or cell missing: no surge for that cell.
- **Fallback is built in:** if the Flink jobs stop, the map still holds the last values. Pricing never blocks on this system.

**Alternatives for the pricing path**

| Option | Verdict for pricing |
| --- | --- |
| In-memory map from compacted topic | **Chosen.** Fastest, no extra infrastructure, natural fallback |
| Redis / KV store (Cassandra, ScyllaDB, DynamoDB) | Viable; adds a network hop and a dependency with its own failure modes on the request path. Good choice if consumers can't hold the data in memory |
| OLAP store (Pinot, Druid) | Great for aggregate and analytical queries; not the right tool for ~2M point lookups/s at single-digit ms on the request path |

## 6.3 Heatmap serving

- A small heatmap service consumes the same topics into memory (or a KV store) and serves `GET /v1/signals?city_id=…`.
- Responses are per city, cached for ~5 s at the service and gateway, since thousands of drivers in a city share the same picture.
- Driver apps refresh every 15–30 s; the read volume is a small fraction of pricing reads.

## 6.4 History and audit

- A lake writer (a Flink job or Kafka Connect sink) appends every record to `cell_signals_history`, partitioned by `region / date / hour`.
- Pricing logs the `window_end` it used for each quote (with the quote ID). Audit = join the quote log with history on `(cell, window_end)`.
- **Append** to history (not upsert), so every published version is kept.
- Optional: load the history into an OLAP store for live dashboards (city operations, surge monitoring).
