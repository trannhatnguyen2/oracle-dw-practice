CREATE OR REPLACE PACKAGE pkg_dq AS
  -- Table-driven data quality engine. Rules live in DQ.RULE:
  --   PREDICATE rules: predicate is TRUE for BAD rows of target_table (alias t); counted, sampled into
  --                    REJECT_ROW and (action = FLAG) quarantined by setting dq_status = 'REJECTED'.
  --   METRIC rules   : metric_sql returns one row (rows_checked, rows_failed).
  -- Tokens usable in SQL: {BATCH_ID}, {AS_OF} (date literal) and {MODE} (INCREMENTAL|FULL).
  -- Gate: any FATAL rule with status FAIL/ERROR closes the gate (p_gate_ok = FALSE).
  PROCEDURE run_phase(p_batch_id NUMBER, p_phase VARCHAR2, p_as_of DATE, p_mode VARCHAR2,
                      p_gate_ok OUT BOOLEAN, p_only_layer VARCHAR2 DEFAULT NULL, p_skip_layer VARCHAR2 DEFAULT NULL);
END pkg_dq;
/
