CREATE OR REPLACE PACKAGE BODY pkg_mart AS
  PROCEDURE refresh_all(p_batch_id NUMBER) IS
    l_step NUMBER;
  BEGIN
    l_step := etl.pkg_etl_log.start_step(p_batch_id, 'MART.REFRESH');
    -- one MV per call, parallelism 0: a multi-MV refresh waits on helper jobs ("pipe get") and can hang
    -- inside a scheduler job when no job-queue slave is free
    FOR mv IN (SELECT column_value AS name FROM TABLE(SYS.ODCIVARCHAR2LIST(
                 'MV_SALES_DAILY','MV_SALES_MONTHLY_CATEGORY','MV_CUSTOMER_COHORT'))) LOOP
      DBMS_MVIEW.REFRESH(list => mv.name, method => 'C', atomic_refresh => FALSE, parallelism => 0);
    END LOOP;
    etl.pkg_etl_log.end_step(l_step, 'SUCCESS', p_message => '3 materialized views refreshed');
  EXCEPTION
    WHEN OTHERS THEN
      etl.pkg_etl_log.error(p_batch_id, 'MART.PKG_MART', 'refresh failed: ' || SQLERRM);
      etl.pkg_etl_log.end_step(l_step, 'FAILED', p_message => SQLERRM);
      RAISE;
  END refresh_all;
END pkg_mart;
/
