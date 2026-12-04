-- =====================================================================
-- 02: Output tables
-- Compacted topics keyed by cell: "latest value per cell".
-- Upserts are idempotent: a replayed or duplicate window rewrites the same value.
-- Create the Kafka topics with cleanup.policy=compact.
-- =====================================================================

CREATE TABLE cell_supply (
  cell              STRING,
  window_end        TIMESTAMP(3),
  available_drivers BIGINT,
  PRIMARY KEY (cell) NOT ENFORCED
) WITH (
  'connector'                    = 'upsert-kafka',
  'topic'                        = 'cell-supply',
  'properties.bootstrap.servers' = '<brokers>',
  'key.format'                   = 'raw',
  'value.format'                 = 'avro-confluent',
  'value.avro-confluent.url'     = '<schema-registry>'
);

CREATE TABLE cell_demand (
  cell            STRING,
  window_end      TIMESTAMP(3),
  quoting_riders  BIGINT,
  ride_requests   BIGINT,
  PRIMARY KEY (cell) NOT ENFORCED
) WITH (
  'connector'                    = 'upsert-kafka',
  'topic'                        = 'cell-demand',
  'properties.bootstrap.servers' = '<brokers>',
  'key.format'                   = 'raw',
  'value.format'                 = 'avro-confluent',
  'value.avro-confluent.url'     = '<schema-registry>'
);

-- History for audit: every published window is appended (not upserted).
-- The lake writer dedupes on (cell, window_end, metric) because two
-- hot-standby copies publish the same windows.
CREATE TABLE cell_signals_history (
  cell        STRING,
  window_end  TIMESTAMP(3),
  metric      STRING,     -- 'supply' | 'demand'
  available_drivers BIGINT,
  quoting_riders    BIGINT,
  ride_requests     BIGINT
) WITH (
  'connector'                    = 'kafka',
  'topic'                        = 'cell-signals-history',
  'properties.bootstrap.servers' = '<brokers>',
  'format'                       = 'avro-confluent',
  'avro-confluent.url'           = '<schema-registry>'
);
