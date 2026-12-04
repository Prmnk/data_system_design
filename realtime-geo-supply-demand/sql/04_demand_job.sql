-- =====================================================================
-- 04: Demand job — quoting riders and ride requests per H3 cell
--
-- Single stage: retries of one request share a pickup location, and one
-- rider's repeated quotes share a cell, so dedupe and count collapse into
-- COUNT(DISTINCT ...) per cell. One shuffle (by cell).
--
-- Hot cells: split distinct aggregation (00_config) buckets by
-- hash(distinct key) mod N, so partial counts are disjoint and summed.
-- =====================================================================

CREATE TEMPORARY VIEW demand_events AS
SELECT 'QUOTE'   AS kind, rider_id, CAST(NULL AS STRING) AS request_id,
       h3_cell(pickup_lat, pickup_lng, 8) AS cell, event_time
FROM fare_quotes
UNION ALL
SELECT 'REQUEST' AS kind, rider_id, request_id,
       h3_cell(pickup_lat, pickup_lng, 8) AS cell, event_time
FROM ride_requests;

CREATE TEMPORARY VIEW demand_per_cell AS
SELECT window_start, window_end, cell,
       COUNT(DISTINCT rider_id)   FILTER (WHERE kind = 'QUOTE')   AS quoting_riders,
       COUNT(DISTINCT request_id) FILTER (WHERE kind = 'REQUEST') AS ride_requests
FROM TABLE(
  HOP(TABLE demand_events, DESCRIPTOR(event_time),
      INTERVAL '15' SECOND, INTERVAL '60' SECOND))
WHERE cell IS NOT NULL
GROUP BY window_start, window_end, cell;

EXECUTE STATEMENT SET
BEGIN
  INSERT INTO cell_demand
  SELECT cell, window_end, quoting_riders, ride_requests FROM demand_per_cell;

  INSERT INTO cell_signals_history
  SELECT cell, window_end, 'demand', CAST(NULL AS BIGINT),
         quoting_riders, ride_requests
  FROM demand_per_cell;
END;

-- ---------------------------------------------------------------------
-- Product decision: a rider who quotes from two cells in one minute counts
-- in both (intent in both areas). If pricing needs one cell per rider,
-- use the supply-style two-stage dedupe on rider_id.
--
-- If UNION ALL of the two sources doesn't preserve the event-time
-- attribute in your Flink version, run quotes and requests as two
-- separate queries writing to two topics (cell-quotes, cell-requests).
-- Don't upsert both into one topic: each would overwrite the other's fields.
-- ---------------------------------------------------------------------
