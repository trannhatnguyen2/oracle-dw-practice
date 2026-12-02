CREATE OR REPLACE PACKAGE BODY pkg_stg_load AS

  gc_pkg CONSTANT VARCHAR2(30) := 'STG.PKG_STG_LOAD';

  TYPE t_tab_def IS RECORD (table_name VARCHAR2(30), load_type VARCHAR2(4));
  TYPE t_tab_defs IS TABLE OF t_tab_def;

  FUNCTION table_list RETURN t_tab_defs IS
    l t_tab_defs := t_tab_defs();
    PROCEDURE add(p_name VARCHAR2, p_type VARCHAR2) IS
    BEGIN l.EXTEND; l(l.COUNT).table_name := p_name; l(l.COUNT).load_type := p_type; END;
  BEGIN
    add('REGION', 'FULL'); add('PRODUCT_CATEGORY', 'FULL'); add('SUPPLIER', 'FULL');
    add('STORE', 'INCR'); add('EMPLOYEE', 'INCR'); add('PROMOTION', 'INCR');
    add('CUSTOMER', 'INCR'); add('PRODUCT', 'INCR');
    add('ORDERS', 'INCR'); add('ORDER_ITEM', 'INCR'); add('PAYMENT', 'INCR'); add('SHIPMENT', 'INCR');
    RETURN l;
  END table_list;

  PROCEDURE load_table(p_batch_id NUMBER, p_def t_tab_def, p_as_of DATE, p_mode VARCHAR2) IS
    l_step NUMBER;
    l_wm   DATE;
    l_rows NUMBER;
  BEGIN
    l_step := etl.pkg_etl_log.start_step(p_batch_id, 'STG.' || p_def.table_name);
    IF p_mode = 'FULL' OR p_def.load_type = 'FULL' THEN
      l_wm := DATE '1900-01-01';
    ELSE
      BEGIN
        SELECT last_value INTO l_wm FROM etl.watermark WHERE table_name = p_def.table_name;
      EXCEPTION WHEN NO_DATA_FOUND THEN l_wm := DATE '1900-01-01';
      END;
    END IF;

    EXECUTE IMMEDIATE 'TRUNCATE TABLE stg_' || p_def.table_name;
    -- STG columns = SRC columns + (stg_batch_id, stg_load_ts, dq_status)
    EXECUTE IMMEDIATE 'INSERT /*+ APPEND */ INTO stg_' || p_def.table_name
      || ' SELECT s.*, :b, SYSDATE, ''VALID'' FROM src.' || p_def.table_name
      || ' s WHERE s.updated_at > :wm AND s.updated_at <= :asof'
      USING p_batch_id, l_wm, p_as_of;
    l_rows := SQL%ROWCOUNT;
    COMMIT;
    etl.pkg_etl_log.end_step(l_step, 'SUCCESS', p_rows_in => l_rows, p_rows_out => l_rows,
                             p_message => 'window (' || TO_CHAR(l_wm, 'YYYY-MM-DD HH24:MI:SS') || ', '
                                          || TO_CHAR(p_as_of, 'YYYY-MM-DD HH24:MI:SS') || ']');
  EXCEPTION
    WHEN OTHERS THEN
      ROLLBACK;
      etl.pkg_etl_log.error(p_batch_id, gc_pkg, 'load ' || p_def.table_name || ' failed: ' || SQLERRM);
      etl.pkg_etl_log.end_step(l_step, 'FAILED', p_message => SQLERRM);
      RAISE;
  END load_table;

  PROCEDURE load_all(p_batch_id NUMBER, p_as_of DATE, p_mode VARCHAR2) IS
    l_defs t_tab_defs := table_list;
  BEGIN
    FOR i IN 1 .. l_defs.COUNT LOOP
      load_table(p_batch_id, l_defs(i), p_as_of, p_mode);
    END LOOP;
  END load_all;

END pkg_stg_load;
/
