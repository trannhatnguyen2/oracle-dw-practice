CREATE OR REPLACE PACKAGE pkg_etl_jobs AS
  -- DBMS_SCHEDULER wiring: JOB_ETL_DAILY runs chain CHN_ETL_DAILY whose steps call the procedures below.
  PROCEDURE create_jobs;     -- (re)creates programs, chain and job (job stays disabled)
  PROCEDURE enable_jobs;
  PROCEDURE disable_jobs;
  PROCEDURE run_now;         -- start the daily job immediately, asynchronously

  -- chain steps (no parameters: the batch id is carried in ETL.CONFIG key CHAIN_BATCH_ID)
  PROCEDURE step_start;
  PROCEDURE step_extract;
  PROCEDURE step_dq_pre;
  PROCEDURE step_dims;
  PROCEDURE step_facts;
  PROCEDURE step_dq_post;
  PROCEDURE step_mart;
  PROCEDURE step_dq_mart;
  PROCEDURE step_finalize;
  PROCEDURE step_fail;
END pkg_etl_jobs;
/
