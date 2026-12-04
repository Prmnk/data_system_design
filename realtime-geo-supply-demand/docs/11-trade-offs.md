# 11. Trade-offs and alternatives

[← Operations](10-operations.md) · [Back to README](../README.md) · [Next: Summary and extensions →](12-summary-and-extensions.md)

## Processing engine

| Option | Strengths | Weaknesses | Verdict |
| --- | --- | --- | --- |
| **Apache Flink** | Event-time windows, watermarks, large keyed state, checkpointed exactly-once state, SQL and DataStream APIs, proven at very high throughput | Operational complexity; JVM tuning | **Chosen** |
| Kafka Streams | Library, no cluster to run; good Kafka integration | State in local RocksDB + changelog topics; rebalancing large state is slow; scaling tied to partitions | Viable for smaller scale |
| Spark Structured Streaming | Familiar to batch teams; unified with batch | Micro-batch latency; weaker event-time/state ergonomics for this pattern | Acceptable for 30 s freshness, but less natural |
| Python-native engines (e.g. Bytewax) | Simple for Python/ML teams | Lower throughput per core; less mature state recovery at this size | Better for smaller, Python-heavy use cases |
| Custom consumers + Redis counters | Simple to start | You reimplement windows, dedupe, late data, recovery, exactly-once | Not worth it at this scale |

## Windowing

| Option | Verdict |
| --- | --- |
| **Sliding 60 s / 15 s, event time** | **Chosen.** Matches the refresh requirement |
| Tumbling 60 s | Updates once a minute; too slow |
| Tumbling 15 s, sum the last 4 in the consumer | Cheaper (no 4x window fan-out), but **distinct counts can't be summed** across buckets (a driver in 3 buckets would count 3 times). Works only with mergeable sketches (HyperLogLog) for approximate distinct counts |
| Non-windowed updating aggregate (retractions) | Continuous, but silent drivers never leave without explicit offline events; unbounded state |

## Distinct counting

| Option | Verdict |
| --- | --- |
| **Exact `COUNT DISTINCT` with split distinct aggregation** | **Chosen.** State is small enough (~GBs) |
| HyperLogLog sketches | ~1–2% error, tiny fixed memory, mergeable across windows and regions. Good fallback if state grows or for tumbling-bucket designs |

## Serving

| Option | Verdict |
| --- | --- |
| **Compacted topic → in-memory map in pricing** | **Chosen.** Fastest; no dependency on the request path; fallback built in |
| Redis / KV store | Adds a network hop and a dependency; useful if consumers can't hold data in memory |
| OLAP (Pinot/Druid) | Excellent for dashboards and ad-hoc queries; not for ~2M point lookups/s on the request path |
| Flink queryable state | Couples serving availability to the Flink job; deprecated in recent Flink versions |

## State backend

| Option | Verdict |
| --- | --- |
| **Heap** | **Chosen for this job:** small, short-lived state; no serialization cost |
| RocksDB | Platform default; switch if state or GC pressure grows |

## Zone resilience

| Option | Verdict |
| --- | --- |
| One job across zones, restart on failure | Cheaper compute; 30–90 s gap; constant cross-zone shuffle cost |
| **Two copies, one per zone, both active** | **Chosen.** No gap, in-zone shuffles, safe because output is idempotent; 2x compute |

## Lambda vs Kappa

- **Kappa (chosen):** one streaming path. To fix a bug or backfill, replay the input from Kafka (or the lake) through the new job version.
- **Lambda:** a parallel batch path to correct streaming results. Unnecessary here: approximate results are acceptable, and history is recomputable from the lake if a model needs exact numbers.

## Area model

| Option | Verdict |
| --- | --- |
| **H3 hexagons** | **Chosen.** Every neighbour is the same distance; clean k-ring smoothing; multiple resolutions |
| Geohash (squares) | Neighbours at different distances (edge vs corner); boundary artefacts |
| Admin zones / polygons | Uneven sizes; expensive point-in-polygon lookups |
