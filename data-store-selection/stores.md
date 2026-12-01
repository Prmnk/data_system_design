# Data store guide

Use this after defining the access pattern in [README.md](README.md). Products overlap, and managed versions can differ, so check the guarantees for your version and configuration.

---

## 1. Compare store families

| Family | Best at | Usual atomic boundary | How it scales | Usual role |
|---|---|---|---|---|
| [In-process / embedded](#2-in-process-and-embedded-stores) | Data used by one process or device | Varies; SQLite supports ACID transactions | Each instance has its own data | Cache, local state, embedded database |
| [In-memory KV](#3-in-memory-stores-redis-valkey-memcached) | Hot keys, TTLs, simple data structures | Command; some multi-key support | Replicas and shards | Cache, derived serving store |
| [Durable KV](#4-durable-key-value-stores-dynamodb-aerospike) | Large-scale lookups by known key | Item; wider support varies | Automatic or managed partitions | Source of truth or serving store |
| [Wide-column](#5-wide-column-stores) | Heavy writes and ordered reads within a key | Row or partition; varies | Partitions across nodes | Source of truth or serving store |
| [Relational](#6-relational-databases-postgres-mysql) | Transactions, constraints, joins | Multi-row transaction | Scale up, replicas, manual sharding | **Default source of truth** |
| [Distributed SQL](#7-distributed-sql) | SQL transactions across shards | Distributed transaction | Automatic sharding | Source of truth |
| [Document](#8-document-databases) | Nested records read as a unit | Document; often multi-document transactions | Replica sets and shards | Source of truth or read model |
| [Search](#9-search-engines) | Text relevance, filters, facets | Document | Shards and replicas | Derived index |
| [Vector](#10-vector-search) | Similarity search | Varies | Varies | Derived index |
| [Real-time OLAP](#11-real-time-olap-clickhouse-pinot-druid) | Fast aggregates over fresh events | Batch or segment; varies | Shards and replicas | Derived analytics |
| [Warehouse / lakehouse](#12-warehouses-and-lakehouses) | Large scans, BI, history, ML | Table commit; multi-table support varies | Compute and storage scale separately | Historical analytics |
| [Object storage](#13-object-storage) | Large files at low cost | Usually one object | Managed, large scale | Source of truth for files; data lake storage |
| [Time-series](#14-time-series-databases) | Time-window queries and retention | Varies | Varies | Metrics or sensor history |
| [Graph](#15-graph-databases) | Deep, variable traversals | Often transactional; varies | Distributed traversals can be costly | Source of truth or derived view |
| [Logs and queues](#16-logs-and-queues) | Moving events and jobs | Message or batch; varies | Partitions or managed queues | Buffer, integration, sometimes event history |
| [Coordination](#17-coordination-stores) | Small, critical shared state | Conditional or multi-key operation | Small consensus group | Locks, leases, membership |

**If you only learn six,** learn Postgres, Redis/Valkey, DynamoDB or Cassandra, object storage with a lakehouse/warehouse, a search engine, and Kafka. Add real-time OLAP when users need fast analytics.

## 2. In-process and embedded stores

**Choose when** data is local to a process, device or stream partition, and avoiding a network call matters.

| Option | Use it for | Avoid it when |
|---|---|---|
| Map / Caffeine | Small, rebuildable lookups | Every instance must see updates immediately |
| RocksDB | Persistent local KV, stream-processing state | Many machines need to share it directly |
| SQLite | Devices, desktop apps, small single-node services | Many concurrent writers or built-in multi-node failover are required |
| DuckDB | Local analysis of Parquet, CSV or tables | You need a shared, high-concurrency transactional service |

- **Watch out for:** memory overhead, cold starts, backup and rebuild time, and different versions on different instances.
- **SQLite's default setup allows one writer at a time.** WAL mode lets readers continue during a write, but there's still only one writer. Avoid WAL mode on network filesystems.

## 3. In-memory stores: Redis, Valkey, Memcached

**Choose when** hot data needs low-latency shared access, TTLs or atomic operations on simple data structures.

| Data structure | Example |
|---|---|
| String / counter | Cached response, rate-limit count |
| Hash | User features; read several fields with `HMGET` |
| Sorted set | Leaderboard, time-ordered IDs |
| Set / Bitmap / HyperLogLog | Membership; yes/no flags; approximate unique counts |
| Stream | Small event stream, **if its durability and retention fit** |
| Geo index | Nearby drivers using recent locations |

| Choose | When |
|---|---|
| **Memcached** | You only need a simple, disposable cache |
| **Redis or Valkey** | You also need data structures, scripting, replication or persistence |
| **Flash or disk KV** | The hot data costs too much to keep in RAM |

Compare the features, client support, managed options and license for the **specific Redis or Valkey version**.

- **Durability:** AOF `everysec` can lose about 1 s of writes. RDB can lose everything since the last snapshot. Async failover can also lose acknowledged writes. `WAIT` can reduce the risk of loss, but doesn't make Redis Cluster strongly consistent.
- **Hot or slow keys:** one large command or Lua script can delay others. Split large values, limit results and avoid `KEYS` in production.
- **Cluster:** complex multi-key operations need all keys in one slot. `{user42}:cart` and `{user42}:profile` share a slot, but too much data under one hash tag creates a hot shard.
- **Memory:** include keys, per-item overhead, allocator fragmentation, replicas and memory used during snapshots or AOF rewrites. **Load sample data and measure.**
- **Eviction:** don't put caches and data you must keep under the same eviction policy.

## 4. Durable key-value stores: DynamoDB, Aerospike

**Choose when** you know the keys up front and need large, predictable, horizontally scaled key access.

### DynamoDB
- **Data model:** a partition key, plus an optional sort key for ordered queries within that partition.
- **Example:** `PK=USER#42`, `SK=ORDER#2026-12-01#981` lists a user's orders by date.
- **Consistency:** base-table reads are eventually consistent by default, with strong reads available. **Global secondary index (GSI) reads are always eventually consistent.**
- **Writes:** conditional writes can enforce item-level rules. Transactions support up to 100 unique items and 4 MB, and use more capacity.
- **Hot partitions:** each partition supports up to 3,000 read units/s and 1,000 write units/s. Adaptive capacity helps with uneven traffic, but doesn't remove the per-partition limit.
- **Capacity:** a 4.5 KB item uses **2 read units** for a strong read and **5 write units** for a standard write. A 4.5 KB counter therefore reaches its limit at about **200 writes/s**, so keep frequently changed items small.
- **GSIs:** an underprovisioned or hot GSI can slow writes to its **base table**. Choose its key as carefully as the main key.
- **Global tables:** the default mode replicates asynchronously and resolves conflicts with last-writer-wins. Multi-Region strong consistency has different limits, so check supported regions and features. Don't assume a transaction is atomic **across regions**.
- **TTL:** expired items may not be deleted immediately, so filter them when exact expiry matters.

### Aerospike
- **Choose when** you need low-latency KV and the dataset suits **flash/SSD**. A common setup keeps the primary index in RAM and the records on flash.
- **Size the index as well as the data.** With an in-memory index, RAM grows with the **number of records**, even if most are cold. Many tiny records can use a lot of it.
- **Check:** consistency mode, replication, failover, backups, licensing and edition, and p99 under load.

| Situation | Usually a better fit |
|---|---|
| Managed AWS service, variable traffic, known queries | DynamoDB |
| High-throughput flash workload and a team able to run it | Aerospike |
| Hot data fits in RAM and needs data structures | Redis/Valkey |
| Changing filters, joins or cross-record rules | Postgres or distributed SQL |

## 5. Wide-column stores

**Choose when** you have high sustained writes, predictable queries, and rows grouped under a key. Design tables around queries, and expect to store some data more than once.

| Store | Main strength | Be careful with |
|---|---|---|
| **Cassandra** | Multi-node availability, tunable consistency, multiple datacenters | Repairs, tombstones, large partitions, JVM operations |
| **ScyllaDB** | Cassandra-compatible API with a shard-per-core design | Compatibility, licensing, data modelling, hot shards |
| **HBase** | Strongly consistent **single-row** operations; fits Hadoop environments | Operational complexity, hot regions, failover |
| **Bigtable** | Managed, sorted row-key access at large scale | Row-key hotspots; **replication between clusters is eventually consistent** |

**Example for chat:** `PRIMARY KEY ((conversation_id, day), message_id)` with `message_id` in descending order.
- `message_id` must be **unique and sort by time**. Time alone can collide.
- Daily partitions may be too large for busy chats and too small for quiet ones. Choose the bucket from the **largest conversation's** rate. To load recent messages, read newer buckets first and stop once the page is full.
- A common guideline is to keep Cassandra partitions **below about 100 MB**. This isn't a hard limit. Also watch row counts, tombstones and read p99.

**Good to know**
- **Cassandra:** `QUORUM` reads and writes usually overlap, but that doesn't provide transactions or full linearizability. Lightweight transactions support conditional updates within one partition at higher latency. Features for broader transactions vary by version, so check before relying on them.
- **Cassandra batches:** use them for related changes, **not for bulk loading across partitions**. Logged batches help ensure all changes are eventually applied, but don't provide isolation across partitions.
- **Row-key hotspots:** increasing keys, such as timestamps, can send HBase or Bigtable writes to one range. Put a well-distributed field first.
- **Avoid it when** you need joins, flexible filters, frequent deletes or transactions across many partitions.

## 6. Relational databases: Postgres, MySQL

**Choose when** data has relationships, rules and transactions, or its query patterns are still changing. **This is the default source of truth.**

| | Postgres | MySQL (InnoDB) |
|---|---|---|
| **Strong at** | Rich SQL, data types, extensions, varied indexes | Mature OLTP, wide support, clustered primary keys |
| **Storage behaviour** | Heap tables; updates create new row versions | Rows are stored in primary-key order; secondary indexes include the primary key |
| **Watch out for** | Vacuum, bloat, WAL, connection count | Primary-key size and order, undo history, locks |
| **Choose it when** | You want its features, or the team knows it | Your team or platform already runs MySQL well |

- **Keys:** include the columns used by common filters and ordering. For a tenant's recent orders, use `(tenant_id, created_at DESC, id DESC)` with keyset pagination.
- **IDs:** random UUIDs can make B-tree writes less efficient. Time-ordered IDs improve locality, but **reveal rough creation times** and can create hotspots in range-sharded systems.
- **Transactions:** keep them short. Don't make remote calls while holding locks.
- **Isolation:** Postgres defaults to **Read Committed**, and InnoDB to **Repeatable Read**. Similar names don't mean identical behaviour. For rules that cover several rows, use constraints, suitable locks or serializable transactions with retries.
- **Scaling:** see [postgres-first.md](postgres-first.md). **Vitess** adds sharding for MySQL, and **Citus** adds distributed tables to Postgres. Check which queries and transactions each supports across shards.

## 7. Distributed SQL

**Choose when** transactional data needs horizontal writes or automatic multi-node failover, **and** important transactions may cross shards.

| Store | Consider it when |
|---|---|
| **Spanner** | You use Google Cloud and need managed, strongly consistent transactions across regions |
| **CockroachDB** | You want Postgres wire compatibility and flexible deployment |
| **YugabyteDB** | You want a distributed SQL API with strong Postgres compatibility |
| **TiDB** | You want MySQL compatibility, with optional columnar replicas for analytics |

- **Isolation:** check the default and the level you need. For example, TiDB's default is snapshot isolation, even though it uses the name `REPEATABLE READ` for MySQL compatibility. It isn't serializable.
- **Locality:** keep data used together in the same shard or region. Cross-region writes and some strong reads pay for network round trips.
- **Contention:** hot rows and serialization conflicts still happen. Retry the **whole transaction** when required, and keep external side effects out of it.
- **Keys:** avoid increasing keys that send all new writes to one range.
- **Compatibility:** Postgres or MySQL compatibility is never complete. Test extensions, locks, migrations, query plans and drivers.
- **Skip it when** one primary meets your needs. It adds coordination, cost and operational work.

## 8. Document databases

**Choose when** one nested record is usually read and updated together, and fields vary between records. MongoDB is a common option. **Example:** a product with attributes that vary by category.

| Embed data when | Reference it when |
|---|---|
| You read it together | You read or update it separately |
| It has a clear size limit | It can keep growing |
| Its parent owns it | Many records share it |

- **Avoid unbounded arrays.** MongoDB documents have a 16 MB limit, but large documents often cause problems much sooner.
- **Use validation.** Flexible fields still need schema rules and versions.
- **Transactions:** single-document writes are atomic, and MongoDB also supports multi-document transactions. If **most** operations need them, consider a relational database.
- **Durability and reads:** choose write concern, read concern and read preference together. Majority writes help protect acknowledged data during failover, but secondary reads can still be stale.
- **Sharding:** choose a key with many values that appears in common queries and spreads traffic. Queries without it may contact every shard.
- **JSONB or MongoDB?** Use JSONB when flexible fields are part of relational data. Consider MongoDB when document access is the main need.

## 9. Search engines

**Choose when** users need relevance, text analysis, typo tolerance, filters and facets. Keep the authoritative data elsewhere.

| Option | Consider it when |
|---|---|
| **Postgres full-text + `pg_trgm`** | Search is modest and you want fewer systems |
| **Elasticsearch / OpenSearch** | You need mature text search, filters, facets or log search |
| **Vespa** | You need large-scale retrieval and custom or ML ranking together |

- **Freshness:** indexed documents may not appear in search until the next refresh. Elasticsearch commonly refreshes active indices about once a second, but idle indices may behave differently. Fetching by ID and searching can have **different freshness**.
- **Filters:** use exact-value fields for exact matches. Filter context skips scoring and may be cached, but **not every filter is cached**.
- **Mappings:** define them explicitly. Too many dynamic fields can cause a **mapping explosion**.
- **Pagination:** avoid deep `from/size`. Use `search_after`, with a point-in-time (PIT) view when pages must stay consistent.
- **Shards:** too many small shards add overhead, while large ones slow recovery. Test with realistic data.
- **Reindexing:** build a new index, catch up on changes, verify it, then **switch an alias**. Handle updates and deletes during the rebuild.
- **Permissions:** apply access filters **during** retrieval. Filtering later can leave too few results or leak information through counts and facets.

## 10. Vector search

**Choose when** you need similar text, images or other items based on embeddings. First decide whether you need **approximate** search at all.

| Situation | Start with |
|---|---|
| Small collection | Exact search, which returns the true nearest neighbours and is the **baseline for measuring recall** |
| Vectors live beside Postgres data | `pgvector` |
| Text + vectors + filters | A search engine with hybrid retrieval |
| Large, specialised vector workload | A dedicated vector engine, such as Milvus, Qdrant or Pinecone |
| Local library or custom service | FAISS. It's a **library**, so you provide serving, updates and recovery |

**Raw size:** `vectors × dimensions × bytes per value`. For example, 100M × 768 × 4 B ≈ **307 GB**. That excludes IDs, metadata, indexes, replicas and rebuild space. Quantization saves memory but can lower recall.

| Index | Strength | Trade-off |
|---|---|---|
| **HNSW** | Good recall and latency | More memory and slower builds |
| **IVF** | Searches selected clusters; often cheaper to build | Recall depends on training, data changes and clusters searched |
| **PQ or other quantization** | Uses less memory | Lower accuracy; may need to re-rank using full vectors |
| **Disk-based ANN** | Supports indexes larger than RAM | SSD performance affects latency |

- Measure **recall@K and p99 together** using real filters and peak load.
- Filters can cause **too few results** or lower recall. Test filters that match few items and how the engine applies them.
- Similarity doesn't guarantee that a result is correct or allowed. Enforce permissions, and use keyword search for exact IDs.
- Store the embedding model and version. **Don't compare vectors from incompatible models.** Build a new index, test it, then switch.

## 11. Real-time OLAP: ClickHouse, Pinot, Druid

**Choose when** users need fast filters and aggregates over large, fresh event data.

| Store | Often a good fit for | Check carefully |
|---|---|---|
| **ClickHouse** | Flexible analytical SQL, large scans, logs/events, materialized views | Batch inserts, joins, concurrency, update behaviour |
| **Pinot** | **User-facing analytics** with many concurrent queries; specialised indexes, including star-tree | Segment and index design, upserts, operational complexity |
| **Druid** | Time-based event analytics, stream ingestion, pre-aggregation (rollup) | Rollup choices, joins, updates, number of services |

These products overlap, so **test your real queries, data, concurrency and late updates**.

- **Layout:** partition mainly for pruning and retention. Sort or index by common filters. Too many partitions or small files add overhead.
- **ClickHouse keys:** the primary key is normally a **sparse index that doesn't enforce uniqueness**. `ReplacingMergeTree` removes duplicates during background merges, so queries may still see them. `FINAL` can remove them at read time, at extra cost.
- **Rollups:** pre-aggregation cuts query cost but can remove detail. Keep raw history if you may need new dimensions.
- **Pinot key lookups:** Pinot supports indexed, selective queries and upserts. But if you only need `get(user_id)`, **a KV store is usually simpler** and better suited.
- **Duplicates:** test retries, replays and late corrections. Ingestion guarantees don't remove every duplicate created upstream.
- **Avoid it when** you need frequent single-row updates or broad OLTP transactions.

## 12. Warehouses and lakehouses

**Choose when** you need large scans, historical analysis, BI, data science or ML training.

| | Warehouse | Lakehouse |
|---|---|---|
| **Examples** | Snowflake, BigQuery, Redshift | Delta, Iceberg or Hudi tables on object storage, queried by engines such as Spark or Trino |
| **Strong at** | Managed SQL, BI, governance, concurrency | Open table formats, several engines, data engineering and ML |
| **You manage more of** | Usage cost, workload limits, data layout where exposed | Table maintenance, catalog and engine compatibility, unless managed |

**They overlap:** many warehouses read open tables, and lakehouse platforms offer warehouse-style SQL. Choose based on the required engines, governance, skills, portability and **measured cost**.

- **Parquet is a file format.** Delta, Iceberg and Hudi are **table formats** that add features such as atomic table commits, schema changes and snapshots. Multi-table transactions depend on the catalog and engine.
- **Layout:** partition by common filters that don't create too many small groups. For high-cardinality columns such as `user_id`, consider clustering, sorting or bucketing.
- **Small files:** compact them. Around **128 MB–1 GB** is a common starting range, but the best size depends on the engine, table and updates.
- **Streaming writes:** commit in batches. Frequent tiny commits create many files and metadata.
- **Snapshots:** they help with rollback, but **aren't a complete backup**. They eventually expire, and they share the table's storage and permissions. Deleted data may also remain in older snapshots until cleanup, which affects privacy deletion.
- **Avoid it when** an API needs a single row in low milliseconds. Publish that data to a serving store.

## 13. Object storage

**Choose when** you store files, media, backups, raw data or lakehouse files.

- **Uploads:** store metadata and status in a database, then let clients upload directly with short-lived, limited signed URLs. Check the size, type, checksum and any required malware scan **before** marking a file ready. Clean up abandoned uploads.
- **Latency:** S3 says applications can achieve about **100–200 ms** for small objects or the first byte of larger ones. Use a CDN or cache when needed. Some storage classes are faster but have different availability and features.
- **Throughput:** S3 supports at least **3,500 writes/s or 11,000 GET/HEAD requests/s per partitioned prefix**. Scaling is gradual. Use multipart uploads and range reads for large files.
- **Consistency:** S3 has strong read-after-write consistency, but **can't update several keys atomically**. With simultaneous PUTs to one key, the latest timestamp wins. Conditional writes can prevent unwanted overwrites, while table formats coordinate multi-file changes.
- **Protection:** use versioning, lifecycle rules, encryption, limited access and object lock when required. Versioning alone doesn't protect against **someone allowed to delete versions**.
- **Cost:** include requests, retrieval, data transfer, minimum storage periods and old versions.

## 14. Time-series databases

**Choose when** queries cover time windows and you need high ingestion, rollups and automatic retention.

| Option | Good fit | Watch out for |
|---|---|---|
| **Prometheus** | Infrastructure metrics and alerts | High label cardinality; local storage isn't a clustered, long-term store |
| **Prometheus-compatible long-term storage** (Mimir, Thanos, VictoriaMetrics) | More scale or longer retention | Extra components and query cost |
| **TimescaleDB** | Time-series data that needs Postgres SQL and joins | Primary capacity; feature availability and licensing |
| **InfluxDB** | Dedicated metric or sensor workloads | Features differ by version; check cardinality support |
| **ClickHouse** | Large event and telemetry analytics | Batched ingestion and schema design |

- **Cardinality** is the number of unique label combinations. 1,000 hosts × 100 endpoints × 10 statuses could create **1M series per metric**. Histograms multiply this further.
- **Never use request IDs or unbounded user IDs as Prometheus labels.** Put them in logs, traces or an event store.
- **Set rules for late data:** decide how long to wait and how to correct rollups.
- **Keep detail at different levels:** for example, raw data for 7 days, 1-minute data for 90 days and hourly data for 2 years. **You can't recover deleted raw detail from rollups.** Store histograms or sketches, because you can't calculate an overall p99 by averaging smaller p99s.

## 15. Graph databases

**Choose when** users often follow **variable or deep relationships**, such as permission paths, fraud networks or dependencies. Neo4j and Neptune are common options.

- **Start with Postgres** for one or two known hops, or modest recursive queries. Related data alone isn't a reason to use a graph database.
- **Limit depth and results.** If each node has 100 neighbours, three hops could reach **1 million paths** before removing duplicates.
- **Plan for supernodes:** a node with millions of edges can dominate a query. Filter by edge type or time, set limits or precompute results.
- **Sharding is difficult** because traversals can cross machines often.
- **For batch graph algorithms,** such as PageRank, consider a graph-processing engine instead of an online graph database.
- **For authorization,** a dedicated relationship-based authorization system may fit better. Check its consistency: a stale permission can **wrongly allow access after it's revoked**.

## 16. Logs and queues

A **log** keeps messages for a set time, so consumers can replay them. A **queue** normally gives each job to one worker and removes it after acknowledgement.

| Option | Use it for | Watch out for |
|---|---|---|
| **Postgres outbox** | Saving data and its event in one transaction | Publishing lag and cleanup |
| **Postgres jobs table** | Modest job volume, especially jobs created with database changes | Extra OLTP load and table churn |
| **Kafka / Redpanda** | High-throughput events, replay, independent consumers | Partition keys, lag, retention, operations |
| **Pulsar** | Streaming and queue-style subscriptions with separate storage | More moving parts; ordering depends on subscription type |
| **Kinesis / Google Pub/Sub** | Managed event delivery in the cloud | Different ordering, replay and throughput rules |
| **SQS** | Managed job queue on AWS | Standard queues may duplicate or reorder messages; FIFO queues order within a message group |
| **RabbitMQ** | Flexible routing and work queues | Queue type and durability. Classic, quorum and stream queues behave differently |

- **Ordering:** Kafka orders records within a **partition**, not a whole topic. Processing in parallel without care can still break that order.
- **Parallelism:** in a standard Kafka consumer group, each partition goes to one consumer, so the partition count limits active consumers. Share groups work differently. Adding partitions can move keys and **break per-key ordering across the change**.
- **Sizing:** Kafka storage ≈ `ingest/s × retention seconds × replication factor`, before index overhead and spare space. For example, 50 MB/s × 7 days × 3 ≈ **91 TB**, based on the stored, compressed rate.
- **Compacted topics:** these keep at least the latest value per key, not every change. They're useful for rebuilding current state, **not for audit history**. Old values may remain until compaction, and tombstones are eventually removed.
- **Large messages:** save the data in object storage and send a reference. Keep the object for at least the replay period.
- **Exactly-once:** Kafka transactions can cover Kafka reads and writes. **A database update or email isn't automatically included**, so external actions must be idempotent or use a supported transaction.
- **Visibility timeout:** if a job runs longer than its timeout, another worker may receive it. Extend the timeout, make jobs idempotent, and use leases with fencing where needed.
- **Backpressure:** limit queue growth, monitor the oldest message's age, and decide when to slow producers or reject work.

## 17. Coordination stores

**Choose when** a small amount of critical state needs consensus, such as leader election, leases or membership. Common choices are **etcd, ZooKeeper and Consul**.

- **Don't use them for general application data.** Keep values small and limit write rates and watches.
- **Leases aren't enough by themselves.** A paused worker may resume after its lease expires. Give each owner an **increasing fencing token**, and have the target atomically reject older tokens.
- **Quorum:** use an odd number of voting members: 3 can tolerate 1 failure, and 5 can tolerate 2. Place them in **separate failure zones** with low latency between them.
- **Use what you have:** Kubernetes Leases, Postgres locks or cloud services may be enough, if their failure behaviour fits.
- **Redis locks** can reduce duplicate work. Don't rely on them alone **when two owners could corrupt data**.

## 18. Close calls

| Choice | Choose the first when... | Choose the second when... |
|---|---|---|
| **Postgres or MySQL** | You want its SQL features, types or extensions | Your team or platform is built around MySQL |
| **Redis or Memcached** | You need data structures, replication or persistence | You only need a simple, disposable cache |
| **Redis or Aerospike** | Hot data fits in RAM, or data structures matter | Large keyed data suits flash and an in-memory index |
| **DynamoDB or Cassandra** | You're on AWS and want a managed service | You need portability or control over multi-datacenter replication |
| **Cassandra or Bigtable** | You want tunable replication and flexible deployment | You're on Google Cloud and want managed, ordered row-key access |
| **MongoDB or Postgres JSONB** | Most access uses whole documents | Flexible fields sit alongside relational data |
| **Sharded Postgres or distributed SQL** | Most transactions stay within one shard | Cross-shard transactions and automatic sharding matter |
| **pgvector or a vector engine** | Vectors live beside Postgres data and tests pass | You need separate scaling or specialised search |
| **ClickHouse or Pinot** | You need flexible analytical SQL | You need high-concurrency, predefined user-facing queries |
| **Real-time OLAP or warehouse** | Users need fast results on fresh data | You mainly need wide analysis, long history and governance |
| **Warehouse or lakehouse** | You want managed SQL and BI with less engine work | You need open tables across several engines |
| **Kafka or a queue** | You need replay or several independent consumers | Each job should normally go to one worker |
| **Elasticsearch or ClickHouse for logs** | Text search and relevance matter most | Structured filters and aggregates matter most |

These are **starting points, not universal winners**. Test realistic data and key skew, peak load, failures, recovery and total cost.
