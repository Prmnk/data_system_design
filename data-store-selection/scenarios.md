# Scenario guide

Use these as **starting points**. Replace the assumptions with your requirements, then run the checks in [README.md](README.md).

**How to read the tables**
- **Source of truth:** the store that owns the data.
- **Serving or derived stores:** extra copies to add **only if needed**. Every copy needs a rebuild plan.
- **When Postgres is enough:** when you can keep a smaller design simple. "Modest" means your load tests meet the targets with room for growth and failover. See the [scale bands](postgres-first.md#3-rough-scale-bands).
- **KV** means a durable key-value or wide-column store, unless it says cache.

---

## 1. Find a scenario by its main need

| Main need | Start here | Example |
|---|---|---|
| Fast reads, rare changes, small data | Process memory + versioned snapshot | Product features, config |
| Fast reads, rare changes, large data | Source database + cache/CDN or KV | Catalog, URL redirects |
| Fast writes, occasional reads | Durable log → batched files in object storage | Audit archive, clickstream |
| Fast writes, recent reads for each entity | Partitioned KV `(entity, time)` | Chat, device history |
| Fast reads and writes, rebuildable | Durable input → stream processor → Redis/KV | Features, live counters |
| Fast reads and writes, must not lose data | Replicated OLTP or KV with the required consistency | Carts, sessions |
| Multi-record rules | Postgres → sharded Postgres or distributed SQL | Payments, bookings |
| Fresh aggregates for many users | Event log → real-time OLAP | Seller analytics |
| Large historical scans | Object storage + lakehouse/warehouse | BI, ML training |
| Text or similarity search | Source database → search/vector index | Product search, RAG |
| Temporary, disposable state | Local memory or Redis with a TTL | Presence, response cache |
| Offline use on a device | SQLite + sync service | Field app |

## 2. Transactions and business records

| Scenario | Source of truth | Serving or derived stores | When Postgres is enough | Main trap |
|---|---|---|---|---|
| **User accounts** | Postgres | Cache; search index for admins | **Usually** | Keeping access after account changes because of stale caches |
| **Orders** | Postgres; shard by customer or merchant if needed | Search, warehouse, order-history view | **Usually**, until one primary can't meet the targets | Choosing a shard key that helps customers but makes merchant queries hit every shard |
| **Payments / ledger** | Postgres or distributed SQL, with balanced, **append-only entries** | Balance view, warehouse, reconciliation | One primary meets write, RPO and RTO targets | Updating a balance without a record; retrying a payment without an idempotency key |
| **Wallet balance** | Same transactional store as the ledger | Stale display cache, **never used to approve spending** | Account-level contention is manageable | Checking a cached balance, then spending |
| **Inventory** | Postgres conditional update/reservation | Approximate display cache | Demand per item is manageable | Separate read and decrement steps can oversell |
| **Seat or hotel booking** | Postgres constraints + transactions | Availability search index | **Usually** | Treating search availability as a confirmed booking |
| **Shopping cart** | Postgres or DynamoDB | Redis | Cart traffic is modest | Keeping the only copy in a cache with eviction |
| **Promo code with limited uses** | Transactional store with unique redemption records | Display counter | Contention on each code is manageable | Letting retries count twice |
| **Multi-tenant SaaS** | Postgres, with `tenant_id` in keys and access rules | Replicas, warehouse | **Usually**; move large tenants to their own shard | Missing tenant filters; one busy tenant slowing down others |
| **Permissions** | Postgres or a dedicated authorization system | Short-lived cache, if the revocation limit allows | Rules and relationship depth are modest | A stale cache keeps access **after it's revoked** |
| **Workflow state** | Postgres or a durable workflow engine | Queue for workers | Workflow volume is modest | Holding a database transaction open during remote calls |

## 3. Key lookups and temporary data

| Scenario | Source of truth | Serving or derived stores | When Postgres is enough | Main trap |
|---|---|---|---|---|
| **URL shortener** | Postgres or DynamoDB by `short_code` | CDN/cache; analytics log | The database can handle cache misses **and a cold cache** | Updating a click count in the redirect row; permanent browser redirects hiding clicks and link changes |
| **Login sessions** | Redis if logging users out is OK; otherwise Postgres/KV | Local cache, if the revocation limit allows | Session traffic is modest | Forgetting how to revoke self-contained tokens |
| **User profiles/preferences** | Postgres or KV | Cache-aside | **Usually** | Users don't see their own updates |
| **Online features** | Event history + offline store | Redis, Aerospike or DynamoDB | Traffic is modest; see the [worked example](postgres-first.md#9-worked-example-search-personalization-features) | Serving values that can't be traced, versioned or rebuilt |
| **Small reference data** | Postgres or a versioned object | **Process memory** | As the source; instances don't need a query per request | A network call for every request; mixing parts of different versions |
| **Feature flags** | Postgres or a flag service | Local snapshot with a last-known-good fallback | **Usually** | Making every request depend on the flag service |
| **Idempotency keys** | **Same transactional store as the business change** | Cache completed results | **Usually** | Saving only in Redis, so eviction or failover allows a duplicate |
| **Rate limiting** | Policy in Postgres/config; counters in atomic Redis operations or at the gateway | Local token allowance, if some overshoot is OK | Low traffic, or limits that need a permanent record | Assuming per-server limits add up to an exact global limit; not choosing fail-open or fail-closed |
| **API response cache** | Original service/database | CDN, local cache or Redis | Skip the cache if the origin meets its targets | Sharing private responses between users |
| **Presence ("online now")** | No durable source needed for temporary status | Redis TTL + heartbeats; pub/sub | Small user base and infrequent heartbeats | Writing every heartbeat to OLTP; expecting exact status |
| **Short-lived verification codes** | Redis or Postgres, based on the security/RPO needs; store a **keyed hash** | None | **Usually** | Not limiting attempts; not checking and consuming the code **atomically**; a failover making a used code valid again |

## 4. Social, messaging and feeds

| Scenario | Source of truth | Serving or derived stores | When Postgres is enough | Main trap |
|---|---|---|---|---|
| **Chat messages** | Cassandra, ScyllaDB, DynamoDB or Bigtable by `(conversation, bucket)` | Cache for recent messages; search index | Messages and history are modest | One partition per conversation forever; using timestamps as unique IDs |
| **Read receipts** | KV by `(conversation, user) → last_read_position` | Cache | Update rate is modest | One row per message per reader; moving the position **backwards** on retry |
| **Social feed** | Posts and follows in OLTP/KV | Redis/KV feed of **post IDs**, plus celebrity posts loaded on read | Build feeds on read while follow counts are modest | Writing a celebrity post to millions of feeds at once |
| **Likes** | Unique `(post_id, user_id)` record | Counter updated asynchronously | Like volume is modest | Counting retries twice; updating one counter row for every like |
| **View counts** | Event log, or aggregated counters if losing raw data is OK | Split counters; OLAP | Batched updates are modest | Updating a row for every view; promising exact counts without removing duplicates |
| **Comments** | Postgres or document store/KV by post | Cache for popular posts | **Often** | Loading an unlimited thread; using offset pagination |
| **Notifications** | Postgres/KV by user; outbox for events | Queue for delivery; unread-count view | Volume is modest | Treating a successful send as proof of delivery; duplicates after retries |
| **Social graph** | OLTP/KV with **both** follower and following lists | Cache; offline graph processing | Known queries and one or two hops are modest | Letting the two lists disagree; deep queries during requests |
| **Collaborative editing** | Durable operation log + snapshots | In-memory active document | Modest activity, with operations and snapshots in Postgres | Last-write-wins overwriting edits; never compacting operations |
| **Ephemeral messages** | KV with TTL, checked on read | Cache | Volume is modest | Assuming a TTL also removes backups, caches, search copies and downloads |

For collaborative editing, use **operational transformation (OT)** or **CRDTs** to merge concurrent edits. The database stores the operations, but doesn't resolve their meaning for you.

## 5. Search, recommendations and AI

| Scenario | Source of truth | Serving or derived stores | When Postgres is enough | Main trap |
|---|---|---|---|---|
| **Product catalog** | Postgres or document database | Cache/CDN; search index | **Often**, with JSONB for varied attributes | Letting browsing traffic overload catalog updates |
| **Product search** | Catalog database | Elasticsearch/OpenSearch or Vespa through CDC/outbox | Search and facets are basic | Treating indexed stock or prices as final at **checkout** |
| **Autocomplete** | Catalog + query history | In-memory trie/FST or search suggester; cache | Prefix or trigram search is modest | Showing private or unsafe queries; a remote lookup for every keystroke |
| **Document search** | Object storage + metadata database | Search index | Extracted text and query volume are modest | Checking permissions only **after** retrieving the top K |
| **RAG** | Original documents + permissions/version metadata | Keyword + vector index, optional reranker | Full-text + `pgvector` pass quality and p99 tests | Outdated chunks; missing source versions; permission leaks |
| **Recommendations** | Event history + catalog | Precomputed candidates in KV; online features; ranking service | Batch recommendations are modest | Serving only batch results when recent activity matters; no fallback |
| **Image similarity** | Object storage + metadata | Vector index | Exact search or `pgvector` meets the targets | Comparing embeddings from different models |
| **Nearby places** | Postgres + PostGIS | Search/geo index or cache | **Often** | Computing distance to every place before filtering by area |
| **Live driver matching** | Trips/assignments in OLTP; driver locations are temporary | Redis geo or in-memory grid; location log if history is needed | Location updates are modest | Treating a nearby result as an **assignment**; old locations with no TTL |
| **ML experiment tracking** | Metadata database + object storage | Analytics store | **Usually**, for metadata | Storing large model files in database rows |

Redis Geo stores members in a sorted set, where **individual members don't have a TTL**. Track each driver's last update, filter out old locations and remove stale members. Confirm assignments with an atomic update in the source of truth.

## 6. Events, analytics and monitoring

| Scenario | Source of truth | Serving or derived stores | When Postgres is enough | Main trap |
|---|---|---|---|---|
| **Clickstream** | Kafka as a buffer, then raw history in object storage | Flink; OLAP; lakehouse | Small event volume | Kafka retention shorter than the longest outage or replay; many tiny files |
| **User-facing analytics** | Raw events in object storage/log | ClickHouse, Pinot or Druid | Rollups are few and predictable | Missing tenant filters; losing needed detail in rollups |
| **Live operations dashboard** | Operational records + events | OLAP or Postgres rollups | Queries are modest and kept away from OLTP | Showing numbers without their **freshness** |
| **BI / finance reports** | Transactional records | Warehouse/lakehouse with checked, versioned datasets | Reporting is small | Mixing live and closed-period data; not reconciling with the ledger |
| **Infrastructure metrics** | Monitoring system | Long-term metrics storage | Usually use a monitoring system instead | User or request IDs as metric labels |
| **Application logs** | Log pipeline + object archive if retention matters | Search engine or ClickHouse | Very small internal tool | Secrets or personal data in logs; indexing every field |
| **Distributed traces** | Tracing backend; often object/columnar storage | Trace-ID and attribute indexes | Usually use a tracing system instead | Sampling away important errors; unlimited attributes |
| **IoT sensor history** | Durable ingest + time-series, KV or columnar store | Latest-value KV; rollups | Device count and retention are modest | Trusting device clocks; not handling late or duplicate readings |
| **Latest device state** | KV/Postgres, updated only by a **newer version** | Cache | Update rate is modest | A late reading replacing newer state |
| **Audit trail** | Append-only database/log + protected archive, based on compliance needs | Search or warehouse | Volume is modest and access controls are strong | Calling it tamper-proof when admins can edit it; writing the audit record separately from the business change |
| **Trending items** | Event log if it must be rebuilt | Flink window + Redis or OLAP | Periodic SQL is fast enough | Bot traffic; unclear time windows and late-event rules |
| **Unique visitors** | Raw events if recomputation is needed | HyperLogLog by time period, or exact OLAP | Exact distinct counts are modest | Adding daily unique counts to get monthly uniques |
| **A/B testing** | Versioned assignment rules + exposure events | Warehouse; OLAP for live checks | Small experiments | Analysing assigned users when the metric needs **exposed** users; changing assignments mid-test |

Daily unique counts can't be added together because a person may visit on several days. Compatible HyperLogLog sketches can be **merged** to estimate monthly uniques.

## 7. Data platforms and ML

| Scenario | Source of truth | Serving or derived stores | When Postgres is enough | Main trap |
|---|---|---|---|---|
| **CDC ingestion** | Source database | Log → raw data lake → clean tables | As the source or a small target; a replica may be enough for reports | A gap between the snapshot and changes; missing deletes or schema changes |
| **Bronze / Silver / Gold** | Retained raw data plus versioned code and reference data | Object storage + Delta/Iceberg tables | Not usually at data-lake scale | Treating Bronze as complete after dropping fields or files |
| **Slowly changing dimensions** | Source history or a Type 2 table | Current-state view | Dimensions are modest | Overlapping validity dates; confusing **business time** with **load time** |
| **Batch feature training** | Lakehouse/warehouse with event and availability times | Training files/datasets | Small datasets | Using data that **wasn't available** at prediction time |
| **Online + offline feature store** | Event/source history + offline records | Redis, Aerospike or DynamoDB for online reads | Small scale may use Postgres for both | Backfills replacing newer online values; inconsistent definitions |
| **Fraud detection** | Durable transactions/events; saved decision and feature versions | Flink state; online KV; offline lakehouse | Volume and time-window features are modest | Counting the current payment twice; no plan for late features |
| **Training datasets** | Versioned object/lakehouse data | Local SSD cache | Small tabular datasets | Data changing under a fixed label; reading millions of tiny files |
| **Model artifacts** | Object storage + model registry metadata | Local disk/memory on serving hosts | As the metadata store | Deploying a model with the wrong preprocessing or features |
| **Reverse ETL** | Warehouse for the modelled value; target app for its own fields | Target API, keyed by a stable ID | Small sync metadata and control state | Overwriting newer edits; ignoring API limits and partial failures |
| **Data catalog / lineage** | Catalog metadata database | Search index; graph view if useful | **Often** | Outdated lineage; treating catalog permissions as enforced everywhere |
| **Cross-company data sharing** | Governed lakehouse/warehouse tables | Secure sharing, clean room or file export | Sharing small datasets through an API | Failing to test tenant isolation; assuming revoking access deletes **exported copies** |

## 8. Files, devices, jobs and global systems

| Scenario | Source of truth | Serving or derived stores | When Postgres is enough | Main trap |
|---|---|---|---|---|
| **Images and video** | Object storage + metadata database | CDN; processed versions | For **metadata**, usually | Sending all files through app servers; showing a file before its checks pass |
| **File sync** | Object chunks + transactional file/version metadata | Local SQLite index; CDN if suitable | For metadata, until one primary reaches its limits | Publishing metadata before every chunk is safely uploaded; overwriting conflicts |
| **Content deduplication** | Object storage keyed by content hash + ownership metadata | Optional hash cache | For metadata, usually | Sharing across tenants can reveal that **someone else has a file**; deleting a shared chunk too early |
| **Mobile app offline mode** | Local SQLite for **unsynced changes**; server database once accepted | Sync log + version/cursor | As the server database, often | Losing pending edits; assuming device clocks set the correct order |
| **Browser app offline mode** | IndexedDB for unsynced data; server database once accepted | Service worker cache for files | As the server database, often | The browser deleting local data; leaving private data after logout |
| **Edge configuration** | Central database + signed, versioned snapshot | Local disk and memory | As the central store, usually | Not keeping a safe version when disconnected; allowing unsafe rollback |
| **Background jobs** | Postgres jobs table or durable queue | Result table | Volume is modest | Jobs that run twice or exceed their visibility timeout |
| **Distributed scheduler** | Database with indexed `next_run_at` and a unique run ID | Queue for due jobs | **Often**, using `SKIP LOCKED` | Marking a run as published before the queue has it; time-zone and daylight-saving bugs |
| **Web crawler** | URL state in KV/OLTP; pages in object storage | Partitioned queues by host; Bloom filter | Small crawl | Using a Bloom filter as an exact record; ignoring per-host limits |
| **Gaming leaderboard** | Durable score events or best scores | Redis sorted set | Indexed top-N is modest; exact ranks for everyone may not be | Losing scores if Redis fails; unclear tie-breaking |
| **Multiplayer game state** | Memory on the authoritative game server; durable account/results database | Snapshots/log if matches must recover | For accounts and results, usually | Writing every frame to a database |
| **Stock trading / matching** | Replicated, ordered log + snapshots | One in-memory matching engine per instrument; market-data views | Low-volume matching may fit; otherwise use it for accounts/reporting | Splitting one order book across concurrent writers; acknowledging orders before they're durable enough |
| **Ad click billing** | Durable raw clicks + append-only billing records | Stream view; warehouse reconciliation | Click volume is modest | Billing from approximate counters; using dedup windows shorter than valid retries |
| **Ad budget control** | Ledger/transactional allocations | Atomic spend counters; pre-allocated budgets | Updates per campaign are manageable | Approximate counters overspending a **hard** limit |
| **Global user profiles** | Regional database with a home region per user, or global DB/KV with suitable guarantees | Regional caches/replicas, if residency rules allow | Users can be assigned to regional databases | Last-write-wins losing edits; unplanned region moves |
| **Global unique names** | One consistent owner for **each normalised name** | Read cache as a hint only | One primary with a unique constraint meets latency and availability needs | Checking availability, then inserting **without a unique constraint**; inconsistent normalization |

## 9. Worked examples

The numbers are **example assumptions**. Each answer shows why the store fits and what would change it.

### A. URL shortener

**Assume:** 100M new links/month, 100:1 redirects to creations, 500 B per link including overhead, 5 years of data and a 10× peak.

| Calculation | Result |
|---|---|
| Average writes: 100M ÷ 2.6M seconds/month | ~40/s |
| Average redirects: 40 × 100 | ~4K/s |
| Peak redirects: 4K × 10 | ~40K/s |
| Five-year data: 6B links × 500 B | ~3 TB, before replicas |
| Database reads at a 95% cache hit rate | ~2K/s |

- **Choose:** Postgres or DynamoDB, with a CDN/cache. Send click events to a separate stream, but **don't make redirects wait for analytics**. Decide how much click data you can lose: in-memory buffering may lose some.
- **Why Postgres can work:** writes are low and reads use a primary key. **Test the 40K reads/s cold-cache case**, and use replicas, request combining or load shedding if needed. New links may not have reached replicas, so read misses from the primary, but **limit and rate-limit** those fallback reads to handle invalid codes.
- **Why DynamoDB can be better:** access is by key, and it can provide managed scaling and multi-AZ availability. A very popular link still needs caching.
- **IDs:** use random codes with a unique constraint and retry collisions. If you encode sequential IDs, people may be able to guess other links. Random codes **aren't access control**.
- **Redirects:** use temporary or cache-controlled redirects if links can change or you need click counts. Set cache times based on how quickly blocked links must stop working.
- **Change the choice if:** the cold-cache load, multi-region requirements, growth or restore time no longer fits Postgres.

### B. Payments and ledger

**Assume:** 2K payments/s at peak and 4 ledger entries per payment: **8K entry rows/s**, plus payment, idempotency, outbox and index writes. No acknowledged payment may be lost in the planned failures.

- **Choose:** benchmark Postgres with synchronous replication across zones. **Shard by ledger or merchant group if payments stay on one shard.** Consider distributed SQL if they often cross shards or one primary can't handle the load.
- **In one transaction:** save the idempotency record, payment state, balanced ledger entries and outbox event. Ensure **debits equal credits for each currency**. A normal row-level `CHECK` can't check the total across rows, so use a controlled posting function, suitable deferred checks and reconciliation.
- **Money:** use integers in the currency's minor unit or exact decimals, **never floating point**. Not every currency uses two decimal places.
- **Prevent overspending:** lock or conditionally update the authoritative balance row **in the same transaction** as the ledger entries. A busy merchant or fee account can become a hot row, so you may need sub-accounts or delayed net settlement. Only do this where accounting rules and spending checks allow it.
- **External provider:** save the intent first, then call the provider **outside** the database transaction with a stable idempotency key. A timeout means the result is **unknown**, not failed. Check the provider and reconcile before starting a separate charge.
- **Corrections:** add reversing entries instead of editing posted ones.
- **Read copies:** use CDC/outbox to update reports and displays. **Never approve spending from a stale copy.**
- **Why not Cassandra or Redis as the ledger:** the main requirement is a multi-row transaction, and their usual models don't make it simple to enforce. Async Redis failover can also lose acknowledged writes.
- **Change the choice if:** failover RPO, cross-shard transactions, contention or growth requires it.

### C. Flash sale inventory

**Assume:** 10,000 items, 1M buyers and 100K attempts/s on **one item**.

- **What's different:** the total stock is small, but one key receives extreme contention. Normal sharding doesn't split one item.
- **Choose:** use a waiting room and rate limits. **Reserve stock atomically in Postgres**, and only let in as many attempts as it can handle. Sold-out responses can come from a cache.
- **Single-row limit:** if each transaction holds the row for 2 ms, the theoretical limit is **500 reservations/s**. Selling 10,000 items would take **at least 20 seconds**. If that's too slow, split the stock into buckets. This needs a plan for uneven buckets and returned stock.
- **Reservation flow:** create a unique reservation and decrease stock in one transaction, using a nonnegative constraint or conditional update. When a reservation expires, **change its state and return the stock exactly once** in one transaction. Make sure payment confirmation and expiry can't both win.
- **Late payment:** if payment succeeds after the hold expires, either **reacquire stock or refund it**. Define this before launch.
- **If Redis controls entry:** treat its tokens as permission to **try**, not confirmed inventory. Postgres still prevents overselling. Lost or extra Redis tokens can cause rejected buyers or unused capacity, so reconcile them.
- **If Redis is the final inventory store:** you must prove its failover and recovery can't oversell. Asynchronous replication alone isn't enough.
- **Change the choice if:** stock can be safely pre-allocated, or overselling is an accepted business choice.

### D. Chat

**Assume:** 50M daily users, 40 messages sent per user/day, 300 B each, a 5× peak, 3 copies and 1 year of history.

| Calculation | Result |
|---|---|
| Messages per day | 2B |
| Average writes | ~23K/s |
| Peak writes | ~116K/s |
| Raw data per day | ~600 GB |
| One year, 3 copies | **~657 TB**, before overhead and free space |

- **Choose:** Cassandra, ScyllaDB, DynamoDB or Bigtable, after comparing cost and consistency needs.
- **Why not one Postgres primary:** these writes and this data volume are well beyond the initial scale bands. **Sharded Postgres is possible**, but the team must manage many shards, rebalancing and growth. Known conversation/time queries fit partitioned stores well.
- **Key:** use `(conversation_id, time_bucket)`, then a sortable unique message ID. Size buckets for busy conversations, or use adaptive buckets.
- **Ordering:** clocks and time-sortable IDs don't create a strict order across servers. If each conversation needs one, assign sequence numbers through **one active owner with fencing**, or another safe ordering method. A very busy conversation can then become a bottleneck.
- **Retries:** give each message a stable client-generated ID and make it unique within the conversation and sender. The storage key must enforce this. **If retries generate a new message ID or bucket**, use a separate conditional dedup record and a recovery plan if the message write then fails. Keep records for the full retry period.
- **Delivery:** save the message at the required durability level before telling the sender it was accepted. Fan-out must be recoverable from a durable event or the message store. Offline clients catch up from their **last position**.
- **Other stores:** use Redis for temporary connection data, a search index if needed, and object storage for attachments. With end-to-end encryption, a server **normally can't index message text**, so search usually runs on the device.
- **Change the choice if:** traffic is much lower. Postgres is a good start for a small chat product.

### E. Social feed

**Assume:** 100M posts/day, 200 followers on average, some users with 50M followers, and 100K feed reads/s.

- **Writing every post to every feed:** 100M × 200 = **20B feed entries/day**, or about **231K/s on average**. One celebrity post could add **50M writes**.
- **Building every feed on read:** if each read checks 200 accounts, 100K reads/s means about **20M account-timeline lookups/s** before batching or caching.
- **Choose a mix:** add most posts to followers' feeds in advance. Load celebrity posts on read, then merge and rank them. Consider precomputing feeds only for **active followers**.
- **Stores:** keep posts and follows in partitioned OLTP/KV. Keep limited feed lists of **post IDs** in Redis or a disk/flash KV. Cache post content separately, and use a log for fan-out.
- **On every read:** recheck deletion, blocks and privacy using sources that meet the **required revocation time**. Feed entries may be out of date.
- **Rebuilding:** the post and follow stores are authoritative. Rebuild active feeds gradually so recovery traffic doesn't overload them.
- **Why not only Postgres:** it can build feeds on read at a modest scale. Here, the fan-out writes or per-read lookups are much larger than the number of user requests.
- **Change the choice if:** follower counts, active users or ranking needs change.

### F. Real-time fraud detection

**Assume:** 20K payments/s at peak, a 100 ms total decision budget, and **20 ms** for features. Features cover the last 10 minutes and 90 days.

- **Choose:** Kafka → Flink → Redis/Aerospike/DynamoDB for online features, a lakehouse for history, and a durable decision record.
- **Read load:** looking up the card, account, device and merchant takes **80K entity reads/s**. Batch or run them in parallel. Batching reduces round trips, but still reads four records.
- **Request features:** include the current amount, device and location in the request. The stream may not have processed this payment yet. Add it to time-window features **once**, and define whether those features include or exclude it.
- **If the latest attempts must be counted exactly:** an async stream may miss concurrent payments. Use an **atomic limit/reservation in a strongly consistent store** for hard limits, not a possibly stale feature.
- **Late features:** use a safe fallback based on risk: decline, request more verification, send for review or use limited rules. **Don't treat missing as zero.** "No recent failures" and "unknown" mean different things.
- **Training:** save the features, freshness, model and rule versions, score and decision. Fraud labels can arrive weeks later. Use labels only when available, and account for declined payments with **unknown outcomes**.
- **Durability:** store the decision needed for audit **before acting on it**, or use another recovery design that meets the same requirement. Keep long-term analysis asynchronous.
- **Why not query the lakehouse live:** it isn't designed for this feature-read budget.
- **When Postgres is enough:** traffic and window calculations are modest, and indexed state meets p99 without slowing payments.

### G. User-facing analytics

**Assume:** 5B events/day, 200 B per raw event, 100K sellers, 2K dashboard queries/s, p99 under 1 s, and data at most 1 minute old.

| Calculation | Result |
|---|---|
| Average ingest | ~58K events/s |
| Raw data per day | ~1 TB |
| Raw data for 90 days, one copy | **~90 TB before compression** |

- **Choose:** Kafka → ClickHouse, Pinot or Druid, plus raw files in object storage. Benchmark your dashboard queries and likely compression.
- **Likely fit:** Pinot for many predictable queries, ClickHouse for more varied SQL, or Druid for time-based rollups. If the 2K/s counts **page loads**, a page with 10 uncached charts makes 20K database queries/s. Cache, combine and pre-aggregate common queries.
- **Layout:** partition by time, and sort/index by `seller_id`, time and common filters. Plan for very large sellers, and enforce seller access **on the server**.
- **Correctness:** give each event a stable ID. Define how to handle duplicates, late events, refunds and corrections. Reconcile with trusted totals and **show when the data was last updated**.
- **Why not one Postgres:** scans and event volume would compete with OLTP. If queries only need a few precomputed totals, **Postgres or KV rollups** may work even when raw events are in object storage.
- **Why not only a warehouse:** it may work, but test p99, concurrency, freshness and cost. A dedicated serving layer is useful if those targets aren't met.
- **Change the choice if:** users accept slower results, queries become fixed, or fewer people use the dashboard.

### H. Product search and checkout

**Assume:** 500K products, varied attributes, typo-tolerant search with facets, and frequent price and stock updates.

| Need | Store |
|---|---|
| Product details and changes | Postgres + JSONB, or a document database |
| Search, relevance and facets | Elasticsearch/OpenSearch or Vespa, updated through an outbox/CDC |
| Product images | Object storage + CDN |
| Ranking features for products | Memory in each ranking service |
| User features | Redis/KV if traffic requires it |
| **Final price and stock** | **Authoritative pricing and inventory services** at checkout |

- **Why search isn't the source of truth:** it can lag behind, and an indexed price or stock value may be out of date. **Checkout must recheck both**, then reserve stock atomically. Give price quotes an expiry time and a version.
- **Frequent updates:** small changes may still make the search engine **reindex the whole document**. Combine updates, index broad availability instead of exact stock, or load some fields separately. If you filter after retrieving the top K, fetch extra results and accept that **counts and facets may be approximate**.
- **When Postgres is enough:** 500K products isn't many, so data size alone doesn't justify a search engine. Use Postgres if **load, relevance, typo handling and facets** pass testing.
- **Change the choice if:** search quality, query load or independent scaling no longer fits Postgres.

### I. IoT telemetry

**Assume:** 1M devices each send a 100 B reading every 10 seconds. Keep raw data for 30 days and hourly data for 2 years.

| Calculation | Result |
|---|---|
| Average ingest | 100K readings/s |
| Raw data | 10 MB/s, or ~864 GB/day |
| 30 days, one copy | **~26 TB** before protocol, storage and index overhead |
| Hourly rows over 2 years | ~17.5B per metric |

- **Choose:** MQTT/IoT gateway → durable log → time-series/columnar storage. Use KV for the latest state if needed, and object storage if raw history must be rebuilt.
- **Batch readings:** they reduce per-message overhead, but **a lost batch loses more readings**. If loss isn't acceptable, devices need a durable local buffer and should delete data only after a **durable acknowledgement**. Size the buffer for the longest supported outage, and define what happens when it fills.
- **Spread out traffic:** randomise device schedules and reconnects so 1M devices don't connect at once.
- **Keep detail in rollups:** store count, sum, min, max and, for percentiles, a **mergeable histogram or sketch**. Averages alone can't be combined correctly **without their counts**.
- **Ordering:** use a device ID plus a **boot/session ID and sequence number** to detect duplicates and gaps. Sequence numbers can reset after a restart, and device clocks can be wrong. Define how to order sessions, record the server's receive time, and accept updates only when they're newer under that rule.
- **Why not one ordinary Postgres primary:** 100K rows/s, indexes and retention are a poor default fit, even if batching makes ingestion possible. At a much lower rate, partitioned Postgres is a good start.
- **Change the choice if:** devices can send less often or summarise locally. **Sending every minute instead cuts the rate 6×.**

### J. Metadata and large files

**Assume:** users upload files up to 10 GB and need versions, sharing and resumable uploads.

- **Choose:** Postgres for file, version, owner and permission records; object storage for content.
- **Upload flow:** create a `pending` upload → upload parts directly with limited signed URLs → complete and check size, checksum, type and malware → **make that exact, unchanged object version** available in a metadata transaction.
- **Prevent changes after checks:** a valid signed URL may still allow an overwrite. Use a unique, write-once key or pin the **object version**, and don't serve files from the upload area until checks pass.
- **Failures:** object storage and Postgres **don't share a transaction**. Make each step repeatable, regularly compare the two, and delete unused objects only after a safe delay. Recheck references and prevent new ones from being added during deletion.
- **Downloads:** check permission, then issue a short-lived URL. **It may keep working until it expires, even after access is removed.** If access must stop immediately, use a service that checks every request, and account for downloads already in progress.
- **Change the choice if:** metadata outgrows one primary. File size alone **doesn't** require moving metadata out of Postgres.

## 10. Handle a question you haven't seen

1. **Write one sentence for each access pattern:** "Get the latest 50 messages by conversation."
2. **Circle the rules that must never break:** "Don't accept the same payment twice."
3. **Calculate the peak, data size and hottest key.**
4. **Choose one source of truth for each fact**, starting with Postgres for transactional data.
5. **Draw the read path first.** Find the step that misses its p99 or capacity target.
6. **Draw the write path.** Mark the exact point where it's safe to acknowledge the write.
7. **Add one store for each proven gap.** Give its key, sync method, staleness limit and rebuild plan.
8. **Break it:** test a cold cache, hot key, duplicate, late event, failed primary and bad backfill.
9. **Explain what would change your choice**, using numbers.

### Practice format

| Part | Your answer |
|---|---|
| Access pattern and key | |
| Peak reads/s, writes/s and hottest key | |
| p99 and maximum staleness | |
| Data size, hot data and retention | |
| Rules that must never break | |
| RPO, RTO and regions | |
| Source of truth, and why | |
| Why Postgres is or isn't enough | |
| Extra stores, and the gap each fills | |
| Sync method and rebuild plan | |
| Worst failure and fallback | |
| Number that would change the choice | |
