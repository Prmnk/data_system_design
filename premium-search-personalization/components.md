# Components

Each component: **responsibility**, **tech**, **why**, and **watch-outs**.

---

## Read path

### Search API (orchestrator)
- **Responsibility:** entry point for a search; calls retrieval, ranking and re-ranking in order; applies timeouts and fallbacks.
- **Tech:** stateless service behind a load balancer, autoscaled.
- **Why:** keeps the retrieval engine and the ranker independent and swappable.
- **Watch-outs:** per-step timeouts. If ranking is slow, return retrieval order instead of failing the request.

### Retrieval: Elasticsearch / OpenSearch
- **Responsibility:** match the query (text + vector) and apply hard filters → ~1,000 candidates.
- **Tech:** Elasticsearch/OpenSearch with BM25 + dense vectors; Vespa is an alternative that combines retrieval and ranking.
- **Why:** filters in "filter context" are cached bitsets and not scored, so they're cheap. Facet counts and pagination stay correct.
- **Watch-outs:** with vector search, filtering *after* the nearest-neighbour step can leave too few results. Use pre-filtering or filter-aware indexes.

### Ranking service
- **Responsibility:** score candidates with a learning-to-rank model.
- **Tech:** gradient-boosted trees (LightGBM/XGBoost) or a small neural ranker, served in-process.
- **Key features:** query–product relevance, popularity, **user × category premium affinity × product tier**, price percentile, ratings, delivery time.
- **Why:** this is where personalization belongs. It reorders results without changing what's eligible.
- **Watch-outs:** keep all 500K products' features in memory; batch the feature fetch into one online-store call.

### Re-ranker
- **Responsibility:** business rules on the final top ~50: diversity across price tiers, sponsored slots, de-duplicating near-identical items.
- **Why:** these rules depend on the final list, so they can only run last.
- **Watch-outs:** guarantee value options in the top N for every user.

### Online feature store
- **Responsibility:** serve user × category features in ~5 ms at ~100K reads/s.
- **Tech:** Redis Cluster (data fits in memory, ~20 GB hot) or Aerospike (larger data, heavy writes).
- **Data model:** `key = user_id` → hash `{category: {affinity_long, affinity_session, last_updated}}`; TTL for inactive users.
- **Why:** the access pattern is point lookups by key with eventual consistency. See [ADR-03](decisions.md#adr-03-online-serving-store-kv-not-olap).
- **Watch-outs:** hot keys for very active users; replicate per region.

---

## Write path

### Kafka
- **Responsibility:** durable event log for clicks, impressions, orders/returns and catalog changes.
- **Why:** decouples producers from consumers; lets you replay events to rebuild the online store.
- **Watch-outs:** partition by `user_id` so a user's events stay in order.

### Stream processing: Flink
- **Responsibility:** session features and decayed affinity scores.
- **Pattern:** keyed state per user × category; exponential decay `score = score·e^(−λΔt) + w`; emit a coalesced update every few seconds.
- **Why:** freshness for fast-changing intent; avoids writing to the store on every event.
- **Watch-outs:** late or out-of-order events (watermarks), exactly-once sinks, checkpoints.

### Batch processing: Spark (daily)
- **Responsibility:** long-term affinity (e.g. 90-day purchase price percentile per category), corrected for returns and cancellations.
- **Why:** correct and easy to backfill; handles retractions naturally.
- **Output:** offline lake + daily publish to the online store; also corrects drift in the streaming values.

### Product classification job
- **Responsibility:** premium tier per product per category (price percentile, brand tier, rating quality).
- **Trigger:** daily batch, plus on catalog price changes through Kafka.
- **Output:** a `premium_tier` field in the Elasticsearch index, and in the product features.

### Offline store / lake
- **Tech:** Delta Lake or Iceberg.
- **Responsibility:** historical features + impressions for training, with **point-in-time correct** joins, so training uses only the feature values that existed at the moment of each impression.

### Model training and registry
- **Responsibility:** train the ranker on impressions → clicks/purchases; evaluate offline with NDCG; register versions; roll out through A/B tests.
- **Watch-outs:** position bias (top results get clicks regardless of quality). Use inverse propensity weighting or randomized exploration.

---

## Cross-cutting

| Concern | Approach |
|---|---|
| Regional deployment | Full read + write stack per region; in-region data; replicate catalog and model |
| Observability | p99 latency per step, feature freshness, null-feature rate, model score drift |
| Fallbacks | Feature store down → population priors; ranker down → retrieval order |
| Privacy | Consent-based signals; no sensitive inferences; TTL on behavioural data |
