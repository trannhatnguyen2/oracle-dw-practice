CREATE OR REPLACE PACKAGE pkg_etl_log AS
  -- Autonomous-transaction logging: log rows survive a rollback of the caller.
  gc_status_running CONSTANT VARCHAR2(10) := 'RUNNING';
  gc_status_success CONSTANT VARCHAR2(10) := 'SUCCESS';
  gc_status_failed  CONSTANT VARCHAR2(10) := 'FAILED';
  gc_status_skipped CONSTANT VARCHAR2(10) := 'SKIPPED';

  PROCEDURE log_msg(p_batch_id NUMBER, p_level VARCHAR2, p_source VARCHAR2, p_message VARCHAR2,
                    p_error_stack VARCHAR2 DEFAULT NULL);
  PROCEDURE info(p_batch_id NUMBER, p_source VARCHAR2, p_message VARCHAR2);
  PROCEDURE warn(p_batch_id NUMBER, p_source VARCHAR2, p_message VARCHAR2);
  PROCEDURE error(p_batch_id NUMBER, p_source VARCHAR2, p_message VARCHAR2);  -- adds error backtrace

  FUNCTION start_step(p_batch_id NUMBER, p_step_name VARCHAR2) RETURN NUMBER;
  PROCEDURE end_step(p_step_id NUMBER, p_status VARCHAR2 DEFAULT 'SUCCESS',
                     p_rows_in NUMBER DEFAULT NULL, p_rows_out NUMBER DEFAULT NULL,
                     p_rows_rejected NUMBER DEFAULT NULL, p_message VARCHAR2 DEFAULT NULL);
END pkg_etl_log;
/
