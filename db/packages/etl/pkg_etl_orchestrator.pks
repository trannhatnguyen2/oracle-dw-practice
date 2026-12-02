CREATE OR REPLACE PACKAGE pkg_etl_orchestrator AS
  -- End-to-end pipeline:
  --   EXTRACT -> DQ_PRE -> DIMS -> FACTS -> DQ_POST -> MART -> DQ_MART -> FINALIZE (watermarks)
  -- Each phase is one transaction and one STEP_LOG row ('PHASE.<name>'). Resuming a failed batch skips
  -- phases that already succeeded. Watermarks only advance in FINALIZE, so a failed batch is simply re-read.
  PROCEDURE run(p_as_of DATE DEFAULT SYSDATE, p_mode VARCHAR2 DEFAULT 'INCREMENTAL',
                p_refresh_mart BOOLEAN DEFAULT TRUE, p_resume_batch_id NUMBER DEFAULT NULL);

  -- single phase (used by the DBMS_SCHEDULER chain)
  PROCEDURE run_phase(p_batch_id NUMBER, p_phase VARCHAR2);
END pkg_etl_orchestrator;
/
