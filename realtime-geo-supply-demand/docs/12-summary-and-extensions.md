# 12. Summary and extensions

[← Trade-offs](11-trade-offs.md) · [Back to README](../README.md)

## Summary

Every region runs an independent stack. Driver pings, status changes, fare quotes and ride requests arrive in regional Kafka. Two Flink jobs turn them into per-cell signals on a 1-minute event-time sliding window that refreshes every 15 seconds.

- **Supply** is computed in two stages: each driver's latest state per window (keyed by driver), then a count of available drivers per H3 cell (keyed by cell). This prevents drivers who cross cell boundaries from being counted twice, drops drivers who start a trip, and removes drivers who stop pinging.
- **Demand** is a single stage: distinct riders (quotes) and distinct request IDs (requests) per cell. Retries and repeated quotes always fall in the same cell, so deduplication and counting happen in one shuffle.

Results are published as idempotent upserts to two compacted topics keyed by cell. Pricing instances load them into an in-memory map, which serves ~2M reads/s with no network hop and keeps the last known value if processing stops. A heatmap service serves driver apps, and every window is appended to the lake for history and audit.

Freshness is ~25–30 seconds end to end (15 s slide + 10 s watermark delay + processing). Two identical copies of each job run in different zones, so a zone loss has no recovery gap. A region loss is absorbed by a neighbouring region within about one window, because state only covers ~70 seconds.

## What changes at 10x

| Pressure | Change |
| --- | --- |
| 10x events | More input partitions and higher parallelism (savepoint restart); split jobs by city group within a region |
| Distinct-count state grows | HyperLogLog sketches instead of exact sets (~1–2% error, fixed memory, mergeable) |
| State or GC pressure | RocksDB state backend with incremental checkpoints |
| Finer resolution (res 9, ~7x cells) | Larger output topics; pricing subscribes only to its cities' partitions, or moves to a dedicated key-value store |
| More consumers | Fan out from the compacted topics; nothing upstream changes |

## Extensions

- **Smoothing:** combine each cell with its H3 neighbours (k-ring) and with previous windows to avoid surge flicker at cell boundaries.
- **Forecasting:** predict demand 5–15 minutes ahead from the same history, and publish it alongside the live signal.
- **Per-product signals:** separate supply and demand for economy, premium and delivery, by adding the product to the key.
- **Multi-resolution output:** resolution 7 for city overviews, resolution 9 for dense downtowns.
- **Privacy:** publish aggregates only, never individual driver locations, and suppress cells with very small counts in the heatmap.
