CREATE OR REPLACE PACKAGE pkg_fact_load AS
  -- STG -> facts (dimensions must already be loaded for the batch).
  --   FACT_ORDER  : MERGE by order_id (status/lifecycle dates accumulate)
  --   FACT_SALES  : append-only ledger; SALE rows from new lines, CANCEL/RETURN = negative adjustment rows
  --   FACT_DAILY_SALES_SNAPSHOT : rebuilt for the dates touched by the batch
  -- Surrogate keys are resolved point-in-time (order_ts BETWEEN effective_from AND effective_to).
  PROCEDURE load_all(p_batch_id NUMBER);
END pkg_fact_load;
/
