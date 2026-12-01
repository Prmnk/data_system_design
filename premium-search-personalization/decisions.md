# Design decisions (ADR style)

Each record: **context → decision → alternatives → consequences**.

---

## ADR-01: Where filtering happens

- **Context:** results must respect stock, shipping region, compliance rules and user-selected facets.
- **Decision:** apply hard filters **at retrieval, inside the search index**.
- **Alternatives:**
  - Filter after ranking: wastes ranking compute, leaves pages short, breaks result counts and pagination.
  - Post-filter vector search results: can return far too few results.
- **Consequences:** cheap (cached filter bitsets), correct facet counts. Index fields must be kept fresh for fast-changing attributes like stock.

| Filter type | Stage |
|---|---|
| Eligibility (stock, region, restricted) | Retrieval |
| User facets (brand, price, rating) | Retrieval |
| Premium preference | Ranking (feature) |
| Diversity, sponsored, de-dup | Re-rank |

## ADR-02: Premium affinity is a ranking feature, not a filter

- **Context:** the goal is to surface the right tier for each user without hiding options.
- **Decision:** use `affinity(user, category) × tier(product)` as a ranking feature; the model learns how much it matters.
- **Alternatives:** filter to the user's tier. This hurts recall, creates a filter bubble, and carries fairness risk.
- **Consequences:** results are reordered, not hidden. Value options stay reachable.

## ADR-03: Online serving store: KV, not OLAP

- **Context:** ~100K point lookups/s, ~5 ms budget, frequent per-key updates, eventual consistency is acceptable, ~20 GB hot data.
- **Decision:** a KV store. **Redis Cluster** while data fits in memory; **Aerospike / ScyllaDB / DynamoDB** if it grows or becomes write-heavy.
- **Alternatives:**
  - Pinot/Druid: optimized for aggregations, not high-volume key lookups.
  - Relational DB: scaling writes on a single primary is hard.
- **Consequences:** fast, simple reads; computation lives upstream in Flink and Spark.

## ADR-04: How features are computed: hybrid, per feature

- **Context:** some signals change in seconds (session intent); others are stable (long-term affinity) and need corrections (returns).
- **Decision:**

| Feature type | Computed | Example |
|---|---|---|
| Request-time | Inline in the ranking service | query text, device, time of day |
| Streaming | Flink, on events | premium clicks in the last 30 min, decayed score |
| Batch | Spark, daily | 90-day price percentile per category, return-adjusted |

- **Decision criteria:** (1) does freshness change the ranking? (2) can it be computed incrementally? Counts, sums and decayed scores can; percentiles and distinct counts need batch or sketches (t-digest, HyperLogLog). (3) does it need corrections such as returns?
- **Consequences:** `affinity_long` and `affinity_session` go to the model as separate features. Batch periodically corrects streaming drift.

## ADR-05: Write pattern: Flink owns state, the store only serves

- **Context:** frequent events could overload the store with read-modify-write updates.
- **Decision:** Flink keeps keyed state and emits **coalesced, idempotent overwrites** every few seconds per key (the CQRS pattern).
- **Alternatives:** write to the store per event with atomic increments. Higher write load, race conditions, hard to rebuild.
- **Consequences:** the store can be rebuilt from Kafka plus batch outputs; write volume drops sharply.

## ADR-06: Product tier as an index field

- **Context:** the ranker needs each product's tier; there are only 500K products, and tiers change slowly.
- **Decision:** a batch classification job, refreshed on price changes; stored in the Elasticsearch index and the in-memory product features.
- **Consequences:** no per-request lookup for product data; the tier can also drive optional "premium" facets in the UI.

## ADR-07: Log impressions; point-in-time training data

- **Context:** clicks alone don't say what the user *didn't* click; top positions get clicked more regardless of quality.
- **Decision:** log every impression (query, items, positions, feature values at serving time); join features point-in-time for training.
- **Consequences:** unbiased training data is possible (propensity weighting); features match between training and serving.

## ADR-08: Regional deployment

- **Context:** latency targets and data residency requirements.
- **Decision:** full read + write stack per region; user features stay in-region; catalog and models replicated.
- **Consequences:** higher infrastructure cost; needs per-region monitoring and rollout.

## ADR-09: Role of Pinot

- **Context:** real-time OLAP stores like Pinot are tempting as a serving layer because they ingest streams and answer queries fast.
- **Decision:** use Pinot for **real-time aggregates** (e.g. category-level trends, A/B dashboards) and optionally to compute aggregate features that are then pushed to the KV store, **not** for per-request feature serving.
- **Consequences:** each store is used for its strength: search engine for retrieval, KV for features, OLAP for analytics.
