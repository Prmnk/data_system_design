# 9. Multi-zone and multi-region

[← Fault tolerance](08-fault-tolerance.md) · [Back to README](../README.md) · [Next: Operations →](10-operations.md)

## 9.1 One independent stack per region

Surge is **local**: a cell in one city never needs data from another region. So there is no global pipeline. Each region runs its own complete stack.

```mermaid
flowchart TB
    subgraph R1["Region A"]
        direction LR
        GA["Gateway"] --> KA["Kafka"] --> FA["Flink jobs"] --> OA["Output topics"] --> PA["Pricing + heatmap"]
    end
    subgraph R2["Region B"]
        direction LR
        GB["Gateway"] --> KB["Kafka"] --> FB["Flink jobs"] --> OB["Output topics"] --> PB["Pricing + heatmap"]
    end
    OA -. "replicate (async)" .-> AGG["Aggregate cluster / data lake<br/>global analytics"]
    OB -. "replicate (async)" .-> AGG
```

**Why regional:**
- **Latency:** nothing crosses regions on the hot path.
- **Blast radius:** an outage or bad deploy affects one region.
- **Data residency:** some countries require data to stay in-country.
- **Cost:** no cross-region transfer on the hot path.
- **Independent scaling:** each region peaks at a different time of day.

## 9.2 Zone failure within a region

### Kafka

- Replication factor 3, replicas spread across 3 zones (rack awareness), `min.insync.replicas = 2`, producers on `acks = all`.
- **One zone lost:** 2 replicas remain; reads and writes continue.
- **Zone + one more broker:** some partitions have 1 in-sync replica; `acks = all` writes to them fail until a replica recovers. Reads continue. This is the "zone + 1" case to plan for.

### Flink: two options

**Option A: one job spread across zones, restart on failure**

- TaskManagers spread across zones; JobManager HA.
- Zone lost → its TaskManagers die → job restarts from the S3 checkpoint on the surviving zones.
- Gap of ~30–90 s; pricing uses last known values.
- Needs ~1.5x capacity (two zones must carry the full load).
- Downside: shuffles cross zones constantly (inter-zone transfer cost and latency).

**Option B (chosen): two identical jobs, each pinned to one zone, both active**

```mermaid
flowchart LR
    K["Regional Kafka<br/>(3 zones)"] --> J1["Supply/demand jobs<br/>copy 1, zone a"]
    K --> J2["Supply/demand jobs<br/>copy 2, zone b"]
    J1 -->|"upsert (cell, window_end)"| O["cell-supply / cell-demand<br/>(compacted)"]
    J2 -->|"same values, idempotent"| O
    O --> P["Pricing (dedupes by window_end)"]
```

- Each copy runs within one zone, so its shuffles stay in-zone.
- Both copies consume the same input with **separate consumer groups** and write the **same** `(cell, window_end)` values. Because the output is an idempotent upsert, duplicate writes are harmless; consumers keep the record with the newest `window_end`.
- Zone lost → the other copy is already running. **No recovery gap.**
- Cost: 2x compute, but no cross-zone shuffle traffic. For a tier-1 pricing signal, worth it.
- **Watch out:** the two copies must run the same code and config. Roll out changes to one copy first (canary), compare outputs, then the second.

## 9.3 Region failure

```mermaid
sequenceDiagram
    autonumber
    participant U as Riders and drivers in Region A
    participant GLB as Global traffic routing
    participant B as Region B stack
    participant P as Pricing (Region B)

    Note over U: Region A fails
    U->>GLB: requests
    GLB->>B: route Region A users to Region B
    B->>B: events for A's cities land in B's Kafka
    Note over B: Flink jobs process any cell that arrives<br/>(not hard-coded to cities)
    B->>B: first full windows complete within ~60–90 s
    B->>P: signals for A's cities appear
    Note over P: until then: last known values (if replicated)<br/>or no surge for those cities
```

- **No state to migrate.** State covers only ~70 s, so Region B rebuilds a correct picture within about one window. Short-lived state makes region failover almost free.
- **Capacity:** each region sized to absorb a neighbour's peak (N+1).
- **Pricing in Region B** starts with no values for the moved cities (unless output topics are replicated cross-region), so those cities get no surge for ~1–2 minutes. Acceptable per the requirements.
- **Failover is triggered by traffic routing**, a deliberate, usually human-approved decision, which avoids split-brain (both regions serving the same users).

## 9.4 Summary

| Failure | Impact on riders | Recovery |
| --- | --- | --- |
| Pod / node | None | Hot standby copy; restart from checkpoint |
| Zone | None | Other zone's copy keeps publishing |
| Zone + 1 broker | Some input partitions stall; affected cells go stale → last known values | Replica recovery |
| Region | Moved cities: no surge for ~1–2 min | Traffic shift; rebuild in one window |
