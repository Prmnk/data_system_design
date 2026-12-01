# Premium-aware search personalization

> **Prompt:** For an app like Amazon, how would you improve search results based on the premium class of products a user prefers?

![Architecture](diagrams/premium_search_design.png)

Editable source: [`diagrams/premium_search_design.excalidraw`](diagrams/premium_search_design.excalidraw) (open at excalidraw.com).

Related notes: [components.md](components.md) · [decisions.md](decisions.md)

---

## 1. Clarify scope

| Question | Assumption used here |
|---|---|
| What is "premium"? | A product's price percentile **within its category**, plus brand tier and ratings |
| Goal? | Higher CTR, add-to-cart and orders, without increasing return rate |
| Personalize per user or per user × category? | **User × category**: someone can buy premium headphones and budget detergent |
| Logged-in users only? | No. Handle cold start for new users and new products |

## 2. Requirements

**Functional**
- Classify each product's premium tier per category.
- Classify each user's premium affinity per category.
- Re-order search results using that affinity, without hiding relevant items.

**Non-functional**

| NFR | Target |
|---|---|
| Latency | p99 < 60 ms per search |
| Throughput | 100K searches / sec |
| Catalog | 500K products |
| Users | 10M DAU, 100M total |
| Deployment | Regional, data stays in-region |
| Feature freshness | Session signals within seconds; long-term affinity daily |

## 3. Back-of-envelope sizing

| Item | Estimate | Consequence |
|---|---|---|
| Feature reads | 100K searches/s → ~100K key lookups/s | Needs a KV store, not an OLAP/relational DB |
| Hot feature data | 10M DAU × ~20 active categories × ~100 B ≈ **20 GB** | Fits in a Redis cluster |
| Product features | 500K × ~1 KB ≈ 500 MB | Keep in ranking-service memory; no DB call per request |
| Latency budget | Retrieval 20 ms · feature fetch 5 ms · ranking 20 ms · other 10 ms | Retrieval candidate count capped at ~1,000 |

## 4. Request (read) path

| Step | Component | What happens | Budget |
|---|---|---|---|
| 0 | Search API | Receives query + user context, orchestrates the steps | — |
| 1 | Elasticsearch | Text + vector retrieval. **Hard filters** (in stock, ships to region, user facets) applied inside the index → ~1,000 candidates | ~20 ms |
| 2 | Ranking service | Fetches user × category features from the online store; product features from memory; LTR model scores candidates | ~25 ms |
| 3 | Re-ranker | Business rules: diversity, keep value options visible, sponsored slots, de-duplication | ~5 ms |
| 4 | Response | Returns top N; **logs impressions** (what was shown, in what position) to Kafka | async |

**Where filtering happens:** hard constraints in step 1, inside the index. Premium affinity is a **ranking feature** in step 2, never a filter. See [ADR-01](decisions.md#adr-01-where-filtering-happens) and [ADR-02](decisions.md#adr-02-premium-affinity-is-a-ranking-feature-not-a-filter).

## 5. Write (data) path

1. **Events → Kafka:** clicks, search impressions, orders/returns, catalog changes.
2. **Flink (streaming):** session features and decayed affinity scores; writes coalesced updates to the online store.
3. **Spark (daily batch):** long-term affinity, price percentiles, return-corrected values; writes to the offline lake and publishes to the online store.
4. **Product classification job:** computes premium tier per category; writes it as a field in the Elasticsearch index and into product features.
5. **Offline lake (Delta/Iceberg):** features + impressions with point-in-time correctness → model training → model registry → ranking service.

## 6. Key decisions (summary)

| # | Decision | Choice |
|---|---|---|
| 01 | Where filtering happens | Hard filters at retrieval, inside the index |
| 02 | How premium is used | Ranking feature, not a filter |
| 03 | Online serving store | KV store (Redis / Aerospike), not Pinot |
| 04 | How features are computed | Hybrid: request-time + streaming + batch, chosen per feature |
| 05 | Write pattern | Flink owns state; coalesced, idempotent overwrites |
| 06 | Product tier | Batch-computed, stored as an index field |
| 07 | Training data | Log impressions; point-in-time feature joins |
| 08 | Deployment | Full stack per region |
| 09 | Role of Pinot | Real-time aggregates and dashboards, not request serving |

Details in [decisions.md](decisions.md).

## 7. Cold start

- **New user:** use the query itself ("luxury watch"), device, region and entry point; fall back to population priors; update the session affinity after a few clicks.
- **New product:** infer the tier from category price percentile and brand until behaviour data accumulates.

## 8. Guardrails

- Always keep some value options in the top results, and explore occasionally so the system notices when preferences change.
- Personalize **ordering**, never **price** for the same item.
- Relevance first: an irrelevant premium item must never outrank a relevant one.
- Avoid sensitive inferences, such as income proxies, and respect consent.

## 9. Evaluation and rollout

- **Offline:** NDCG / MRR on held-out sessions, corrected for position bias.
- **Online A/B:** CTR, add-to-cart, revenue per search.
- **Guardrail metrics:** return rate, zero-click searches, satisfaction of budget-focused users.
- Roll out by category and region; keep a kill switch to fall back to non-personalized ranking.
