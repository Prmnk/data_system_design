# 3. Capacity estimation

[← Requirements](02-requirements.md) · [Back to README](../README.md) · [Next: High-level design →](04-high-level-design.md)

## Input throughput (global peak)

| Stream | Events/s at peak | Size | Throughput |
| --- | --- | --- | --- |
| Driver pings (incl. status) | 250,000 | ~500 B | 125 MB/s |
| Fare quotes | 300,000 | ~500 B | 150 MB/s |
| Ride requests | 25,000 | ~500 B | 12.5 MB/s |
| **Total** | **~575,000** | | **~290 MB/s (~2.3 Gbit/s)** |

**Per day:** peak lasts only a few hours; average is ~⅓ of peak.

`290 MB/s ÷ 3 × 86,400 s ≈ 8.4 TB/day` of raw input, before Kafka replication.

This input already lives in Kafka. **We don't store it again.** The interesting point is that the output is tiny by comparison: millions of events per minute collapse into a few numbers per cell.

## Cells

- ~10,000 cities, each with thousands of resolution-8 cells, but most land is empty.
- Assume **~3–5 million active cells** globally at peak.

## Output volume

- Each window emits one record per active cell per metric group (supply, demand).
- Worst case: 5M cells × 2 records ÷ 15 s ≈ **~670K small writes/s globally** if every cell changes every slide.
- Realistically far fewer: many cells don't change, and only cells with activity emit. Plan for **~100K–300K writes/s globally**, split across regions.
- Record size ~60–100 bytes → output is **tens of MB/s at most**, about 10x smaller than input.

## Partitions

- Rule of thumb: ~10 MB/s per partition comfortably.
- Global input 290 MB/s → **≥ 30 partitions** minimum. Per region it's a fraction of that.
- Provision for parallelism and growth, not just throughput: **64–128 partitions per input topic per large region**, so Flink can run with parallelism 64–128 and headroom for 2x growth.
- Output topics (`cell-supply`, `cell-demand`): partitioned by cell, compacted, ~32–64 partitions per region.

## Pricing reads

- 300K quotes/s at peak; each may read the pickup cell plus its 6 neighbours (k-ring 1) → up to **~2M cell reads/s globally**.
- That rules out a remote database call per read on the hot path. → in-memory map inside pricing (see [Storage and serving](06-storage-and-serving.md)).

## Flink state

| State | Estimate |
| --- | --- |
| Supply window dedupe: 1M drivers × 4 overlapping windows (60 s / 15 s) × ~150 B | ~0.6 GB |
| Demand distinct sets: ~5M distinct quoting riders per minute × 4 windows × ~80 B | ~1.6 GB |
| Request IDs (fewer) + per-cell counters | < 1 GB |
| **Total (global)** | **~3–4 GB** |

Spread over 64–128 subtasks per region → **tens of MB per subtask**. State only lives for a window's lifetime (~70 s including watermark delay).

## Compute (rough)

- A Flink slot handles tens of thousands of simple events/s with keyed state.
- ~575K events/s globally, with ~4x window fan-out on sliding windows → a few hundred slots globally, spread across regions, ×2 for the hot-standby design in [Multi-zone and multi-region](09-multi-zone-multi-region.md).
