-- =====================================================================
-- 00: Job configuration and user-defined functions
-- =====================================================================

-- Fault tolerance -------------------------------------------------------
SET 'execution.checkpointing.interval'            = '15 s';
SET 'execution.checkpointing.mode'                = 'EXACTLY_ONCE';
SET 'execution.checkpointing.unaligned.enabled'   = 'true';   -- checkpoints complete even under backpressure
SET 'execution.checkpointing.tolerable-failed-checkpoints' = '3';
SET 'state.backend.type'                          = 'hashmap'; -- heap: small, short-lived state (see docs/08)
SET 'state.checkpoints.dir'                       = 's3://<bucket>/checkpoints/geo-signals';

-- Watermarks: don't let idle partitions (quiet cities) stall every window
SET 'table.exec.source.idle-timeout'              = '30 s';

-- Skew handling for COUNT DISTINCT on hot cells (salting by hash of the distinct key)
SET 'table.optimizer.distinct-agg.split.enabled'    = 'true';
SET 'table.optimizer.distinct-agg.split.bucket-num' = '1024';

-- Local pre-aggregation before the shuffle
SET 'table.exec.mini-batch.enabled'       = 'true';
SET 'table.exec.mini-batch.allow-latency' = '2 s';
SET 'table.exec.mini-batch.size'          = '5000';
SET 'table.optimizer.agg-phase-strategy'  = 'TWO_PHASE';

-- Parallelism: key groups cap how far the job can scale; set generously at creation
SET 'pipeline.max-parallelism' = '4096';
SET 'parallelism.default'      = '64';

-- H3 cell function ------------------------------------------------------
-- A scalar UDF wrapping the open-source H3 Java library:
--   public class H3Cell extends ScalarFunction {
--     private transient H3Core h3;
--     public String eval(Double lat, Double lng, Integer res) {
--       if (lat == null || lng == null) return null;
--       return h3.latLngToCellAddress(lat, lng, res);
--     }
--   }
CREATE TEMPORARY SYSTEM FUNCTION h3_cell AS 'com.example.geo.H3Cell' LANGUAGE JAVA;
