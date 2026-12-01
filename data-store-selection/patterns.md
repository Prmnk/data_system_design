# Data access patterns

Choose the pattern first. It narrows down the product.

---

## 1. Fast reads, fast writes, or both

Most designs move work between the read, the write and the background. Making reads cheaper usually means more work, storage or staleness elsewhere.

| | **Low write rate** | **High write rate** |
|---|---|---|
| **Low read rate** | **Keep it simple:** Postgres. Use object storage for files. Example: admin settings | **Make writes cheap:** log, LSM store or batched files; organise the data later. Example: audit events, telemetry |
| **High read rate** | **Precompute and copy:** local memory, cache, CDN, replicas, read models. Example: product catalog | **Separate reads from writes:** durable log or partitioned source → stream processing → read store. Example: feeds, features |

**High rates on both sides?** Ask these in order:
1. **Are the reads and writes on the same keys?** If not, scale them separately.
2. **Can reads be stale?** If so, build a read model asynchronously. If not, use a partitioned store with the consistency you need.
3. **Can writes be combined?** Merge them in a stream processor or use bulk writes. Acknowledge each one only after it is durable enough for its RPO.
4. **Is it one hot key?** Split it, queue updates per key or reserve blocks. A faster store only moves the limit.
5. **Does a multi-key rule span shards?** Change the shard key so the rule fits on one shard, use distributed transactions, or use a reservation/saga if temporary intermediate states are acceptable.

### Ways to speed up reads

| Technique | Best for | Cost |
|---|---|---|
| Covering index | Queries on a few known columns | Slower writes, more storage |
| Precomputed view or rollup | Repeated joins and aggregates | Staleness, recomputation |
| Denormalized record | One screen or response per key | Updating copies |
| Cache | Skewed, repeated reads | Invalidation, cold starts |
| Read replica | Read load that can be stale | Lag; no extra write capacity |
| Sharding by lookup key | Reads or data too big for one node | Cross-shard queries |
| Columnar layout, sorting, partition pruning | Scans of a few columns | Slower small updates and point reads |
| Bloom filter | Skipping files that can't contain a key | Memory; false positives cause extra reads |
| Approximation (HyperLogLog, t-digest) | Unique counts and percentiles at scale | Approximate results |

### Ways to speed up writes

| Technique | Best for | Cost |
|---|---|---|
| Append instead of update | Events, audit trails, ledger entries | Reads need rollups or current-state views |
| Batching or group commit | High throughput | Added latency; partial-failure handling |
| LSM storage | Sustained small writes | Compaction; read and space amplification |
| Fewer indexes | Write-heavy tables | Fewer fast query paths |
| Durable log as a buffer | Short spikes and slow consumers | Lag; **doesn't fix a consumer that is always too slow** |
| Coalescing | Repeated updates to the same key | Less detail and freshness in the serving copy |
| Split counter | One very hot counter | Reads must add up the parts; exact limits are harder |
| Sharding | Load spread across many keys | Rebalancing and cross-shard work |
| Async durability | Data you can afford to lose | **Recent acknowledged writes may be lost** |

### Why storage engines behave differently

| Layout | How it works | Strong at | Weak at | Examples |
|---|---|---|---|---|
| **B-tree** | Updates ordered pages (exact method varies) | Point and range reads, transactions | Random I/O and page splits under heavy writes | Postgres indexes, InnoDB, WiredTiger (MongoDB default) |
| **LSM tree** | Writes to log + memory, flushes sorted files, compacts later | High write rates; keyed and clustered range reads | Compaction, deletes, reads across many files | RocksDB, Cassandra, ScyllaDB, HBase, Bigtable |
| **In-memory structures** | Keeps data in RAM, with optional persistence | Low-latency keyed operations | RAM cost, recovery time, durability choices | Redis, Memcached |
| **Inverted index** | Maps each term to its documents | Text search and filters | Updates, segment merges, refresh lag | Elasticsearch, OpenSearch |
| **Columnar** | Stores values by column and compresses them | Large scans and aggregates | Frequent small updates and full-row reads | ClickHouse, Pinot, Parquet |
| **Append-only log** | Writes records in order | Throughput and replay | Keyed queries without a separate view | Kafka |

**Amplification** means extra work or storage per operation:
- **Write:** bytes written to storage ÷ bytes the user wrote
- **Read:** extra pages, files or bytes checked to answer a read
- **Space:** bytes stored ÷ live data

## 2. Local or distributed?

Being distributed doesn't make a store faster. It adds capacity or availability, often at the cost of network calls and coordination.

| Location | Use it when | Watch out for | Examples |
|---|---|---|---|
| **Process memory** | Data fits on every instance, can be rebuilt and can be slightly stale | Duplicate memory, garbage collection, mixed versions, cold starts | Map, Caffeine |
| **Embedded store on local disk** | Data is larger than RAM but local to one process or partition | Disk loss, backups, restore time, moving ownership | RocksDB, SQLite, DuckDB |
| **Shared cache** | Many instances need the same hot data | Network, hot keys, eviction, cache outages | Redis, Valkey, Memcached |
| **Single-primary database** | One primary can handle the writes | Failover, stale replicas, primary write limit | Postgres, MySQL |
| **Distributed database** | Data, writes or availability need multiple nodes | Skew, quorum latency, cross-shard work, operations | DynamoDB, Cassandra, Spanner |
| **Object storage** | Data is large and throughput matters more than small-read latency | Request cost, small files, coordinating updates | S3, GCS, ADLS |

**Local state can still be durable.** Flink can keep working state in local RocksDB and save checkpoints to object storage. After a failure, it restores a checkpoint and replays its input. This needs a replayable source whose retention covers the recovery period. **End-to-end exactly-once results also need a compatible transactional or idempotent sink.**

**Local + shared cache:** L1 (process) → L2 (Redis) → database protects Redis from hot keys, but L1 copies can be stale on each server. Use a short TTL as a safety net, plus versioned values or invalidation messages. Redis Pub/Sub messages can be missed, so don't rely on them alone.

## 3. Cache, replica, derived copy or source of truth?

| Role | If it's lost | How it's rebuilt | Examples |
|---|---|---|---|
| **Cache** | Slower; may overload the source | Reload on demand or warm it up | Product page in Redis |
| **Replica** | Less read capacity or failover protection | Copy the primary again | Postgres standby |
| **Derived store** | A feature is degraded or out of date | Snapshot + event replay | Search index, feature store |
| **Source of truth** | **Business data may be lost** | Backups, replicas and recovery logs | Orders, ledger |
| **Backup** | Less protection from deletion or corruption | Make and verify a new backup | PITR archive |

**The role comes from the design, not the product.** Redis can be a cache, a derived store or a primary store if its durability and recovery meet the requirements. Kafka can be the source of truth if its retention, history, schemas, security and recovery are designed for that. Short-retention Kafka can't rebuild all history on its own.

### Durability, from weakest to strongest

| What has happened when the write is acknowledged | Main risk |
|---|---|
| Stored in one process's memory | Lost if the process stops |
| Written to the OS cache, but not flushed | Usually survives a process crash, but not a host crash or power loss |
| Flushed to one durable disk | Lost if that disk or host is permanently lost |
| Replicated asynchronously | Failover may miss recent writes |
| Confirmed by a quorum or required replicas | Protects against the planned failures **if flush, election and failover rules are safe** |
| Confirmed across zones | Can survive a zone failure, with higher latency |
| Confirmed across regions | Can survive a region failure, with much higher latency |

Actual guarantees depend on configuration. For example, Kafka often uses **replication factor 3, `acks=all` and `min.insync.replicas=2`**, with unclean leader election disabled. `acks=all` waits for the current in-sync replicas. It doesn't normally mean every replica flushed to disk, so simultaneous failures still matter.

**Backups are separate from replication.** Keep recoverable versions, protect them from the same credentials or account, and test restores.

## 4. Cache patterns

| Pattern | How it works | Use it when | Main risk |
|---|---|---|---|
| **Cache-aside** | On a miss, the app reads the database and fills the cache. After a DB commit, it deletes the cached value | Good default | A slow reader can put an old value back; misses can pile up |
| **Read-through** | The cache loads missing data itself | You want shared loading logic | Depends on the cache layer |
| **Write-through** | The write path updates the cache and store before acknowledging | Recently written data is read soon | Slower writes; **failures can leave the two different unless coordinated** |
| **Write-behind** | Acknowledges after the cache write and saves to the database later | Some loss is acceptable, or the buffer is durable | Loss, ordering and retry problems |
| **Write-around** | Writes only to the database; reads fill the cache | New data is rarely read immediately | **Existing cached values stay stale** unless invalidated or expired |
| **Refresh-ahead** | Refreshes popular values before they expire | Hot keys are predictable | Unneeded refreshes |
| **Event-driven refresh** | CDC/outbox events update or delete cached values | Several services share data | Lag, duplicates, out-of-order events |

**The cache-aside race:** Reader A misses and reads version 1. Writer B commits version 2 and deletes the cached value. Reader A then stores version 1. A TTL limits how long the old value stays, but doesn't prevent the race. To reject older data, store versions and **compare and set atomically**. Keep the latest version through invalidation too (for example, in a tombstone), or an older fill can still succeed. **If stale reads are unacceptable, read from the source or a store with the required consistency.**

| Failure | What happens | What to do |
|---|---|---|
| **Stampede** | A popular value expires and many requests reload it | Combine requests, refresh early, serve stale if allowed |
| **Mass expiry** | Many keys expire together | Add random jitter to TTLs |
| **Repeated missing keys** | Nonexistent keys keep reaching the database | Cache "not found" briefly, validate input, use a Bloom filter |
| **Hot key** | One key overloads a shard | L1 cache, copies of the value, request combining |
| **Cold start or outage** | Traffic moves to the database | Limit fallback traffic, shed load, warm gradually, test an empty cache |
| **Big key** | One value takes too much time or bandwidth | Split it and fetch only what's needed |
| **Memory full** | Values are evicted or writes fail, depending on policy | Set limits and alerts; **keep non-evictable data in a separate cluster** |
| **Data leak** | A user sees someone else's cached response | Include tenant, user and permission context in keys, or don't cache it |

**Choosing a TTL:** start with the maximum staleness allowed. A TTL counts from when the value was **cached**, so a fill from a lagging replica can make the data older than the TTL. Include source lag in the limit.

## 5. Online or offline?

**Online** systems answer live requests. **Offline** systems process history, where throughput and complete data matter more. **Nearline** systems update continuously, typically within seconds or minutes.

| | Online | Nearline | Offline |
|---|---|---|---|
| **Purpose** | Serve a request | Keep views up to date | History, BI, training, backfills |
| **Optimise for** | p99 and availability | Lag, ordering and recovery | Scan speed, completeness and cost |
| **Typical freshness** | Set per read | Seconds to minutes | Minutes to days |
| **Typical tools** | OLTP, KV, cache, search | Kafka + Flink, streaming views | Object storage, lakehouse, warehouse |
| **Main risk** | Overload and tail latency | Late, duplicate or out-of-order events | Slow or incorrect backfills |

**Real-time OLAP is in between:** it can serve live dashboards, but it's built for analytical queries, not transactions or general key lookups.

### Where to compute a value

| Compute it... | When | Example |
|---|---|---|
| **During the request** | Inputs are available, calculation is cheap, and it must reflect the request | Query text or current cart |
| **In a stream** | Fresh values matter and state can be updated incrementally | Failed payments in the last 10 min |
| **In a batch** | It uses long history, complex joins or corrections | 90-day spending pattern |
| **In batch + stream** | It needs both history and recent activity | Batch 90-day total + today's changes |

When combining batch and streaming, define a **clear cutoff and version** so no event is missed or counted twice. If historical replay is practical, one streaming pipeline for both live and replayed data (Kappa) avoids maintaining two implementations.

### Feature store: one definition, two ways to read it

| | Online store | Offline store |
|---|---|---|
| **Query** | Latest features for an entity | Feature values **as they were at prediction time** |
| **Layout** | `entity_id → features`, often with a TTL | `entity_id, feature, event_time, available_time, value` |
| **Common choices** | Redis, Aerospike, DynamoDB, Cassandra | Delta, Iceberg, warehouse |
| **Main checks** | p99, missing values, freshness | Point-in-time correctness, reproducibility |

- **Prevent data leakage:** for each training example, use only values whose `event_time` **and** `available_time` are no later than the prediction time. Event time alone can include late data that wasn't available yet. Also apply the freshness/TTL rules used online.
- **Reduce training/serving differences:** share feature definitions, log the values and versions used in production, and compare them with recomputed values.
- **Protect newer data during a backfill:** attach an ordered version or event time and only replace older values. Without that check, a batch job can overwrite newer streaming data. Keeping batch and streaming features in **separate fields** is often easier, if writes update fields independently.
- **Publish consistently:** if features must match each other or the model, write a versioned set and switch versions only when it's complete.

## 6. Consistency

Set consistency **for each read**, not for the whole system.

| Guarantee | What users see | Common approach | Example |
|---|---|---|---|
| **Linearizable** | Once a write completes, later reads see it or something newer | Read through a consensus-backed leader or another linearizable API | Lock owner |
| **Serializable transactions** | Results match some one-at-a-time order | Serializable database transactions | Prevent overspending across rows |
| **Read-your-writes** | You see your own update | Primary reads, or a replica that has reached your write's version | Profile update |
| **Monotonic reads** | You don't go back to older data | Session tokens or a suitable sticky replica | Order status |
| **Causal** | You see a cause before its effect | Causal sessions or dependency tracking | A post before its reply |
| **Bounded staleness** | Data is no older than a set limit | Track replica position and reject stale replicas | Inventory display |
| **Eventual** | Copies match eventually **if updates stop and replication recovers** | Async replication | Like counts |

- **Serializable isn't the same as linearizable.** Serializable covers transactions, but may not follow real-time order. Linearizable covers single operations in real-time order. **Strict serializability** combines both.
- **`R + W > N` isn't a guarantee of linearizability.** It makes read and write quorums overlap. Clock-based conflict resolution, concurrent or partly failed writes, and sloppy quorums can still cause anomalies. In Cassandra, use lightweight transactions (LWTs) **with the appropriate serial consistency** for conditional updates, and don't mix LWT and normal writes to the same data.
- **CAP:** during a **network partition**, a system can't guarantee both linearizability and a successful response from every non-failed node.
- **PACELC:** during a partition, choose availability or consistency. **Otherwise, there's still a latency vs consistency trade-off.**
- **Last-write-wins can lose updates.** Clocks may disagree, and concurrent changes are discarded. Don't use it for balances or inventory.

### Protecting business rules

| Problem | Good option | Watch out for |
|---|---|---|
| Update based on an old value | Atomic update, or a version check | Retry conflicts with a limit and backoff |
| No duplicate username | Unique constraint | Global uniqueness costs more across shards or regions |
| Don't oversell | `UPDATE ... SET qty = qty - 1 WHERE id = ? AND qty >= 1`, then check the row count | One hot item still creates a bottleneck |
| Rule covers several rows | Serializable transaction or explicit locking | Retry the **whole transaction** on conflicts. Ordinary row locks don't protect rows that don't exist yet |
| Client retries a payment | Unique `(merchant_id, idempotency_key)`, plus a request hash and saved result | Reject reused keys with different content; set how long keys are kept; pass an idempotency key to the provider |
| Workflow across services | Saga with durable steps and compensating actions | **Not isolated:** others can see intermediate states, and some actions can't be undone |
| Only one active worker | Consensus-backed lease with a fencing token | The target must **atomically reject older tokens** |

## 7. Distribution

### Choosing a shard key
A good key:
1. Is included in the most important queries.
2. Spreads both **data and traffic** evenly.
3. Keeps data from the same transaction together.
4. Limits the size of each partition.
5. Rarely or never changes.

| Strategy | Good for | Risk |
|---|---|---|
| **Hash** | Even spread and key lookups | Range queries touch many shards; a hot key is still hot |
| **Range** | Ordered scans | Increasing keys, such as time, send writes to one range |
| **Tenant** | Isolation and transactions within a tenant | One large tenant can overload a shard |
| **Region** | Local access and residency | Uneven regions; users may move |
| **Compound: `(entity, time_bucket)`** | Time series for each entity | Reads may need several buckets; a very active entity can still be hot |
| **Directory lookup** | Moving tenants between shards | The directory must be available, cached and consistent |

**Plan shard moves early.** Copy a snapshot, stream later changes, verify both copies, then switch ownership. Block stale writers with an ownership version (epoch). Many logical shards on fewer physical nodes are easier to move than one `hash % node_count` mapping.

### Hot keys

| Hot key type | Fix | Trade-off |
|---|---|---|
| Read-heavy | Local cache, copied values, CDN | Staleness |
| Additive counter | Write to N sub-counters; add them on read | More work to read; not an exact limit |
| Limited inventory | Reserve blocks of stock per shard, or queue by item | Unused blocks must be returned, or stock can appear sold out |
| Very active entity | Give it a dedicated shard, or split by time or sub-entity | Custom routing and more reads |
| Celebrity fan-out | Load celebrity posts when feeds are read | More work for each read |

### Replication and regions

| Design | Good for | Main trade-off |
|---|---|---|
| **One primary, async replicas** | Simple operations and read scaling | Stale reads; failover may lose recent writes |
| **Synchronous or consensus replication** | Low RPO within the planned failure scope | Higher write latency; needs enough healthy replicas |
| **Leaderless replication** | Availability with tunable quorums | Conflicts and repair |
| **Active/passive regions** | Simpler disaster recovery | Failover time; RPO depends on replication |
| **Home region for each user/tenant** | Local writes, residency, clear ownership | Moving users and cross-region work are harder |
| **Active/active, independent writes** | Local writes that continue through a partition | **Conflicts**; needs mergeable data or business rules |
| **Active/active, coordinated writes** | Stronger guarantees across regions | Extra latency, and some writes pause without a quorum |

**For residency, check every copy:** backups, logs, search indexes, support exports, analytics and failover. "In-region" must include them all.

## 8. Keeping stores in sync

**Don't write to two stores separately and hope both succeed.** If the database commits but the Kafka write fails, they disagree. Retrying doesn't help if the process crashes between the two writes.

| Approach | How it works | Use it when |
|---|---|---|
| **Transactional outbox** | Commit the data and an event together. A relay or CDC publishes the event | You need clear **business events** |
| **Log-based CDC** | Read committed row changes from the database log | You need to copy **table changes** |
| **Log first** | Save commands/events to a log, then build views | The log is designed as the source of truth. A command is only a request: **validate it before treating it as accepted** |
| **Periodic snapshot/reload** | Rebuild and replace the copy | Data is small and can be stale |
| **Two-phase commit** | Prepare and commit across participants | All support it, and its blocking and operational cost are acceptable |

```mermaid
flowchart LR
    A[Service] -->|one transaction| B[(Data + outbox)]
    B --> C[Relay or CDC]
    C --> D[Replayable log]
    D --> E[(Search index)]
    D --> F[(Cache or KV)]
    D --> G[(Analytics)]
    H[Consistent snapshot] --> E
    H --> F
    H --> G
```

**Each consumer needs:**
- **Duplicate handling:** save the event ID with the result in one transaction, or make the write idempotent. Keep IDs at least as long as duplicates or replays can occur.
- **Ordering:** partition by entity and check a per-entity version. Ordering is usually per partition, and changing the partition count can change where keys go.
- **Safe progress:** save the result before committing the input offset, or use a supported transaction that includes both.
- **Deletes:** send tombstones and stop older events from **bringing deleted data back**.
- **Snapshot + change stream:** connect the snapshot to an exact log position, then apply changes after it. If they overlap, use versions so older snapshot rows can't overwrite newer changes.
- **Schema changes:** keep them compatible, and test replay using old events.
- **Failure handling:** set retry limits and a dead-letter process. Skipping a failed event may break the order for that entity.
- **Reconciliation:** compare counts, totals or checksums regularly, then repair differences.
- **Lag monitoring:** alert on the age of the oldest unprocessed event, not just the number waiting.

**Replaying safely:** build a **new version** alongside the live one, catch it up, verify it, then switch over. Don't repeat side effects such as emails or payments.

## 9. Retention, deletion and security

| Need | Design choice |
|---|---|
| Delete old time-based data | Drop time partitions; row-by-row deletes are often expensive |
| Expire individual keys | TTL. Physical deletion may be delayed, so **check expiry on reads** when the exact time matters |
| Keep old data cheaply | Move it from the main store to compressed object storage; document retrieval time |
| Keep an audit trail | Append-only records, restricted access and, if required, write-once (WORM) retention |
| Delete a person's data | Track every copy, send deletes downstream and define backup handling. Per-user key deletion can help if **all copies use that key**, but check it meets legal requirements |
| Isolate tenants | Enforce tenant access in every query, key, cache and index; use separate stores for stronger isolation |
| Protect sensitive data | Store less of it; use encryption, tokenization, least-privilege access and access logs |

**LSM deletes create tombstones.** Many deletes can slow reads until compaction removes the tombstones. Removing them **before replicas are repaired** can bring deleted data back. In Cassandra, match the compaction strategy to the TTL pattern and finish repairs within `gc_grace_seconds`.

## 10. Plan for failure

| Failure | Question to answer |
|---|---|
| Cache is empty or down | How much traffic can the source handle, and what gets rejected? |
| Primary fails | Which acknowledged writes can be lost? How is the old primary fenced off? |
| Replica falls behind | How is it detected, and which reads stop using it? |
| Stream is delayed | Do users see old data, a fallback or an error? |
| Bad data is published | How do you stop it, restore a good version and replay? |
| A shard or key gets hot | How do you find it and reduce its load? |
| A region is lost | What are the **tested** RPO and RTO, and is there enough spare capacity? |
| Data is deleted or corrupted | When did you last test a restore, and how long did it take? |
| A dependency is slow | What are the timeouts, retry limits, backoff and circuit-breaker rules? |

**Retries can make an overload worse.** Use an overall request deadline, a limited number of retries, exponential backoff with jitter, and idempotent operations.
