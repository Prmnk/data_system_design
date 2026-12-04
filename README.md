# Data System Design

Worked system design problems with a data-engineering lens: requirements, sizing, diagrams, component notes and the decisions behind them.

| # | Problem | Focus areas |
|---|---------|-------------|
| 1 | [Premium-aware search personalization](premium-search-personalization/README.md) | Search ranking, feature store, streaming vs batch features, serving-store choice |
| 2 | [Real-time geo supply & demand (Apache Flink)](realtime-geo-supply-demand/README.md) | Stream processing (dedupe, event time, late data), Flink state and fault tolerance, hot keys, high-QPS serving, multi-zone / multi-region |

## Guides

| Guide | What it covers |
|-------|----------------|
| [Choosing a data store](data-store-selection/README.md) | Decision method, when Postgres is enough, access patterns, store comparisons and worked scenarios |

## Structure of each problem

```
<problem>/
├── README.md        # prompt, requirements, sizing, HLD, request + write paths
├── components.md    # each component: responsibility, tech, why, watch-outs
├── decisions.md     # ADR-style records of the key design decisions
└── diagrams/        # .excalidraw sources (editable) + PNG exports
```

Larger case studies break the write-up into numbered chapters and add runnable artifacts, e.g. [realtime-geo-supply-demand](realtime-geo-supply-demand/README.md):

```
<problem>/
├── README.md        # problem, design at a glance, links to chapters
├── docs/            # numbered chapters: requirements → estimation → HLD → ... → trade-offs
├── schemas/         # Avro schemas for the input and output topics
└── sql/             # Flink SQL jobs (sources, sinks, UDFs, per-signal jobs)
```

## How to approach a design round

1. Clarify scope and success metrics.
2. Write functional requirements and NFRs, then size the system (back-of-envelope).
3. Draw the **read (request) path first**, then the write (data) path.
4. Use the NFRs to justify every storage and compute choice.
5. Cover failure modes, guardrails, evaluation and rollout.
