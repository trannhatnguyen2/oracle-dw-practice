CREATE OR REPLACE PACKAGE pkg_etl_ctl AS
  -- Batch lifecycle, watermarks, step bookkeeping and the single-run lock.
  FUNCTION  start_batch(p_as_of DATE, p_mode VARCHAR2) RETURN NUMBER;
  PROCEDURE end_batch(p_batch_id NUMBER, p_status VARCHAR2, p_message VARCHAR2 DEFAULT NULL);
  PROCEDURE reopen_batch(p_batch_id NUMBER);
  FUNCTION  get_batch(p_batch_id NUMBER) RETURN batch_run%ROWTYPE;

  FUNCTION  get_watermark(p_table VARCHAR2) RETURN DATE;
  PROCEDURE set_watermark(p_table VARCHAR2, p_value DATE, p_batch_id NUMBER);

  FUNCTION  step_succeeded(p_batch_id NUMBER, p_step_name VARCHAR2) RETURN BOOLEAN;

  PROCEDURE acquire_lock;
  PROCEDURE release_lock;
END pkg_etl_ctl;
/
