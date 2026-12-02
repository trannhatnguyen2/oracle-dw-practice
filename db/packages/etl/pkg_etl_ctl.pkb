CREATE OR REPLACE PACKAGE BODY pkg_etl_ctl AS

  gc_lock_name CONSTANT VARCHAR2(30) := 'ETL_PIPELINE_RUN';
  g_lock_handle VARCHAR2(128);
  g_locked      BOOLEAN := FALSE;

  PROCEDURE acquire_lock IS
    l_rc PLS_INTEGER;
  BEGIN
    IF g_locked THEN RETURN; END IF;
    SYS.DBMS_LOCK.ALLOCATE_UNIQUE(gc_lock_name, g_lock_handle);
    l_rc := SYS.DBMS_LOCK.REQUEST(g_lock_handle, SYS.DBMS_LOCK.X_MODE, 0, FALSE);  -- no wait, survive commit
    IF l_rc IN (0, 4) THEN
      g_locked := TRUE;
    ELSE
      RAISE_APPLICATION_ERROR(pkg_etl_exceptions.gc_lock_busy_code,
        'Another ETL run is in progress (lock ' || gc_lock_name || ', rc=' || l_rc || ')');
    END IF;
  END acquire_lock;

  PROCEDURE release_lock IS
    l_rc PLS_INTEGER;
  BEGIN
    IF g_locked THEN
      l_rc := SYS.DBMS_LOCK.RELEASE(g_lock_handle);
      g_locked := FALSE;
    END IF;
  END release_lock;

  FUNCTION start_batch(p_as_of DATE, p_mode VARCHAR2) RETURN NUMBER IS
    PRAGMA AUTONOMOUS_TRANSACTION;
    l_id NUMBER;
  BEGIN
    IF p_mode NOT IN ('INCREMENTAL','FULL') THEN
      RAISE_APPLICATION_ERROR(pkg_etl_exceptions.gc_bad_param_code, 'Invalid mode: ' || p_mode);
    END IF;
    l_id := seq_batch_id.NEXTVAL;
    INSERT INTO batch_run (batch_id, business_date, as_of_ts, run_mode, status)
    VALUES (l_id, TRUNC(p_as_of), p_as_of, p_mode, 'RUNNING');
    COMMIT;
    RETURN l_id;
  END start_batch;

  PROCEDURE end_batch(p_batch_id NUMBER, p_status VARCHAR2, p_message VARCHAR2 DEFAULT NULL) IS
    PRAGMA AUTONOMOUS_TRANSACTION;
  BEGIN
    UPDATE batch_run
       SET status = p_status, end_ts = SYSTIMESTAMP, error_message = SUBSTR(p_message, 1, 4000)
     WHERE batch_id = p_batch_id;
    COMMIT;
  END end_batch;

  PROCEDURE reopen_batch(p_batch_id NUMBER) IS
    PRAGMA AUTONOMOUS_TRANSACTION;
  BEGIN
    UPDATE batch_run SET status = 'RUNNING', end_ts = NULL, error_message = NULL WHERE batch_id = p_batch_id;
    COMMIT;
  END reopen_batch;

  FUNCTION get_batch(p_batch_id NUMBER) RETURN batch_run%ROWTYPE IS
    l_row batch_run%ROWTYPE;
  BEGIN
    SELECT * INTO l_row FROM batch_run WHERE batch_id = p_batch_id;
    RETURN l_row;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN
      RAISE_APPLICATION_ERROR(pkg_etl_exceptions.gc_bad_param_code, 'Unknown batch_id ' || p_batch_id);
  END get_batch;

  FUNCTION get_watermark(p_table VARCHAR2) RETURN DATE IS
    l_val DATE;
  BEGIN
    SELECT last_value INTO l_val FROM watermark WHERE table_name = UPPER(p_table);
    RETURN l_val;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN RETURN NULL;
  END get_watermark;

  PROCEDURE set_watermark(p_table VARCHAR2, p_value DATE, p_batch_id NUMBER) IS
  BEGIN
    MERGE INTO watermark w
    USING (SELECT UPPER(p_table) AS table_name FROM dual) s ON (w.table_name = s.table_name)
    WHEN MATCHED THEN UPDATE SET last_value = p_value, last_batch_id = p_batch_id, updated_at = SYSDATE
    WHEN NOT MATCHED THEN INSERT (table_name, last_value, last_batch_id) VALUES (s.table_name, p_value, p_batch_id);
  END set_watermark;

  FUNCTION step_succeeded(p_batch_id NUMBER, p_step_name VARCHAR2) RETURN BOOLEAN IS
    l_cnt NUMBER;
  BEGIN
    SELECT COUNT(*) INTO l_cnt FROM step_log
     WHERE batch_id = p_batch_id AND step_name = p_step_name AND status = 'SUCCESS';
    RETURN l_cnt > 0;
  END step_succeeded;

END pkg_etl_ctl;
/
