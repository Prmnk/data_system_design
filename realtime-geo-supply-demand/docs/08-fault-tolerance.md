# 8. Fault tolerance

[← Scaling and hot spots](07-scaling-and-hot-spots.md) · [Back to README](../README.md) · [Next: Multi-zone and multi-region →](09-multi-zone-multi-region.md)

## 8.1 Checkpoints

A checkpoint is a consistent snapshot of every operator's state **and** the Kafka offsets, taken at the same logical point in the stream.

```mermaid
sequenceDiagram
    autonumber
    participant JM as JobManager (checkpoint coordinator)
    participant SRC as Kafka sources
    participant OP as Window operators
    participant SNK as Sinks
    participant S3 as Checkpoint storage (S3)

    JM->>SRC: trigger checkpoint 42
    SRC->>SRC: record Kafka offsets
    SRC->>OP: barrier 42 flows with the data
    Note over OP: aligned mode: wait for barrier 42<br/>on all inputs, then snapshot state
    OP->>S3: upload state (async)
    OP->>SNK: forward barrier 42
    SNK->>S3: snapshot sink state
    SRC-->>JM: ack 42
    OP-->>JM: ack 42
    SNK-->>JM: ack 42
    JM->>JM: checkpoint 42 complete,<br/>record pointer in HA store
```

- **Interval:** every 10–15 s. Shorter means less replay after a failure; the cost is small because state is small.
- **Aligned vs unaligned:** aligned (default) waits for the barrier on all inputs. Under backpressure that wait can time out; **unaligned checkpoints** let barriers overtake buffered data and store that in-flight data in the checkpoint, so checkpoints still complete. Enable unaligned checkpoints for this job, since hot cells can cause backpressure.
- **Storage:** S3 (regional, survives zone loss). Retain the last few checkpoints; clean up older ones automatically.

## 8.2 State backend

| | Heap backend | RocksDB backend |
| --- | --- | --- |
| Live state | Java objects in TaskManager memory | Files on local disk + memory cache |
| Access | Fastest, no serialization | Serializes every access |
| Limit | JVM heap (GC pauses, OOM risk) | Disk; hundreds of GB per TaskManager |
| Checkpoint | Full copy each time | Incremental (only new SST files) |

**Choice for this job: heap.** Total state is ~3–4 GB globally, tens of MB per subtask, and it only lives for a window's lifetime (~70 s). Heap avoids serialization on ~575K events/s and full checkpoints are cheap at this size.

**Risks and mitigation:** a hot cell can concentrate a large distinct set on one subtask (GC pauses, OOM). Mitigate with split distinct aggregation, monitor heap usage and GC pause time per subtask, and switch to RocksDB (a config change plus a savepoint restart) if they rise.

**Platform default: RocksDB**, with heap as an opt-in for measured, small-state jobs like this one.

## 8.3 Recovery after a TaskManager failure

```mermaid
sequenceDiagram
    autonumber
    participant TM1 as TaskManager (dies)
    participant JM as JobManager
    participant K8S as Kubernetes / Flink Operator
    participant TM2 as New TaskManager
    participant S3 as Checkpoint storage
    participant K as Kafka

    TM1--xJM: heartbeats stop
    JM->>JM: mark tasks failed,<br/>pick latest completed checkpoint (42)
    JM->>K8S: request replacement pod
    K8S->>TM2: start pod
    JM->>TM2: deploy tasks
    TM2->>S3: download state for its key groups (checkpoint 42)
    TM2->>K: seek to offsets stored in checkpoint 42
    TM2->>TM2: replay events since checkpoint 42,<br/>catch up to live
```

- If the **JobManager** dies, a standby JobManager takes over through leader election (Kubernetes HA) and reads the latest checkpoint pointer from the HA store.
- **Local recovery** (optional): a task restarting on a TaskManager that still holds a local copy of its state skips the S3 download.
- **Recovery time** ≈ pod scheduling + state restore + replay. With tens of MB per subtask and a 10–15 s checkpoint interval, expect roughly **30–90 s**, well inside pricing's 5-minute fallback.
- **During recovery**, pricing keeps using last known values. Riders see no difference.

## 8.4 Exactly-once

**Inside Flink:** state and Kafka offsets come from the same checkpoint. After recovery, every event after the checkpoint is replayed **once into the restored state**. Nothing is lost or counted twice in the aggregates.

**At the output:**

| Sink | Guarantee | How |
| --- | --- | --- |
| `cell-supply`, `cell-demand` (compacted, upsert by cell) | Effectively exactly-once | Replays rewrite the same `(cell, window_end)` value: **idempotent**. At-least-once delivery is enough |
| `cell_signals_history` (append) | Needs dedupe | Transactional Kafka sink (two-phase commit, consumers read committed) **or** dedupe on `(cell, window_end)` when writing to the lake |

Idempotent upserts avoid the latency of transactional sinks (transactions commit only on checkpoint, which would add up to one checkpoint interval to freshness).

## 8.5 Failure catalogue

| Failure | Blast radius | Detection | Mitigation |
| --- | --- | --- | --- |
| TaskManager pod dies | One job restarts | Heartbeat loss, restarts metric | Restore from checkpoint; hot standby job (see next doc) covers the gap |
| JobManager dies | One job | Leader election | Standby JobManager with HA |
| Checkpoints failing | Growing replay on next failure | Time since last successful checkpoint | Unaligned checkpoints; fix backpressure; alert after N failures |
| Kafka broker loss | Partitions move leaders | Under-replicated partitions | RF 3, min ISR 2, rack-aware placement |
| Hot cell | Freshness for co-located cells | Subtask busy time / backpressure | Split distinct aggregation, salting, mini-batch |
| Idle partition | All windows stall | Watermark lag | Source idle timeout |
| Bad deploy | Wrong or missing signals | Output sanity checks (sudden drop to zero), freshness alerts | Canary, rollback to previous savepoint |
| Pricing instance restart | That instance only | Readiness probe | Bootstrap map from compacted topic before taking traffic |
