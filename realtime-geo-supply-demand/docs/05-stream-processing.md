# 5. Stream processing design

[← High-level design](04-high-level-design.md) · [Back to README](../README.md) · [Next: Storage and serving →](06-storage-and-serving.md)

## 5.1 Why supply needs two stages

A driver pings ~15 times a minute and can cross a cell boundary inside one window. Counting distinct drivers per cell directly would count that driver in **both** cells.

```mermaid
flowchart LR
    subgraph W["One 60 s window"]
        direction LR
        p1["ping 19:44:20<br/>cell A, AVAILABLE"]
        p2["ping 19:44:40<br/>cell A, AVAILABLE"]
        p3["ping 19:45:00<br/>cell B, AVAILABLE"]
    end
    W --> X["Naive count per cell:<br/>A = 1, B = 1<br/>(driver counted twice)"]
    W --> Y["Latest state per driver first:<br/>driver → cell B<br/>A = 0, B = 1 (correct)"]
```

So the supply pipeline is:

1. **Stage 1, keyed by driver ID:** for each window, keep only the driver's **latest** event (cell and status).
2. **Re-key by cell** (a network shuffle).
3. **Stage 2, keyed by cell:** count drivers whose latest status is `AVAILABLE`.

The input topics are already partitioned by driver ID, so stage 1 doesn't need an extra re-key at the source. The only shuffle that changes the grouping is between stage 1 and stage 2.

**Status changes come for free:** a driver who goes from `AVAILABLE` to `ON_TRIP` at 19:44:50 has `ON_TRIP` as their latest state, so they drop out of supply in that window.

**Drivers who stop pinging** (app killed, no network) have no rows in later windows, so they disappear from supply automatically. No time-to-live logic is needed.

## 5.2 Why demand needs only one stage

- **Ride requests:** apps retry, so the same request ID can arrive several times. But every retry has the **same pickup location**, so the duplicates always land in the **same cell**. `COUNT(DISTINCT request_id)` per cell dedupes and counts in one step, with one shuffle (by cell) instead of two.
- **Fare quotes:** a rider refreshing the app ten times in a minute is one unit of demand, not ten. `COUNT(DISTINCT rider_id)` per cell.

**General rule:** if the dedupe key can't move between groups, dedupe and aggregation collapse into a single step.

**Product decision to state explicitly:** a rider who moves their pickup pin across two cells in the same minute counts as demand in both. That reflects intent in both areas. If pricing wants one cell per rider, apply the supply-style two-stage dedupe on rider ID instead.

## 5.3 Physical pipeline

```mermaid
flowchart LR
    subgraph SUP["Supply job"]
        direction LR
        A1["Kafka source<br/>driver-pings + driver-status"] --> A2["parse, H3 cell<br/>(chained, no shuffle)"]
        A2 -->|"shuffle by driver_id"| A3["window dedupe<br/>keep latest per driver"]
        A3 -->|"shuffle by cell"| A4["window count<br/>status = AVAILABLE"]
        A4 --> A5["upsert sink<br/>cell-supply"]
    end
```

```mermaid
flowchart LR
    subgraph DEM["Demand job"]
        direction LR
        B1["Kafka source<br/>fare-quotes + ride-requests"] --> B2["parse, H3 cell,<br/>union with kind column"]
        B2 -->|"shuffle by cell"| B3["window aggregate<br/>COUNT DISTINCT rider_id (quotes)<br/>COUNT DISTINCT request_id (requests)"]
        B3 --> B4["upsert sink<br/>cell-demand"]
    end
```

Operators between shuffles are **chained** into one task (same thread, no serialization). Each `keyBy` / `GROUP BY` / `PARTITION BY` breaks the chain and costs a network shuffle; that's also where hot keys cause skew.

## 5.4 Windows

- **Type:** sliding (`HOP`) window, size 60 s, slide 15 s.
- **Cost:** every event belongs to `60 / 15 = 4` windows, so window state and work are ~4x a tumbling window. Acceptable at this state size (see [Capacity estimation](03-capacity-estimation.md)).
- **Why not tumbling 60 s:** results would update only once a minute, breaking the 15–30 s refresh requirement.
- **Why not session windows:** sessions are per-key bursts of activity; we need fixed, aligned time slices per cell.

## 5.5 Event time and watermarks

All windows use **event time** (when the ping or quote happened), not processing time, so a backlog or replay produces the same answer as live processing.

- **Watermark:** at each source partition, `max event time seen − 10 s`. It tells the job "no more events older than this are expected."
- A window `[t, t + 60 s)` fires when the watermark passes `t + 60 s`, about **10 s after the window ends**.
- Downstream operators use the **minimum** watermark across their inputs.

```mermaid
flowchart LR
    E["Event at 19:46:10<br/>arrives"] --> WM["Watermark becomes<br/>19:46:00"]
    WM --> FIRE["Window 19:45:00–19:46:00<br/>fires and emits"]
    LATE["Event from 19:45:40<br/>arrives after this"] --> DROP["Late: dropped<br/>(counted in drop-rate metric)"]
```

**Freshness budget:** ~15 s slide + ~10 s watermark delay + a few seconds processing and publish ≈ **25–30 s** end to end. A larger lateness tolerance improves accuracy but breaks freshness; 10 s is the balance point.

## 5.6 Late, idle and bad-clock data

| Situation | Effect | Handling |
| --- | --- | --- |
| Event older than the watermark | Its window has already fired | Dropped (Flink SQL default). Track drop rate; if it rises, revisit the 10 s bound |
| A Kafka partition gets no data (quiet city at 4 AM) | Its watermark never advances; the downstream minimum stalls; **no window fires anywhere** | Source idle timeout (`table.exec.source.idle-timeout`, e.g. 30 s) so idle partitions are ignored |
| Device clock far in the future | Pushes the watermark ahead; correct events look late and get dropped | Use gateway receive time as event time, or clamp event times more than a few seconds ahead of receive time |
| Duplicate events (producer retry) | Would inflate counts | Dedupe by driver (supply) and by rider / request ID (demand) |

## 5.7 Alternative: non-windowed, updating aggregation

Dedupe with `ROW_NUMBER() OVER (PARTITION BY driver_id ORDER BY event_time DESC)` (no window), then `GROUP BY cell`. Flink produces an **updating** stream: when a driver moves, it retracts them from the old cell and adds them to the new one.

- **Pro:** updates continuously, not every 15 s.
- **Con:** drivers who go silent never leave unless explicit offline events arrive, because state expiry (TTL) does **not** emit retractions. Also unbounded per-driver state that must be expired.
- **Verdict:** the windowed design is simpler and matches the requirement. See [Trade-offs](11-trade-offs.md).

The SQL for both jobs is in [`sql/`](../sql/).
