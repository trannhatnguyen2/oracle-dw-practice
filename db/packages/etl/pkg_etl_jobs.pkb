CREATE OR REPLACE PACKAGE BODY pkg_etl_jobs AS

  gc_chain CONSTANT VARCHAR2(30) := 'CHN_ETL_DAILY';
  gc_job   CONSTANT VARCHAR2(30) := 'JOB_ETL_DAILY';

  FUNCTION current_batch RETURN NUMBER IS
    l_id NUMBER;
  BEGIN
    SELECT TO_NUMBER(config_value) INTO l_id FROM config WHERE config_key = 'CHAIN_BATCH_ID';
    RETURN l_id;
  END current_batch;

  PROCEDURE save_batch(p_id NUMBER) IS
  BEGIN
    MERGE INTO config c USING (SELECT 'CHAIN_BATCH_ID' AS k FROM dual) s ON (c.config_key = s.k)
    WHEN MATCHED THEN UPDATE SET config_value = TO_CHAR(p_id)
    WHEN NOT MATCHED THEN INSERT (config_key, config_value, description) VALUES (s.k, TO_CHAR(p_id), 'Batch currently driven by the scheduler chain');
    COMMIT;
  END save_batch;

  PROCEDURE phase(p_phase VARCHAR2) IS
  BEGIN
    pkg_etl_orchestrator.run_phase(current_batch, p_phase);
  END phase;

  PROCEDURE step_start IS
    l_running NUMBER;
    l_id      NUMBER;
  BEGIN
    SELECT COUNT(*) INTO l_running FROM batch_run WHERE status = 'RUNNING' AND start_ts > SYSTIMESTAMP - INTERVAL '6' HOUR;
    IF l_running > 0 THEN
      RAISE_APPLICATION_ERROR(pkg_etl_exceptions.gc_lock_busy_code, 'Another batch is RUNNING - chain not started');
    END IF;
    l_id := pkg_etl_ctl.start_batch(SYSDATE, 'INCREMENTAL');
    save_batch(l_id);
    pkg_etl_log.info(l_id, 'ETL.PKG_ETL_JOBS', 'chain batch started');
  END step_start;

  PROCEDURE step_extract  IS BEGIN phase('EXTRACT');  END;
  PROCEDURE step_dq_pre   IS BEGIN phase('DQ_PRE');   END;
  PROCEDURE step_dims     IS BEGIN phase('DIMS');     END;
  PROCEDURE step_facts    IS BEGIN phase('FACTS');    END;
  PROCEDURE step_dq_post  IS BEGIN phase('DQ_POST');  END;
  PROCEDURE step_mart     IS BEGIN phase('MART');     END;
  PROCEDURE step_dq_mart  IS BEGIN phase('DQ_MART');  END;

  PROCEDURE step_finalize IS
  BEGIN
    phase('FINALIZE');
    pkg_etl_ctl.end_batch(current_batch, 'SUCCESS');
  END step_finalize;

  PROCEDURE step_fail IS
  BEGIN
    pkg_etl_ctl.end_batch(current_batch, 'FAILED', 'scheduler chain step failed - see STEP_LOG / EVENT_LOG');
  END step_fail;

  PROCEDURE drop_quietly(p_kind VARCHAR2, p_name VARCHAR2) IS
  BEGIN
    IF p_kind = 'JOB' THEN DBMS_SCHEDULER.DROP_JOB(p_name, force => TRUE);
    ELSIF p_kind = 'CHAIN' THEN DBMS_SCHEDULER.DROP_CHAIN(p_name, force => TRUE);
    ELSE DBMS_SCHEDULER.DROP_PROGRAM(p_name, force => TRUE); END IF;
  EXCEPTION WHEN OTHERS THEN NULL;
  END drop_quietly;

  PROCEDURE create_jobs IS
    TYPE t_names IS TABLE OF VARCHAR2(20);
    l_steps t_names := t_names('START','EXTRACT','DQ_PRE','DIMS','FACTS','DQ_POST','MART','DQ_MART','FINALIZE','FAIL');
    l_prev  VARCHAR2(20);
    l_fail  VARCHAR2(4000);
  BEGIN
    drop_quietly('JOB', gc_job);
    drop_quietly('CHAIN', gc_chain);
    FOR i IN 1 .. l_steps.COUNT LOOP
      drop_quietly('PROGRAM', 'PRG_ETL_' || l_steps(i));
      DBMS_SCHEDULER.CREATE_PROGRAM(program_name => 'PRG_ETL_' || l_steps(i), program_type => 'STORED_PROCEDURE',
        program_action => 'PKG_ETL_JOBS.STEP_' || l_steps(i), number_of_arguments => 0, enabled => TRUE);
    END LOOP;

    DBMS_SCHEDULER.CREATE_CHAIN(chain_name => gc_chain, comments => 'Daily Sales DWH pipeline');
    FOR i IN 1 .. l_steps.COUNT LOOP
      DBMS_SCHEDULER.DEFINE_CHAIN_STEP(gc_chain, 'S_' || l_steps(i), 'PRG_ETL_' || l_steps(i));
    END LOOP;
    DBMS_SCHEDULER.DEFINE_CHAIN_RULE(gc_chain, 'TRUE', 'START S_START');
    FOR i IN 2 .. l_steps.COUNT - 1 LOOP   -- EXTRACT .. FINALIZE, sequential on success
      l_prev := l_steps(i - 1);
      DBMS_SCHEDULER.DEFINE_CHAIN_RULE(gc_chain, 'S_' || l_prev || ' SUCCEEDED', 'START S_' || l_steps(i));
    END LOOP;
    FOR i IN 1 .. l_steps.COUNT - 2 LOOP   -- any failure before FINALIZE routes to S_FAIL (once)
      l_fail := l_fail || CASE WHEN i > 1 THEN ' OR ' END || 'S_' || l_steps(i) || ' FAILED';
    END LOOP;
    l_fail := l_fail || ' OR S_FINALIZE FAILED';
    DBMS_SCHEDULER.DEFINE_CHAIN_RULE(gc_chain, l_fail, 'START S_FAIL');
    DBMS_SCHEDULER.DEFINE_CHAIN_RULE(gc_chain, 'S_FINALIZE SUCCEEDED', 'END 0');
    DBMS_SCHEDULER.DEFINE_CHAIN_RULE(gc_chain, 'S_FAIL COMPLETED', 'END 1');
    DBMS_SCHEDULER.ENABLE(gc_chain);

    DBMS_SCHEDULER.CREATE_JOB(job_name => gc_job, job_type => 'CHAIN', job_action => gc_chain,
      repeat_interval => 'FREQ=DAILY;BYHOUR=2;BYMINUTE=0;BYSECOND=0', enabled => FALSE,
      comments => 'Daily incremental ETL (disabled by default, enable with make job-enable)');
  END create_jobs;

  PROCEDURE enable_jobs  IS BEGIN DBMS_SCHEDULER.ENABLE(gc_job);  END;
  PROCEDURE disable_jobs IS BEGIN DBMS_SCHEDULER.DISABLE(gc_job, force => TRUE); END;
  PROCEDURE run_now      IS BEGIN DBMS_SCHEDULER.RUN_JOB(gc_job, use_current_session => FALSE); END;

END pkg_etl_jobs;
/
