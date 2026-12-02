CREATE OR REPLACE PACKAGE BODY pkg_etl_orchestrator AS

  gc_pkg CONSTANT VARCHAR2(30) := 'ETL.PKG_ETL_ORCHESTRATOR';

  TYPE t_phases IS TABLE OF VARCHAR2(20);
  gc_phases CONSTANT t_phases := t_phases('EXTRACT','DQ_PRE','DIMS','FACTS','DQ_POST','MART','DQ_MART','FINALIZE');

  gc_tables CONSTANT SYS.ODCIVARCHAR2LIST := SYS.ODCIVARCHAR2LIST(
    'REGION','PRODUCT_CATEGORY','SUPPLIER','STORE','EMPLOYEE','PROMOTION',
    'CUSTOMER','PRODUCT','ORDERS','ORDER_ITEM','PAYMENT','SHIPMENT');

  PROCEDURE check_gate(p_ok BOOLEAN, p_phase VARCHAR2) IS
  BEGIN
    IF NOT p_ok THEN
      RAISE_APPLICATION_ERROR(pkg_etl_exceptions.gc_dq_gate_code,
        'Data quality gate closed in phase ' || p_phase || ' (FATAL rule failed) - see DQ.V_DQ_LATEST');
    END IF;
  END check_gate;

  PROCEDURE do_phase(p_batch ETL.batch_run%ROWTYPE, p_phase VARCHAR2) IS
    l_ok BOOLEAN;
  BEGIN
    CASE p_phase
      WHEN 'EXTRACT'  THEN stg.pkg_stg_load.load_all(p_batch.batch_id, p_batch.as_of_ts, p_batch.run_mode);
      WHEN 'DQ_PRE'   THEN
        dq.pkg_dq.run_phase(p_batch.batch_id, 'PRE', p_batch.as_of_ts, p_batch.run_mode, l_ok);
        check_gate(l_ok, p_phase);
      WHEN 'DIMS'     THEN dwh.pkg_dim_load.load_all(p_batch.batch_id);
      WHEN 'FACTS'    THEN dwh.pkg_fact_load.load_all(p_batch.batch_id);
      WHEN 'DQ_POST'  THEN
        dq.pkg_dq.run_phase(p_batch.batch_id, 'POST', p_batch.as_of_ts, p_batch.run_mode, l_ok, p_skip_layer => 'MART');
        check_gate(l_ok, p_phase);
      WHEN 'MART'     THEN mart.pkg_mart.refresh_all(p_batch.batch_id);
      WHEN 'DQ_MART'  THEN
        dq.pkg_dq.run_phase(p_batch.batch_id, 'POST', p_batch.as_of_ts, p_batch.run_mode, l_ok, p_only_layer => 'MART');
        check_gate(l_ok, p_phase);
      WHEN 'FINALIZE' THEN
        FOR i IN 1 .. gc_tables.COUNT LOOP
          pkg_etl_ctl.set_watermark(gc_tables(i), p_batch.as_of_ts, p_batch.batch_id);
        END LOOP;
      ELSE RAISE_APPLICATION_ERROR(pkg_etl_exceptions.gc_bad_param_code, 'Unknown phase ' || p_phase);
    END CASE;
  END do_phase;

  PROCEDURE exec_phase(p_batch ETL.batch_run%ROWTYPE, p_phase VARCHAR2) IS
    l_step NUMBER;
    l_name VARCHAR2(40) := 'PHASE.' || p_phase;
  BEGIN
    IF pkg_etl_ctl.step_succeeded(p_batch.batch_id, l_name) THEN
      pkg_etl_log.info(p_batch.batch_id, gc_pkg, 'skip ' || l_name || ' (already succeeded in this batch)');
      RETURN;
    END IF;
    l_step := pkg_etl_log.start_step(p_batch.batch_id, l_name);
    BEGIN
      do_phase(p_batch, p_phase);
      COMMIT;
      pkg_etl_log.end_step(l_step, 'SUCCESS');
    EXCEPTION
      WHEN OTHERS THEN
        ROLLBACK;
        pkg_etl_log.error(p_batch.batch_id, gc_pkg, l_name || ' failed: ' || SQLERRM);
        pkg_etl_log.end_step(l_step, 'FAILED', p_message => SQLERRM);
        RAISE;
    END;
  END exec_phase;

  PROCEDURE run_phase(p_batch_id NUMBER, p_phase VARCHAR2) IS
  BEGIN
    exec_phase(pkg_etl_ctl.get_batch(p_batch_id), UPPER(p_phase));
  END run_phase;

  PROCEDURE run(p_as_of DATE DEFAULT SYSDATE, p_mode VARCHAR2 DEFAULT 'INCREMENTAL',
                p_refresh_mart BOOLEAN DEFAULT TRUE, p_resume_batch_id NUMBER DEFAULT NULL) IS
    l_id    NUMBER;
    l_batch ETL.batch_run%ROWTYPE;
  BEGIN
    pkg_etl_ctl.acquire_lock;
    IF p_resume_batch_id IS NULL THEN
      l_id := pkg_etl_ctl.start_batch(p_as_of, UPPER(p_mode));
    ELSE
      l_id := p_resume_batch_id;
      pkg_etl_ctl.reopen_batch(l_id);
    END IF;
    l_batch := pkg_etl_ctl.get_batch(l_id);
    pkg_etl_log.info(l_id, gc_pkg, 'batch start mode=' || l_batch.run_mode || ' as_of=' || TO_CHAR(l_batch.as_of_ts, 'YYYY-MM-DD HH24:MI:SS'));

    BEGIN
      FOR i IN 1 .. gc_phases.COUNT LOOP
        IF gc_phases(i) IN ('MART', 'DQ_MART') AND NOT p_refresh_mart THEN
          NULL;  -- mart refresh deliberately skipped (e.g. history replay refreshes once at the end)
        ELSE
          exec_phase(l_batch, gc_phases(i));
        END IF;
      END LOOP;
      pkg_etl_ctl.end_batch(l_id, 'SUCCESS');
      pkg_etl_log.info(l_id, gc_pkg, 'batch success');
    EXCEPTION
      WHEN OTHERS THEN
        pkg_etl_ctl.end_batch(l_id, CASE WHEN SQLCODE = pkg_etl_exceptions.gc_dq_gate_code THEN 'DQ_FAILED' ELSE 'FAILED' END, SQLERRM);
        pkg_etl_ctl.release_lock;
        RAISE;
    END;
    pkg_etl_ctl.release_lock;
  END run;

END pkg_etl_orchestrator;
/
