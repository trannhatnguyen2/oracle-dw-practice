CREATE OR REPLACE PACKAGE BODY pkg_scd AS

  gc_pkg CONSTANT VARCHAR2(30) := 'DWH.PKG_SCD';
  gc_nl  CONSTANT VARCHAR2(2)  := CHR(10);

  -- STANDARD_HASH over the listed columns; NULLs and dates are normalised so the hash is NLS independent
  FUNCTION hash_expr(p_cols SYS.ODCIVARCHAR2LIST, p_alias VARCHAR2, p_owner VARCHAR2, p_view VARCHAR2) RETURN VARCHAR2 IS
    l_expr VARCHAR2(4000);
    l_type VARCHAR2(30);
  BEGIN
    IF p_cols.COUNT = 0 THEN RETURN 'CAST(NULL AS RAW(32))'; END IF;
    FOR i IN 1 .. p_cols.COUNT LOOP
      SELECT data_type INTO l_type FROM all_tab_columns
       WHERE owner = p_owner AND table_name = p_view AND column_name = UPPER(p_cols(i));
      l_expr := l_expr || CASE WHEN i > 1 THEN '||''|''||' END
             || CASE WHEN l_type = 'DATE'
                     THEN 'NVL(TO_CHAR(' || p_alias || '.' || p_cols(i) || ',''YYYYMMDDHH24MISS''),''~'')'
                     ELSE 'NVL(TO_CHAR(' || p_alias || '.' || p_cols(i) || '),''~'')' END;
    END LOOP;
    RETURN 'STANDARD_HASH(' || l_expr || ',''SHA256'')';
  END hash_expr;

  FUNCTION col_list(p_cols SYS.ODCIVARCHAR2LIST, p_prefix VARCHAR2 DEFAULT NULL, p_sep VARCHAR2 DEFAULT ', ') RETURN VARCHAR2 IS
    l_out VARCHAR2(4000);
  BEGIN
    FOR i IN 1 .. p_cols.COUNT LOOP
      l_out := l_out || CASE WHEN i > 1 THEN p_sep END || p_prefix || p_cols(i);
    END LOOP;
    RETURN l_out;
  END col_list;

  FUNCTION set_list(p_cols SYS.ODCIVARCHAR2LIST) RETURN VARCHAR2 IS
    l_out VARCHAR2(4000);
  BEGIN
    FOR i IN 1 .. p_cols.COUNT LOOP
      l_out := l_out || CASE WHEN i > 1 THEN ', ' END || 'd.' || p_cols(i) || ' = s.' || p_cols(i);
    END LOOP;
    RETURN l_out;
  END set_list;

  PROCEDURE load_dim(p_dim_name VARCHAR2, p_batch_id NUMBER) IS
    l_cfg      etl.scd_config%ROWTYPE;
    l_scd1     SYS.ODCIVARCHAR2LIST;
    l_scd2     SYS.ODCIVARCHAR2LIST;
    l_owner    VARCHAR2(30);
    l_view     VARCHAR2(30);
    l_dim      VARCHAR2(60) := UPPER(p_dim_name);
    l_bk       VARCHAR2(60);
    l_h1       VARCHAR2(4000);
    l_h2       VARCHAR2(4000);
    l_sql      VARCHAR2(32000);
    l_step     NUMBER;
    l_src      NUMBER;
    l_upd1     NUMBER := 0;
    l_expired  NUMBER := 0;
    l_inserted NUMBER := 0;
    l_attrs    VARCHAR2(4000);
  BEGIN
    l_step := etl.pkg_etl_log.start_step(p_batch_id, 'DWH.' || l_dim);
    SELECT * INTO l_cfg FROM etl.scd_config WHERE dim_name = l_dim;
    l_owner := UPPER(REGEXP_SUBSTR(l_cfg.source_view, '[^.]+', 1, 1));
    l_view  := UPPER(REGEXP_SUBSTR(l_cfg.source_view, '[^.]+', 1, 2));
    l_bk    := l_cfg.bk_column;
    l_scd1  := etl.pkg_utils.split_list(l_cfg.scd1_columns);
    l_scd2  := etl.pkg_utils.split_list(l_cfg.scd2_columns);
    l_h1    := hash_expr(l_scd1, 's', l_owner, l_view);
    l_h2    := hash_expr(l_scd2, 's', l_owner, l_view);
    l_attrs := l_bk || CASE WHEN l_scd1.COUNT > 0 THEN ', ' || col_list(l_scd1) END
                    || CASE WHEN l_scd2.COUNT > 0 THEN ', ' || col_list(l_scd2) END;

    EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM ' || l_cfg.source_view INTO l_src;

    -- 1) SCD1: overwrite attributes on all versions of the key when the SCD1 hash differs
    IF l_scd1.COUNT > 0 THEN
      l_sql := 'MERGE INTO ' || l_dim || ' d USING (SELECT s.' || l_bk || ' AS bk_, ' || col_list(l_scd1, 's.') || ', '
            || l_h1 || ' AS h1_ FROM ' || l_cfg.source_view || ' s) s ON (d.' || l_bk || ' = s.bk_)' || gc_nl
            || 'WHEN MATCHED THEN UPDATE SET ' || set_list(l_scd1)
            || ', d.row_hash_scd1 = s.h1_, d.etl_batch_id_update = :b, d.updated_ts = SYSDATE' || gc_nl
            || 'WHERE d.row_hash_scd1 IS NULL OR d.row_hash_scd1 <> s.h1_';
      EXECUTE IMMEDIATE l_sql USING p_batch_id;
      l_upd1 := SQL%ROWCOUNT;
    END IF;

    -- 2) SCD2: expire the current version when the SCD2 hash differs
    IF l_scd2.COUNT > 0 THEN
      l_sql := 'MERGE INTO ' || l_dim || ' d USING (SELECT s.' || l_bk || ' AS bk_, s.effective_from_src AS eff_, '
            || l_h2 || ' AS h2_ FROM ' || l_cfg.source_view || ' s) s ON (d.' || l_bk || ' = s.bk_)' || gc_nl
            || 'WHEN MATCHED THEN UPDATE SET d.is_current = ''N'','
            || ' d.effective_to = GREATEST(s.eff_, d.effective_from + 1/86400) - 1/86400,'
            || ' d.etl_batch_id_update = :b, d.updated_ts = SYSDATE' || gc_nl
            || 'WHERE d.is_current = ''Y'' AND d.row_hash_scd2 <> s.h2_';
      EXECUTE IMMEDIATE l_sql USING p_batch_id;
      l_expired := SQL%ROWCOUNT;
    END IF;

    -- 3) insert first versions (new keys) and new versions (keys just expired)
    l_sql := 'INSERT INTO ' || l_dim || ' (' || l_attrs || ', row_hash_scd1, row_hash_scd2, effective_from, effective_to,'
          || ' is_current, version_no, etl_batch_id_insert)' || gc_nl
          || 'SELECT ' || REPLACE(',' || l_attrs, ',', ', s.') || ', ' || l_h1 || ', ' || l_h2 || ',' || gc_nl
          || ' CASE WHEN p.max_ver IS NULL THEN DATE ''1900-01-01'' ELSE GREATEST(s.effective_from_src, p.max_from + 1/86400) END,'
          || ' DATE ''9999-12-31'', ''Y'', NVL(p.max_ver, 0) + 1, :b' || gc_nl
          || 'FROM ' || l_cfg.source_view || ' s' || gc_nl
          || 'LEFT JOIN (SELECT ' || l_bk || ' AS bk_, MAX(version_no) AS max_ver, MAX(effective_from) AS max_from FROM ' || l_dim
          || ' GROUP BY ' || l_bk || ') p ON p.bk_ = s.' || l_bk || gc_nl
          || 'WHERE NOT EXISTS (SELECT 1 FROM ' || l_dim || ' d WHERE d.' || l_bk || ' = s.' || l_bk || ' AND d.is_current = ''Y'')';
    -- REPLACE above yields ", s.a, s.b" with a leading ", " that must be dropped
    l_sql := REPLACE(l_sql, 'SELECT , s.', 'SELECT s.');
    EXECUTE IMMEDIATE l_sql USING p_batch_id;
    l_inserted := SQL%ROWCOUNT;

    etl.pkg_etl_log.end_step(l_step, 'SUCCESS', p_rows_in => l_src, p_rows_out => l_inserted,
        p_message => 'scd1_updated=' || l_upd1 || ' scd2_expired=' || l_expired || ' inserted=' || l_inserted);
  EXCEPTION
    WHEN OTHERS THEN
      etl.pkg_etl_log.error(p_batch_id, gc_pkg, 'load_dim ' || l_dim || ' failed: ' || SQLERRM);
      IF l_step IS NOT NULL THEN etl.pkg_etl_log.end_step(l_step, 'FAILED', p_message => SQLERRM); END IF;
      RAISE;
  END load_dim;

END pkg_scd;
/
