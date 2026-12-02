CREATE OR REPLACE PACKAGE BODY pkg_etl_log AS

  PROCEDURE log_msg(p_batch_id NUMBER, p_level VARCHAR2, p_source VARCHAR2, p_message VARCHAR2,
                    p_error_stack VARCHAR2 DEFAULT NULL) IS
    PRAGMA AUTONOMOUS_TRANSACTION;
  BEGIN
    INSERT INTO event_log (batch_id, log_level, source, message, error_stack)
    VALUES (p_batch_id, p_level, SUBSTR(p_source, 1, 100), SUBSTR(p_message, 1, 4000), SUBSTR(p_error_stack, 1, 4000));
    COMMIT;
  END log_msg;

  PROCEDURE info(p_batch_id NUMBER, p_source VARCHAR2, p_message VARCHAR2) IS
  BEGIN log_msg(p_batch_id, 'INFO', p_source, p_message); END info;

  PROCEDURE warn(p_batch_id NUMBER, p_source VARCHAR2, p_message VARCHAR2) IS
  BEGIN log_msg(p_batch_id, 'WARN', p_source, p_message); END warn;

  PROCEDURE error(p_batch_id NUMBER, p_source VARCHAR2, p_message VARCHAR2) IS
  BEGIN
    log_msg(p_batch_id, 'ERROR', p_source, p_message, DBMS_UTILITY.FORMAT_ERROR_STACK || DBMS_UTILITY.FORMAT_ERROR_BACKTRACE);
  END error;

  FUNCTION start_step(p_batch_id NUMBER, p_step_name VARCHAR2) RETURN NUMBER IS
    PRAGMA AUTONOMOUS_TRANSACTION;
    l_id NUMBER;
  BEGIN
    INSERT INTO step_log (batch_id, step_name, status) VALUES (p_batch_id, p_step_name, gc_status_running)
    RETURNING step_id INTO l_id;
    COMMIT;
    RETURN l_id;
  END start_step;

  PROCEDURE end_step(p_step_id NUMBER, p_status VARCHAR2 DEFAULT 'SUCCESS',
                     p_rows_in NUMBER DEFAULT NULL, p_rows_out NUMBER DEFAULT NULL,
                     p_rows_rejected NUMBER DEFAULT NULL, p_message VARCHAR2 DEFAULT NULL) IS
    PRAGMA AUTONOMOUS_TRANSACTION;
  BEGIN
    UPDATE step_log
       SET status = p_status, end_ts = SYSTIMESTAMP, rows_in = p_rows_in, rows_out = p_rows_out,
           rows_rejected = p_rows_rejected, message = SUBSTR(p_message, 1, 4000)
     WHERE step_id = p_step_id;
    COMMIT;
  END end_step;

END pkg_etl_log;
/
