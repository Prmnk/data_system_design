# 10. Operations

[← Multi-zone and multi-region](09-multi-zone-multi-region.md) · [Back to README](../README.md) · [Next: Trade-offs →](11-trade-offs.md)

## 10.1 SLOs

| SLI | Definition | SLO |
| --- | --- | --- |
| Freshness | `now − window_end` of the latest published record, per region, p99 | < 30 s for 99.9% of minutes |
| Coverage | Share of active cells with a record younger than 60 s | ≥ 99.5% |
| Completeness | Late-event drop rate | < 1% of events |
| Pricing staleness | Share of quotes priced with values older than 60 s | < 0.1% |
| Availability | Minutes where the region publishes fresh signals | ≥ 99.9% |

Alert on **error-budget burn rate** (fast burn: page; slow burn: ticket), not on single blips.

## 10.2 Key metrics

**Flink**
- Consumer lag (records and seconds) per source partition
- Watermark lag (`now − current watermark`) per operator
- Backpressure and busy time per subtask (skew detection: max vs median)
- Checkpoint duration, size, alignment time, failures, time since last success
- Restarts per hour; heap usage and GC pause time per TaskManager
- Late records dropped per second

**Output and consumers**
- Records published per window per region (a sudden drop to zero = bad deploy or stalled input)
- Distribution sanity: total available drivers per city vs the same time last week (catches logic bugs)
- Pricing: share of reads that hit stale or missing cells; bootstrap time on start-up

**Kafka**
- Under-replicated and offline partitions, ISR shrink rate, produce error rate, request latency

## 10.3 Deployments and upgrades

```mermaid
flowchart LR
    A["New job version<br/>(code, SQL, config)"] --> B["Deploy to copy 1<br/>(stop-with-savepoint → restore)"]
    B --> C{"Compare outputs<br/>copy 1 vs copy 2<br/>for N windows"}
    C -->|"match / within tolerance"| D["Deploy to copy 2"]
    C -->|"diverge"| E["Roll copy 1 back<br/>to previous savepoint"]
```

- **Savepoint-based upgrades:** stop the job with a savepoint, deploy the new version, restore from the savepoint. The Flink Kubernetes Operator automates this.
- **Canary with the hot-standby pair:** upgrade one copy, compare its output with the untouched copy, then upgrade the second. The comparison is cheap because both write the same keys.
- **State compatibility:** changing the SQL query can make old state incompatible. For SQL jobs with short state, it's often simpler to start the new version **without** state: it rebuilds a correct picture within one window (~70 s), while the other copy keeps publishing.
- **Rescaling:** change parallelism via savepoint restart (keyed state is redistributed by key group).
- **Infrastructure changes** (node pool or AMI upgrades): drain one zone's copy at a time, with PodDisruptionBudgets on TaskManagers, so one copy is always publishing.

## 10.4 Runbooks (outline)

| Alert | First steps |
| --- | --- |
| Freshness SLO burning | Check consumer lag and watermark lag; idle partition? backpressure on one subtask? recent deploy? |
| Output drops to zero for a city | Check input topic for that city; check job health; compare copies |
| Checkpoints failing | Backpressure? S3 errors? state growth? enable or verify unaligned checkpoints |
| Skew alert | Identify hot cell; confirm split distinct aggregation; add to salt list |
| Pricing staleness rising | Pricing consumer lag; output topic health; instance bootstrap issues |

## 10.5 Cost

- Hot-standby pair doubles Flink compute; offset by no cross-zone shuffle traffic and no separate serving database for pricing.
- Output topics are small (compacted, a few million keys).
- History in the lake is small (aggregates, not raw events): ~tens of GB per day globally.
- Biggest cost lever: window slide. A 30 s slide halves window work vs 15 s, at the cost of freshness.
