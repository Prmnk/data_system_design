# 7. Scaling and hot spots

[← Storage and serving](06-storage-and-serving.md) · [Back to README](../README.md) · [Next: Fault tolerance →](08-fault-tolerance.md)

## 7.1 Partitioning and parallelism

| Layer | Partitioning | Size (large region) |
| --- | --- | --- |
| Input topics | By driver ID / rider ID (owned by the gateway team) | 64–128 partitions |
| Supply stage 1 | Shuffle by driver ID | parallelism 64–128 |
| Supply stage 2, demand aggregate | Shuffle by H3 cell | parallelism 64–128 |
| Output topics | By cell | 32–64 partitions |

- Source parallelism should not exceed the number of input partitions (extra source subtasks sit idle).
- Set Flink's **max parallelism** (number of key groups) generously, e.g. 4096, at job creation. It can't change later without losing state, and it caps how far the job can scale out.
- Within a large region, split by **city group** into several jobs so one oversized city can't slow the rest.

## 7.2 The hot cell problem

New Year's Eve: one cell around a venue gets 50x its normal traffic. Every event for that cell goes to the **same subtask** after the shuffle by cell. That subtask falls behind, backpressure spreads upstream, and **every** cell's freshness suffers, not just the hot one.

### Step 1: check whether it's really a bottleneck

- Stage 1 is keyed by **driver**, so it isn't hot.
- Stage 2 receives **one row per driver per window**, not every ping. Even a 50x cell is a few thousand rows per window, which one subtask handles easily.
- Demand is keyed by cell and sees raw quotes, so the demand aggregate is where a hot cell really bites.
- The more common failure is a hot cell sharing a subtask with several other busy cells.

### Step 2: if it's hot, salt correctly

Split the hot key into N sub-keys, aggregate each, then combine.

```mermaid
flowchart LR
    IN["Quotes for hot cell C"] --> SALT["sub-key = (C, hash(rider_id) mod 8)"]
    SALT --> P0["partial distinct count<br/>(C, 0)"]
    SALT --> P1["partial distinct count<br/>(C, 1)"]
    SALT --> P7["… (C, 7)"]
    P0 --> SUM["final: sum partials for C"]
    P1 --> SUM
    P7 --> SUM
```

- **Salt by `hash(distinct key) mod N`, not randomly.** Each rider always lands in the same sub-key, so partial distinct counts are **disjoint** and can be summed. Random salting would put the same rider in several sub-keys and double-count.
- **Flink SQL does this automatically** with split distinct aggregation:

```sql
SET 'table.optimizer.distinct-agg.split.enabled' = 'true';
SET 'table.optimizer.distinct-agg.split.bucket-num' = '1024';
```

- **Salt only what's hot.** Salting every cell multiplies state and work. In DataStream code, salt cells from a config list (airports, stadiums) or adaptively based on per-key rates.

### Step 3: reduce data before the shuffle

- **Local pre-aggregation / mini-batch:** combine rows on each upstream subtask before sending them across the network.

```sql
SET 'table.exec.mini-batch.enabled' = 'true';
SET 'table.exec.mini-batch.allow-latency' = '2 s';
SET 'table.exec.mini-batch.size' = '5000';
SET 'table.optimizer.agg-phase-strategy' = 'TWO_PHASE';
```

### Step 4: detect it early

- Consumer lag is a late signal.
- Better: Flink's per-subtask **backpressure** and **busy time** metrics, which point at the exact hot operator and subtask.
- Alert on skew: max subtask busy time vs median.

### Step 5: degrade gracefully

If freshness for some cells exceeds 60 s, pricing automatically uses last known values for those cells (see [Storage and serving](06-storage-and-serving.md)). Riders still get prices.

## 7.3 Growth levers

| Growth | Lever |
| --- | --- |
| More events per region | Add input partitions and raise parallelism (via savepoint restart) |
| More cities | Split jobs by city group; add regions |
| Finer resolution (res 9) | ~7x more cells: more output records and state; size the output topics and pricing memory accordingly |
| Longer windows | State grows linearly with window / slide; switch the state backend to RocksDB if heap pressure rises |
