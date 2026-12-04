-- =====================================================================
-- 01: Input tables (regional Kafka)
-- Event time = time on the device, guarded against bad clocks by clamping
-- to the Kafka record timestamp (gateway receive time) + 5 s.
-- (Shown for driver_pings; apply the same pattern to the demand sources.)
-- Watermark = max event time seen - 10 s (bounded out-of-orderness).
-- =====================================================================

-- Driver pings and status changes share one schema; union them for supply.
CREATE TABLE driver_pings (
  driver_id    STRING,
  lat          DOUBLE,
  lng          DOUBLE,
  status       STRING,                 -- AVAILABLE | ON_TRIP | OFFLINE
  device_time  TIMESTAMP(3),
  receive_time TIMESTAMP_LTZ(3) METADATA FROM 'timestamp' VIRTUAL,
  event_time AS CASE
    WHEN device_time > CAST(receive_time AS TIMESTAMP(3)) + INTERVAL '5' SECOND
      THEN CAST(receive_time AS TIMESTAMP(3))
    ELSE device_time
  END,
  WATERMARK FOR event_time AS event_time - INTERVAL '10' SECOND
) WITH (
  'connector'                    = 'kafka',
  'topic'                        = 'driver-pings;driver-status',  -- both topics, same schema
  'properties.bootstrap.servers' = '<brokers>',
  'properties.group.id'          = 'geo-signals-supply-<zone>',   -- one group per hot-standby copy
  'scan.startup.mode'            = 'group-offsets',
  'properties.auto.offset.reset' = 'latest',
  'format'                       = 'avro-confluent',
  'avro-confluent.url'           = '<schema-registry>'
);

-- Fare quotes and ride requests; the demand job unions them with a kind column.
CREATE TABLE fare_quotes (
  quote_id     STRING,
  rider_id     STRING,
  pickup_lat   DOUBLE,
  pickup_lng   DOUBLE,
  event_time   TIMESTAMP(3),
  WATERMARK FOR event_time AS event_time - INTERVAL '10' SECOND
) WITH (
  'connector'                    = 'kafka',
  'topic'                        = 'fare-quotes',
  'properties.bootstrap.servers' = '<brokers>',
  'properties.group.id'          = 'geo-signals-demand-<zone>',
  'scan.startup.mode'            = 'group-offsets',
  'properties.auto.offset.reset' = 'latest',
  'format'                       = 'avro-confluent',
  'avro-confluent.url'           = '<schema-registry>'
);

CREATE TABLE ride_requests (
  request_id   STRING,
  rider_id     STRING,
  pickup_lat   DOUBLE,
  pickup_lng   DOUBLE,
  event_time   TIMESTAMP(3),
  WATERMARK FOR event_time AS event_time - INTERVAL '10' SECOND
) WITH (
  'connector'                    = 'kafka',
  'topic'                        = 'ride-requests',
  'properties.bootstrap.servers' = '<brokers>',
  'properties.group.id'          = 'geo-signals-demand-<zone>',
  'scan.startup.mode'            = 'group-offsets',
  'properties.auto.offset.reset' = 'latest',
  'format'                       = 'avro-confluent',
  'avro-confluent.url'           = '<schema-registry>'
);
