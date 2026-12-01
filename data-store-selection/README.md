# Choosing a data store

A repeatable way to choose and defend data stores in any system design.

| File | Use it for |
|---|---|
| **README.md** (this file) | The method, decision flow, cheat sheet and sizing |
| [postgres-first.md](postgres-first.md) | "Why not just Postgres?", with thresholds and a worked example |
| [patterns.md](patterns.md) | Read/write speed, cache vs durable, local vs distributed, online vs offline, consistency, syncing stores |
| [stores.md](stores.md) | Each store family: strengths, limits, key design and close alternatives |
| [scenarios.md](scenarios.md) | Scenario lookup tables and worked examples |

---

## 1. Five rules

1. **Choose per access pattern, not per system.** One product can need several stores, but each one must earn its place.
2. **Name one source of truth per fact.** Caches, indexes, feature stores and aggregates are usually derived copies. Say how each is rebuilt.
3. **Start with Postgres for transactional data.** Move a workload only when you can name the limit it hits. See [postgres-first.md](postgres-first.md).
4. **Correctness comes before speed.** Settle transactions, durability and staleness first, then compare the stores that qualify.
5. **Every extra store has a cost:** sync lag, failure modes, backups, security, on-call work and skills.

> **"Fast" is not a requirement.** "Point lookup by `user_id`, 100K/s peak, p99 under 5 ms, up to 10 s stale, rebuildable" is one.

## 2. Ten questions to ask

| # | Question | What the answer decides |
|---|---|---|
| 1 | What are the exact reads? Key, range, join, text, similarity, aggregate, traversal? | **Store family** (the biggest factor) |
| 2 | What are the writes? Append, overwrite, increment, conditional, multi-row? | Storage engine, contention, transactions |
| 3 | Which invariants must never break? (no double spend, no oversell) | Transaction boundary |
| 4 | If an acknowledged write is lost, what happens? | Source of truth or disposable; replication |
| 5 | How stale can **each read** be? | Cache, replica, or primary/quorum read |
| 6 | Peak reads/s and writes/s, and how skewed are the keys? | Scaling, sharding, hot-key handling |
| 7 | Total size, hot set, item size, growth, retention? | Memory vs disk vs object storage; tiering |
| 8 | What p99 is needed, and how many calls happen per request? | Local vs remote; batching; precomputing |
| 9 | Which regions write? What are the RPO, RTO and residency rules? | Replication topology |
| 10 | Can the team run it, and what does it cost at peak? | Managed vs self-run; final choice |

**RPO** is how much data you can lose. **RTO** is how long you can be down.

## 3. Eliminate first, then compare

| If you need... | Rule out, for that job | Because |
|---|---|---|
| An invariant across arbitrary rows | Stores limited to single-key or same-partition atomicity | Application-level coordination is easy to get wrong |
| Zero loss of acknowledged writes on failover | Async-only replication, **including Postgres with async standbys** | The promoted replica may lack the latest commits |
| Unpredictable filters and joins | Pure KV and wide-column stores | They need the access paths designed up front |
| Scans over billions of rows | Row-store OLTP primary | Reads unneeded columns and competes with transactions |
| Low-millisecond reads by key | Warehouses, lakehouse tables, standard object storage | Built for throughput, not small-read latency |
| Relevance-ranked search with typos and facets at scale | KV stores; plain B-tree indexes | Needs inverted indexes and scoring |
| Large blobs | Most databases (keep metadata there) | Costly storage, backups, replication and cache use |
| Replay by many independent consumers | Simple delete-on-ack queues | Messages are gone once acknowledged |
| Data that must outlive a process or node | In-process cache or unreplicated local disk alone | It can vanish with the process or host |

After that, compare p99 at peak, hot-key behaviour, failure recovery, operations and cost. **If two options pass, choose the one the team already runs.**

## 4. Decision flow

Run this once per access pattern. It picks a starting candidate, which you then check with sections 2, 3 and 6.

```mermaid
flowchart TD
    A[One access pattern] --> B{Large files or blobs?}
    B -- Yes --> B1[Object storage + metadata in a database]
    B -- No --> C{Moving events or jobs between services?}
    C -- Yes --> C1{Replay or many consumers?}
    C1 -- Yes --> C2[Kafka-style log]
    C1 -- No --> C3[Postgres outbox or jobs table if small, otherwise a queue]
    C -- No --> D{Main kind of read?}
    D -- Text relevance or facets --> D1[Postgres search if modest, otherwise a search engine]
    D -- Vector similarity --> D2[pgvector if modest, otherwise search or vector engine]
    D -- Large scans or aggregates --> E{Who is waiting?}
    E -- Users or live dashboards --> E1[ClickHouse, Pinot or Druid]
    E -- Analysts, batch or ML --> E2[Warehouse or lakehouse]
    D -- Deep graph traversal --> D3[Graph database if SQL fails the test]
    D -- Records by key, range or join --> F{Rebuildable copy?}
    F -- Yes --> G{Fits on each node and staleness is OK?}
    G -- Yes --> G1[In-process memory or embedded store]
    G -- No --> G2[Redis or Valkey if RAM is affordable, otherwise disk or flash KV]
    F -- No --> H{Does Postgres meet peak, growth and failover needs?}
    H -- Yes --> H1[Postgres]
    H -- No --> I{Need cross-shard transactions or flexible SQL?}
    I -- Yes --> I1[Distributed SQL, or sharded Postgres if transactions stay on one shard]
    I -- No --> I2[DynamoDB, Cassandra, ScyllaDB, Bigtable or similar]
```

## 5. Cheat sheet

| Access pattern | Start with | Move to | Move when | Common mistake |
|---|---|---|---|---|
| Transactions, constraints, joins | Postgres | Sharded Postgres or distributed SQL | Primary can't meet write, size or availability targets after tuning | Choosing NoSQL "for scale" and rebuilding transactions in code |
| Durable lookup by key | Postgres | DynamoDB, ScyllaDB, Cassandra, Aerospike | Writes, size or failover needs exceed one primary | Assuming Postgres is slow at primary-key lookups |
| Hot, rebuildable lookup | Postgres, then cache-aside | Redis/Valkey; flash KV for large hot sets | Measured p99 or database load requires it | Treating the cache as the source of truth |
| Small, read-heavy reference data | In-process map | Redis, or local RocksDB | Too big per instance, or staleness is unacceptable | A network call for data that fits in memory |
| Recent items per entity (chat, activity) | Postgres `(entity_id, time)` index | Cassandra, ScyllaDB, DynamoDB, Bigtable | Sustained writes or size exceed one primary | Unbounded or hot partitions |
| Flexible nested records | Postgres JSONB | MongoDB or another document store | Document-shaped access dominates and needs built-in sharding | "Schemaless" treated as "no schema design" |
| Full-text search | Postgres full-text + `pg_trgm` | Elasticsearch/OpenSearch, Vespa | Relevance, facets or query load outgrow it | Using the search index as the source of truth |
| Vector similarity | pgvector | Search or vector engine | Recall, filtering, p99, memory or rebuild tests fail | Choosing on vector count alone |
| User-facing aggregates | Postgres rollups | ClickHouse, Pinot, Druid | Too many rollups, or scans hurt OLTP | Using OLAP as a general KV store |
| BI, history, ML training | Postgres replica if small | Warehouse or lakehouse | Scans, history or mixed sources outgrow it | Analysts querying the OLTP primary |
| Metrics and telemetry | Partitioned Postgres, or Prometheus for monitoring | Time-series or columnar store | Ingest, cardinality or retention outgrows it | Unbounded labels such as `user_id` |
| Event stream | Transactional outbox | Kafka-style log | Replay, fan-out or throughput justify it | Writing separately to the database and Kafka |
| Background jobs | Postgres `SKIP LOCKED` | SQS, RabbitMQ or similar | Queue churn hurts OLTP, or needs isolation | Assuming "exactly once" covers external side effects |
| Files, images, backups, raw data | Object storage | Add a CDN or cache | Reads need lower latency or cost | Storing large blobs in database rows |
| Relationship queries | Postgres joins / recursive CTE | Graph database | Deep, variable traversals fail in testing | Picking a graph store because the data "has relationships" |
| Leader election, small config | Existing platform feature or Postgres lock | etcd, ZooKeeper, Consul | Needs consensus-backed leases and watches | Using a lock without fencing tokens |

## 6. Size it before naming a product

| What | Formula |
|---|---|
| Average rate | `daily operations / 86,400` |
| Peak rate | `average × peak factor` (use data; 3–10× is only a starting assumption) |
| Backend reads | `request rate × lookups per request × (1 − cache hit rate)`; count batched calls **and** keys |
| Logical size | `records × (payload + keys + metadata)` |
| Provisioned storage | `logical size × index/engine overhead × copies ÷ target utilisation` |
| Network | `operations/s × bytes per operation` |
| Concurrent operations | `throughput × average latency in seconds` (Little's law) |
| Shards | `max(size ÷ safe size per shard, peak ÷ safe throughput per shard)`, then add headroom for failures and **check the hottest key separately** |
| Rebuild time | `data to rebuild ÷ spare rebuild throughput` (must fit the recovery target) |

**Cache hit rate is non-linear.** At 100K lookups/s, a 99% hit rate sends 1K/s to the database. At 95% it's 5K/s, and with a cold cache it's 100K/s. Plan for a cold cache.

**Average load hides hot keys.** 100K writes/s spread evenly over 100 shards is 1K/s each. If one key gets 20% of them, its shard gets about 20K/s. Adding shards doesn't split that key.

**Tail latency adds up.** If a request makes 20 independent parallel calls, each with a 1% chance of being slow, about 18% of requests hit at least one slow call (`1 − 0.99^20`). Batch calls, reduce fan-out or precompute.

### Latency ranges for early design

These are **rough planning ranges, not guarantees**. Payload, load, hardware, region and query shape all matter, so benchmark p99.

| Access | Typical order of magnitude |
|---|---|
| In-process memory | Nanoseconds to microseconds |
| Local NVMe read | Tens to hundreds of microseconds |
| Same-zone Redis/Valkey | Sub-millisecond to low milliseconds |
| Indexed Postgres or distributed KV read | Low milliseconds (sub-millisecond possible when cached) |
| Search, vector or real-time OLAP | Milliseconds to seconds; depends heavily on the query |
| Standard S3, small object or first byte | Roughly 100–200 ms [[1]](#sources) |
| Warehouse or lakehouse query | Hundreds of milliseconds to minutes |
| Cross-region round trip | Tens to hundreds of milliseconds |

## 7. Documented limits worth knowing

Checked against official docs in December 2026. Check again before relying on them in production.

| Store | Limit or guarantee | Design impact |
|---|---|---|
| **DynamoDB** | Up to 3,000 read units/s and 1,000 write units/s **per partition** [[2]](#sources) | A hot key can throttle even when the table has spare capacity |
| **DynamoDB** | 400 KB item; transactions up to 100 unique items and 4 MB; item collections up to 10 GB **if the table has an LSI** [[3]](#sources) | Store blobs elsewhere; plan LSIs early |
| **S3** | At least 3,500 writes/s **or** 11,000 GET/HEAD requests/s per partitioned prefix; scales gradually and may return 503s [[1]](#sources) | Spread load over prefixes, retry with backoff, avoid tiny files |
| **S3** | Strong read-after-write consistency; no atomic updates across keys; for simultaneous PUTs to one key, the latest timestamp wins [[4]](#sources) | Coordinate writers; use a table format for multi-file commits |
| **Redis** | AOF `everysec` can lose about 1 s of writes; RDB can lose the minutes since its last snapshot [[5]](#sources) | Persistence doesn't automatically mean zero loss |
| **Redis Cluster** | 16,384 slots; async replication can lose acknowledged writes; complex multi-key operations need one slot [[6]](#sources) | Use hash tags carefully; don't keep the only copy of a ledger here |
| **Postgres** | 32 TB per relation (8 KB pages), up to 1,600 columns [[7]](#sources) | Vacuum, index builds and restores usually hurt well before 32 TB |
| **Postgres** | `synchronous_commit=off` can lose recent commits but doesn't corrupt data; the delay is up to 3 × `wal_writer_delay` (600 ms by default). **`fsync=off` can corrupt data** [[8]](#sources) | Relax commits only for data you can afford to lose |
| **ClickHouse** | Insert at least 1,000 rows per batch, ideally 10,000–100,000; about one synchronous insert query/s [[9]](#sources) | Batch inserts, or use async inserts |

## 8. How to present the choice

> "The main access pattern is **[operation and key]** at **[peak rate]**, with **[p99]**, **[data size]** and **[allowed staleness]**. **[Invariant]** needs **[transaction boundary]**, and we can lose **[RPO]**. I'd start with **[simplest store]**. Its first limit is **[specific bottleneck]**, which we **[do / don't]** reach at this scale. So I choose **[store]**, keyed by **[key]**. We give up **[trade-off]**. **[Source of truth]** is authoritative, and copies sync through **[method]** and are rebuilt from **[source]**. If **[failure]** happens, we **[fallback]**. I'd revisit this when **[metric]** reaches **[threshold]**."

**Example: product features for search ranking**

> "Ranking needs features for about 1,000 candidates per search. At 100K searches/s, that's **100M feature reads/s**, so even a fast remote KV store would be costly. The data is only 500K × 1 KB ≈ **500 MB** and can be a few minutes stale. I'd load a versioned snapshot **in each ranking process** and keep the source of truth in the catalog database and lake. This uses more memory per instance, and versions can briefly differ during rollout. If an update fails, we keep serving the last good version. I'd revisit this if the in-memory size, including overhead, exceeds its budget or updates must appear within seconds."

## 9. Final check

- [ ] Every store has a named access pattern, peak load and latency target.
- [ ] Every fact has one source of truth, and every copy has a rebuild plan.
- [ ] Keys support the main query, stay bounded and handle the hottest key.
- [ ] Each read has a staleness limit, and each write has an RPO.
- [ ] I explained why Postgres is enough, or which limit it hits.
- [ ] No unsafe dual writes: copies sync through an outbox, CDC or a replayable log.
- [ ] Cold cache, failover, replica lag, backfill and region loss are covered.
- [ ] Retention, deletion, encryption, residency, backups and **restore tests** are covered.
- [ ] I named the trade-off and what would make me change the design.

## Sources

1. [Amazon S3: performance](https://docs.aws.amazon.com/AmazonS3/latest/userguide/optimizing-performance.html)
2. [DynamoDB: partition key design](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/bp-partition-key-design.html)
3. [DynamoDB: quotas and constraints](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/Constraints.html)
4. [Amazon S3: consistency model](https://docs.aws.amazon.com/AmazonS3/latest/userguide/Welcome.html)
5. [Redis: persistence](https://redis.io/docs/latest/operate/oss_and_stack/management/persistence/)
6. [Redis Cluster specification](https://redis.io/docs/latest/operate/oss_and_stack/reference/cluster-spec/)
7. [PostgreSQL: limits](https://www.postgresql.org/docs/current/limits.html)
8. [PostgreSQL: WAL settings](https://www.postgresql.org/docs/current/runtime-config-wal.html)
9. [ClickHouse: bulk inserts](https://clickhouse.com/docs/optimize/bulk-inserts)

Anything in this guide without a source is general engineering guidance or a planning assumption. Check it against your product version and benchmark it with your workload.
