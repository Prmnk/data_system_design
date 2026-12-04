# Flink SQL

Run in order. Written for Flink 1.17+ SQL with the Kafka and upsert-kafka connectors.

| File | What it does |
| --- | --- |
| [`00_config_and_udfs.sql`](00_config_and_udfs.sql) | Job settings (checkpoints, idle timeout, skew handling) and the H3 UDF |
| [`01_sources.sql`](01_sources.sql) | Input tables over Kafka with event time and watermarks |
| [`02_sinks.sql`](02_sinks.sql) | Compacted output topics (upsert-kafka) and the history topic |
| [`03_supply_job.sql`](03_supply_job.sql) | Available drivers per cell: window dedupe per driver, then count per cell |
| [`04_demand_job.sql`](04_demand_job.sql) | Quoting riders and ride requests per cell: single-stage distinct counts |

Supply and demand run as **separate jobs** (separate scaling, deploys and failure domains).

**Before production:** run `EXPLAIN` on each `INSERT` to confirm the plan. Window-operator support (for example, window deduplication followed by a window aggregation) has evolved across Flink versions; if the planner turns a step into a regular updating aggregate, rework it as shown in the comments or implement that step with the DataStream API.

Connection properties (bootstrap servers, security, schema registry) are left as placeholders.
