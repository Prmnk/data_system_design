-- =====================================================================
-- 03: Supply job — available drivers per H3 cell
--
-- Stage 1 (keyed by driver): each driver's LATEST state per sliding window.
--   A driver who crossed a cell boundary is counted only in the last cell.
--   A driver who went ON_TRIP during the window drops out.
--   A driver who stopped pinging has no row in later windows.
-- Stage 2 (keyed by cell): count drivers whose latest status is AVAILABLE.
--
-- Physical plan: two shuffles (by driver_id, then by cell).
-- =====================================================================

CREATE TEMPORARY VIEW driver_latest_per_window AS
SELECT window_start, window_end, window_time, driver_id, status,
       h3_cell(lat, lng, 8) AS cell
FROM (
  SELECT *,
         ROW_NUMBER() OVER (
           PARTITION BY window_start, window_end, driver_id
           ORDER BY event_time DESC            -- keep the latest event
         ) AS rn
  FROM TABLE(
    HOP(TABLE driver_pings, DESCRIPTOR(event_time),
        INTERVAL '15' SECOND,                  -- slide: emit every 15 s
        INTERVAL '60' SECOND))                 -- size: the last minute
)
WHERE rn = 1;

CREATE TEMPORARY VIEW supply_per_cell AS
SELECT window_start, window_end, cell,
       COUNT(*) AS available_drivers           -- one row per driver after dedupe
FROM driver_latest_per_window
WHERE status = 'AVAILABLE' AND cell IS NOT NULL
GROUP BY window_start, window_end, cell;

-- Publish latest value per cell, and append to history.
EXECUTE STATEMENT SET
BEGIN
  INSERT INTO cell_supply
  SELECT cell, window_end, available_drivers FROM supply_per_cell;

  INSERT INTO cell_signals_history
  SELECT cell, window_end, 'supply', available_drivers,
         CAST(NULL AS BIGINT), CAST(NULL AS BIGINT)
  FROM supply_per_cell;
END;

-- ---------------------------------------------------------------------
-- Note: confirm with EXPLAIN that stage 2 is planned as a WINDOW
-- aggregate (append-only output). If your Flink version plans it as a
-- regular aggregate instead, implement stage 2 in the DataStream API
-- (keyBy(cell) with the same HOP window), or regroup with a second
-- windowing TVF over window_time.
--
-- Alternative (not used): non-windowed dedupe + GROUP BY cell produces an
-- updating stream with retractions; silent drivers never leave because
-- state TTL does not emit retractions. See docs/05 and docs/11.
-- ---------------------------------------------------------------------
