# 2. Requirements

[← Problem statement](01-problem-statement.md) · [Back to README](../README.md) · [Next: Capacity estimation →](03-capacity-estimation.md)

## Functional requirements

1. Consume driver pings, driver status changes, fare quotes and ride requests from regional Kafka.
2. Map every event to an H3 cell.
3. For every cell, continuously compute:
   - **available drivers**: distinct drivers whose latest state in the window is `AVAILABLE` and whose latest location is in the cell;
   - **quoting riders**: distinct riders who requested a fare quote with pickup in the cell;
   - **ride requests**: distinct ride requests (by request ID) with pickup in the cell.
4. Serve the latest values per cell to:
   - the pricing service, with very low read latency;
   - the mobile gateway, for driver heatmaps.
5. Keep history and make it possible to answer: **which supply and demand values were used for quote X?**

## Non-functional requirements

| Property | Target |
| --- | --- |
| Freshness (event → value available to pricing) | p99 < 30 s, hard limit 60 s |
| Pricing read latency | Single-digit milliseconds at ~1M reads/s at peak (a quote may read a cell plus its neighbours) |
| Accuracy | Within a few percent; very late events may be dropped; **no double-counting** |
| Availability | ≥ 99.9%, isolated per region; pricing degrades gracefully (last known values ≤ 5 min, then no surge) |
| Scale | ~600K events/s at global peak, ~10,000 cities, a few million active cells |
| Auditability | Every published value is versioned by window and retained |
| Cost | No cross-region traffic on the hot path; avoid storing raw input twice |

## Output contract

Every later design decision follows from this contract.

> For each **H3 cell (resolution 8)**, a **1-minute event-time sliding window, emitted every 15 seconds**, containing:
>
> `cell`, `window_end`, `available_drivers`, `quoting_riders`, `ride_requests`

## Out of scope

- The pricing algorithm itself (how supply and demand turn into a multiplier).
- Ingestion from mobile devices (already in Kafka).
- Forecasting future demand (a separate ML system that can consume the same output).
- The mobile push channel (owned by the gateway team).
