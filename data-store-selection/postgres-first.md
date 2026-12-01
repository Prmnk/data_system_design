# Why not Postgres?

**Start with Postgres for transactional data.** Move a specific workload when a tuned Postgres setup can't meet a named requirement, or when another store is clearly cheaper or simpler to run.

"Postgres doesn't scale" is a weak answer. A stronger one is: "At peak, index and WAL writes use up the primary's I/O. Replicas don't help because each one replays the same writes."

---

## 1. What Postgres can cover

| Need | Postgres feature | Good fit while... | Usually the first limit |
|---|---|---|---|
| Transactions and constraints | ACID, foreign keys, unique and exclusion constraints, `SERIALIZABLE` | One primary handles peak writes | Primary CPU, WAL, I/O or lock contention |
| Key lookups | B-tree primary key | The hot set is mostly in memory and connections are pooled | p99 during I/O, vacuum or failover |
| Flexible records | JSONB + GIN or expression indexes | Documents are modest and not constantly rewritten | Large-row rewrites, GIN write cost |
| Full-text search | `tsvector` + GIN, `pg_trgm` | Ranking and facets are simple | Relevance tuning, facet cost, load on OLTP |
| Vector search | `pgvector` (HNSW or IVFFlat) | Index memory, recall and filters pass tests | Memory, index builds, filtered recall |
| Geospatial | PostGIS + GiST | Queries are indexed and location updates are moderate | High-rate location updates |
| Time-ordered data | Partitions + B-tree or BRIN | Old partitions can be dropped and queries prune well | Ingest, large aggregates, retention |
| Job queue | `FOR UPDATE SKIP LOCKED` | Jobs need to commit with business data, and volume is moderate | Table churn, vacuum, polling |
| Reliable event publishing | Transactional outbox + CDC/relay | Events must match committed data | Relay lag, outbox growth, retained WAL |
| Live notifications | `LISTEN/NOTIFY` | Missing one is harmless because clients can poll for changes | **Not a durable queue** |
| Dashboards | Indexes, rollups, materialized views, replica | Data and concurrency are modest | Large scans; replica query conflicts |
| Temporary data | `UNLOGGED` table | Losing the data is fine | **Truncated after a crash and not available on physical replicas** |
| Locks | Row locks, advisory locks | Work stays tied to the database session or transaction | Doesn't fence external side effects |

Using these features can keep a small design to **one database**. They still share its CPU, memory, I/O and connections, so a busy queue or search workload can slow down checkout.

## 2. How Postgres scales

| Dimension | What helps | What doesn't |
|---|---|---|
| **Reads** | Indexes, memory, caching, read replicas | Replicas for reads that can't be stale, unless you manage freshness |
| **Writes** | Batching, fewer indexes, shorter transactions, faster I/O, a bigger primary, sharding | **Read replicas**: each one replays the primary's writes |
| **Data size** | Partitioning, archiving, sharding | Partitioning alone for more CPU: partitions still share a server |
| **Connections** | PgBouncer or another pooler; sensible pool limits | Raising `max_connections` indefinitely |
| **One hot row** | Append then aggregate, split counters, queue updates | More replicas; sharding by that same key |

**Partitioning** divides a table within one database. **Sharding** divides data across database servers. Only sharding adds primary write capacity.

### Why frequent updates get expensive
- **MVCC:** each update creates a new row version, and vacuum later cleans up the old one.
- **Indexes:** an update that isn't HOT (heap-only tuple) adds entries to the table's indexes. HOT needs free space on the same page and no change to indexed columns, apart from summarizing indexes such as BRIN. A lower `fillfactor` can help.
- **WAL:** changes are logged and sent to replicas. The first change to a page after a checkpoint may log the full page.
- **Long transactions and stale replication slots:** long transactions can block vacuum cleanup. Slots can retain WAL, and sometimes hold back cleanup too.
- **Wide rows:** changing one small field can rewrite a large row. Store fast-changing fields separately.

## 3. Rough scale bands

**These are starting points for discussion, not Postgres limits.** They assume short, indexed queries, small rows, good hardware, connection pooling and a mostly cached hot set. Joins, large rows, many indexes, random I/O or contention can lower them a lot. Strong hardware and simple queries can go well beyond them.

| Workload on one primary | Usually a comfortable start | Benchmark carefully | Have a scale-out plan |
|---|---|---|---|
| Simple indexed reads | Up to ~10K/s | ~10K–100K/s; consider replicas or a cache | Above ~100K/s |
| Small row writes (rows/s, batched where possible) | Up to ~2K/s | ~2K–20K/s | Above ~20K/s sustained |
| OLTP data | Up to ~1 TB | ~1–10 TB | Above ~10 TB, or sooner if restores miss the RTO |
| Updates to **one row** | Occasional | Tens to hundreds/s; depends on transaction time | When lock waits hurt p99 |

- **Rows/s isn't transactions/s.** One transaction can insert 1,000 rows. Transactions with several round trips cost far more.
- **One row has a ceiling.** If each transaction holds a row lock for 5 ms, that row can handle at most about **200 updates/s**, however large the server is.
- **Size alone isn't a reason to leave.** A large, mostly cold, partitioned table can be easier to run than a small table with heavy updates.

## 4. Try these first

Stop as soon as the target is met with enough headroom.

1. **Measure:** find the top queries, waits, locks, I/O, WAL rate, bloat and cache behaviour. Use `EXPLAIN (ANALYZE, BUFFERS)` and `pg_stat_statements`. `EXPLAIN ANALYZE` **runs the query**, so take care with writes.
2. **Fix queries and the schema:** add useful indexes, remove unused ones, avoid N+1 queries, use keyset pagination and shorten transactions.
3. **Pool and batch:** use PgBouncer, multi-row writes, `COPY` and bounded concurrency.
4. **Tune and scale up:** adjust memory, storage, checkpoints, autovacuum and hot-table settings.
5. **Partition and archive:** drop old partitions instead of running huge `DELETE`s.
6. **Offload reads:** use replicas for reads that can be stale, a cache for hot keys, and rollups for repeated aggregates.
7. **Move one workload:** for example, move search, analytics, blobs or rebuildable features, and keep transactions in Postgres.
8. **Shard or use distributed SQL:** when the **transactional writes or data** outgrow one primary.

## 5. From symptom to fix

| Symptom | Try in Postgres | If that's not enough |
|---|---|---|
| Repeated reads overload the CPU | Better indexes, replicas | Local cache or Redis/Valkey |
| Replica reads are stale | Read from the primary after a write; check the replayed LSN (log position); `remote_apply` where the latency is acceptable | Another store with the required read guarantee |
| Too many connections | Pooling and backpressure | Fewer concurrent queries; split services |
| WAL or I/O limits writes | Batch, drop indexes, narrow rows, scale up | Sharding, distributed SQL or distributed KV |
| Frequent updates cause bloat | HOT updates, `fillfactor`, autovacuum, separate hot columns | Coalesce upstream; move rebuildable state to KV |
| One row is locked | Shorter transactions, atomic SQL, split counters | Queue updates per key or reserve in blocks. **Changing stores alone won't fix it** |
| Analytics slow down checkout | Rollups; a separate replica, accepting lag and query conflicts | ClickHouse, Pinot, a warehouse or lakehouse |
| Search relevance or facets fall short | Tune full-text and trigram indexes | Elasticsearch/OpenSearch or Vespa, fed by CDC |
| Vector recall or p99 falls short | Tune index and filters; partition | A search or vector engine |
| Queue churn affects OLTP | Batch, partition, clean up, isolate | A managed queue or a log |
| Large blobs slow backups | Move the files, keep metadata | Object storage |
| Restore takes too long | Physical backups with point-in-time recovery (PITR), tested standbys, archiving | Smaller shards or another architecture |
| Several regions must accept writes | Give each record a home region | Distributed SQL or a multi-region KV store, depending on the invariants |

A replica helps with failover, but **it isn't a backup**: accidental deletes replicate too. Keep PITR backups and test restores.

## 6. Will Postgres lose acknowledged writes?

| Setup | After a primary crash and restart | After failing over to another node |
|---|---|---|
| Default durable settings, async standby | Committed data is recovered if storage survives and honours flushes | **The latest commits may be missing** on the promoted standby |
| Synchronous standby + `synchronous_commit=on` | Durable on the primary and the required standby(s) | Safe if you promote a standby known to have every acknowledged commit and the old primary is fenced off |
| `remote_apply` + synchronous standby | Same durability, and the commit is **visible on the required standby(s)** | Same promotion rules; commits take longer |
| `synchronous_commit=off` | Recent acknowledged commits may be lost, but the data stays consistent | Recent commits may also be missing |
| `fsync=off` | **Data may be corrupted beyond recovery** | Don't use this for data you need |

- `remote_apply` only adds this protection when `synchronous_standby_names` is configured. Reads are only fresh on standbys included in that wait, so **not every replica is guaranteed to be current**.
- With one required synchronous standby, commits can wait indefinitely if it goes down. Use enough standbys or a quorum for your availability target.
- Cloud databases may replicate storage differently. Check their documented failover guarantees.

## 7. Postgres or something else?

| Alternative | Postgres is better when... | The alternative is better when... |
|---|---|---|
| **Redis/Valkey** | Data must be durable, queries vary, and database latency is fine | Data is hot and rebuildable, and needs very low latency, TTLs or structures such as sorted sets |
| **DynamoDB** | Queries change often, joins matter, or portability matters | Access is known and key-based, and managed horizontal scaling matters |
| **Cassandra/ScyllaDB** | One primary is enough, or you need joins and broader transactions | Write volume is high, queries are known, and you need multi-node availability with tunable consistency |
| **MongoDB** | Data is relational, or JSONB covers the flexible fields | Most reads and writes use whole documents, and built-in sharding helps |
| **Distributed SQL** | One primary meets your targets; you want simpler operations and lower coordination cost | You need SQL transactions across shards, horizontal writes or automatic failover across nodes |
| **Elasticsearch/OpenSearch** | Search is basic and should update in the same transaction | You need advanced relevance, facets or independent search scaling |
| **ClickHouse/Pinot/Druid** | Aggregates are small or precomputed | You need fast aggregates over large event data with many users |
| **Warehouse/lakehouse** | Reporting is small and mostly operational | You need long history, large scans, many sources, BI or ML |
| **Kafka** | You only need a small job queue or an outbox | Many consumers need an ordered, replayable stream with separate scaling |

## 8. Postgres isn't the natural primary home for these

Even at a small scale, another tool is often a better fit:
- **Large files:** use object storage, with metadata in Postgres.
- **Data inside one process:** use a map. For a single-device or embedded app, use SQLite.
- **Infrastructure metrics:** use a monitoring system such as Prometheus.
- **Large one-off file analysis:** use DuckDB or a warehouse.
- **Secrets and keys:** use a secrets manager or KMS.
- **Existing platform standard:** if a managed store already meets the need, adding Postgres may be extra work.

## 9. Worked example: search personalization features

This tests the store choice in [premium-aware search personalization](../premium-search-personalization/README.md).

### Sizing

| Item | Calculation | Result |
|---|---|---|
| Feature reads | 100K searches/s × 1 user lookup | **100K reads/s** |
| Raw hot data | 10M daily users × 20 categories × 100 B | **20 GB** |
| Average record per user | 20 × 100 B | **~2 KB** |
| Network, if reading the full record | 100K/s × 2 KB | **200 MB/s (1.6 Gbps)** before overhead |
| Raw events | *Assume* 50 per user/day: 500M ÷ 86,400 | **~5.8K/s average** |
| Peak events | *Assume* 5× average | **~29K/s** |
| Writes after Flink coalescing | *Assume* ~3 events combined per write | **~10K/s** |
| Daily update, one row per user | 10M rows in 1 hour | **~2.8K rows/s** |
| Daily update, one row per user and category | 200M rows in 1 hour | **~56K rows/s** |

The assumed values drive the result, so **measure them in a real system**. Coalescing only helps when the same key gets several events within the window. If active users get one event each per window, it may hardly reduce writes.

**20 GB is only the raw data.** If Redis overhead is *assumed* to be 2×, that's about 40 GB. One replica makes it 80 GB, and a 70% memory target brings it to about **115 GB provisioned**. This is the total for all users. If each region holds only its own users, they share that total; if each holds a full copy, multiply by the number of regions. Load real sample data to measure the overhead.

### Can Postgres do it?

**Reads: possibly.** A cached primary-key lookup is a good fit for Postgres. With pooling, suitable hardware and replicas, 100K/s could work, so **read rate alone doesn't rule it out**. Replica lag also fits the freshness target if it stays within a few seconds.

**Writes: this is the harder part.**
- Rewriting one 2 KB JSONB row per user 10K times/s creates about **20 MB/s, or 72 GB/hour, of new row data** before compression, WAL and index overhead. Vacuum must keep up with the old versions.
- One row per user and category makes each update smaller. But a search across several categories reads more rows, and a full daily update changes 200M rows.
- Replicas spread the reads, but each one must also replay all the writes.
- Updating only changed values and spreading the daily job over several hours could reduce the load a lot.

| Scale or requirement | Choice | Why |
|---|---|---|
| 1K searches/s, ~100 writes/s | **Postgres only** | Another store adds cost without solving a problem |
| 10K searches/s, ~1K writes/s | **Postgres; add a cache only if p99 or load tests need it** | Likely workable with good modelling, pooling and perhaps a replica |
| 100K searches/s, ~10K writes/s, large daily update, ~5 ms lookup budget | **Redis or Aerospike** (benchmark Postgres as the baseline) | Data is keyed and rebuildable; sharding isolates this load and adds room to grow |
| Hot data becomes too expensive to keep in RAM | **Aerospike, ScyllaDB, DynamoDB or similar** | Disk or flash can lower memory costs, but check p99 and total cost |
| Features must update in the same transaction as orders | **Keep the authoritative value in Postgres** | Correctness matters more; publish a copy if reads need it |

**Final answer:** "Postgres can probably handle the key lookups. I'd use a KV store because **10K updates/s, large daily refreshes and a 5 ms lookup budget** would leave less headroom on one primary. Read replicas don't add write capacity. We can rebuild these features from the event log and lake, so we don't need Postgres's transactions for this copy. At a tenth of the load, I'd start with Postgres."

## 10. Questions you may be asked

**"Why not add read replicas?"**
They help when reads are the bottleneck and some staleness is fine. They don't add write capacity, and async replicas can lag or miss recent commits after a failover.

**"Why not shard Postgres?"**
It's a good choice when most queries and transactions include the same shard key, such as `tenant_id`. The hard parts are moving data between shards, cross-shard queries and transactions, global uniqueness, schema changes and very large tenants.

**"Isn't Redis always faster?"**
Redis avoids much of the work of a SQL query, but the network can take up much of the response time. If a cached Postgres lookup already meets p99, the difference may not matter. Data in process memory avoids the network entirely.

**"Why not use DynamoDB from day one?"**
It's reasonable if access patterns are stable, the team knows it, and managed scaling matters. It's a weaker choice if queries are still changing or need joins, or if portability matters.

**"When would you move away from Postgres?"**
Before headroom runs out, based on trends in p99, WAL and I/O, vacuum, replica lag, lock waits and **restore time**. Set the trigger from how long migration takes. If migration takes six months, start when forecast growth still leaves more than six months of safe capacity.

**"How would you move without downtime?"**
Take a consistent snapshot and stream changes from that exact log position. Backfill, then compare both stores using shadow reads. Shift reads gradually, then cut over writes with one clear owner at all times. Keep a tested rollback plan that includes writes made **after** cutover. Avoid unmanaged dual writes.
