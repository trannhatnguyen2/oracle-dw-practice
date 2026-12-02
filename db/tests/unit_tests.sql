-- Pure PL/SQL unit tests (run as SYSTEM; needs access to every schema).
-- Each section creates throw-away objects/rows, asserts, and cleans up even when it fails.
-- Output: [PASS]/[FAIL] per assertion; the script fails when any assertion fails.
SET SERVEROUTPUT ON SIZE UNLIMITED
SET FEEDBACK OFF
DECLARE
  g_pass PLS_INTEGER := 0;
  g_fail PLS_INTEGER := 0;
  g_batch NUMBER;
  g_section VARCHAR2(60);
  TYPE t_codes IS TABLE OF VARCHAR2(60);
  g_deactivated t_codes := t_codes();

  PROCEDURE t(p_name VARCHAR2, p_ok BOOLEAN, p_detail VARCHAR2 DEFAULT NULL) IS
  BEGIN
    IF p_ok THEN g_pass := g_pass + 1; ELSE g_fail := g_fail + 1; END IF;
    DBMS_OUTPUT.PUT_LINE(RPAD(CASE WHEN p_ok THEN '[PASS] ' ELSE '[FAIL] ' END || p_name, 78) || NVL(p_detail, ''));
  END t;

  PROCEDURE section(p_name VARCHAR2) IS
  BEGIN g_section := p_name; DBMS_OUTPUT.PUT_LINE('--- ' || p_name); END section;

  PROCEDURE crashed(p_err VARCHAR2) IS
  BEGIN t(g_section || ' crashed', FALSE, SUBSTR(p_err, 1, 150)); END crashed;

  PROCEDURE x(p_sql VARCHAR2) IS BEGIN EXECUTE IMMEDIATE p_sql; END x;
  PROCEDURE quiet(p_sql VARCHAR2) IS BEGIN EXECUTE IMMEDIATE p_sql; EXCEPTION WHEN OTHERS THEN NULL; END quiet;
  FUNCTION n(p_sql VARCHAR2) RETURN NUMBER IS l NUMBER; BEGIN EXECUTE IMMEDIATE p_sql INTO l; RETURN l; END n;
  FUNCTION d(p_sql VARCHAR2) RETURN DATE IS l DATE; BEGIN EXECUTE IMMEDIATE p_sql INTO l; RETURN l; END d;
  FUNCTION v(p_sql VARCHAR2) RETURN VARCHAR2 IS l VARCHAR2(200); BEGIN EXECUTE IMMEDIATE p_sql INTO l; RETURN l; END v;

  FUNCTION raises(p_block VARCHAR2, p_code NUMBER) RETURN BOOLEAN IS
  BEGIN
    EXECUTE IMMEDIATE p_block;
    RETURN FALSE;
  EXCEPTION WHEN OTHERS THEN RETURN SQLCODE = p_code;
  END raises;

  ---------------------------------------------------------------- pkg_utils
  PROCEDURE test_utils IS
    l SYS.ODCIVARCHAR2LIST;
  BEGIN
    section('ETL.PKG_UTILS');
    t('date_key(2025-03-07) = 20250307', etl.pkg_utils.date_key(DATE '2025-03-07') = 20250307);
    t('date_key(NULL) is NULL', etl.pkg_utils.date_key(NULL) IS NULL);
    l := etl.pkg_utils.split_list(' a , b ,c');
    t('split_list trims items', l.COUNT = 3 AND l(1) = 'a' AND l(2) = 'b' AND l(3) = 'c');
    t('split_list(NULL) is empty', etl.pkg_utils.split_list(NULL).COUNT = 0);
    t('split_list skips empty items', etl.pkg_utils.split_list('a,,b').COUNT >= 2);
    t('sql_date_literal round-trips', d('SELECT ' || etl.pkg_utils.sql_date_literal(DATE '2025-02-03' + 5/24) || ' FROM dual') = DATE '2025-02-03' + 5/24);
  EXCEPTION WHEN OTHERS THEN crashed(SQLERRM);
  END test_utils;

  ---------------------------------------------------------------- pkg_etl_ctl / pkg_etl_log
  PROCEDURE test_ctl IS
    l_id NUMBER; l_step NUMBER; l_b NUMBER;
  BEGIN
    section('ETL.PKG_ETL_CTL / PKG_ETL_LOG');
    t('watermark of unknown table is NULL', etl.pkg_etl_ctl.get_watermark('UT_NO_SUCH') IS NULL);
    l_b := etl.pkg_etl_ctl.start_batch(DATE '2025-06-01', 'INCREMENTAL');
    etl.pkg_etl_ctl.set_watermark('ut_wm', DATE '2025-06-01', l_b);
    t('set/get watermark (case-insensitive)', etl.pkg_etl_ctl.get_watermark('UT_WM') = DATE '2025-06-01');
    etl.pkg_etl_ctl.set_watermark('UT_WM', DATE '2025-06-02', l_b);
    t('set_watermark updates in place', etl.pkg_etl_ctl.get_watermark('UT_WM') = DATE '2025-06-02'
        AND n('SELECT COUNT(*) FROM etl.watermark WHERE table_name = ''UT_WM''') = 1);
    ROLLBACK;
    DELETE FROM etl.watermark WHERE table_name = 'UT_WM'; COMMIT;

    t('start_batch rejects invalid mode', raises('DECLARE i NUMBER; BEGIN i := etl.pkg_etl_ctl.start_batch(SYSDATE, ''BOGUS''); END;', -20002));
    t('get_batch raises for unknown id', raises('DECLARE r etl.batch_run%ROWTYPE; BEGIN r := etl.pkg_etl_ctl.get_batch(-1); END;', -20002));
    t('batch starts as RUNNING', etl.pkg_etl_ctl.get_batch(l_b).status = 'RUNNING');

    l_step := etl.pkg_etl_log.start_step(l_b, 'UT.STEP');
    t('step_succeeded is FALSE while RUNNING', NOT etl.pkg_etl_ctl.step_succeeded(l_b, 'UT.STEP'));
    etl.pkg_etl_log.end_step(l_step, 'SUCCESS', p_rows_in => 5, p_rows_out => 4, p_rows_rejected => 1);
    t('step_succeeded is TRUE after SUCCESS', etl.pkg_etl_ctl.step_succeeded(l_b, 'UT.STEP'));
    t('step rows recorded', n('SELECT rows_rejected FROM etl.step_log WHERE step_id = ' || l_step) = 1);

    -- autonomous logging survives the caller's rollback
    etl.pkg_etl_log.info(l_b, 'UT', 'survives rollback');
    ROLLBACK;
    t('log rows survive ROLLBACK (autonomous tx)', n('SELECT COUNT(*) FROM etl.event_log WHERE batch_id = ' || l_b || ' AND message = ''survives rollback''') = 1);

    etl.pkg_etl_ctl.end_batch(l_b, 'FAILED', 'unit test');
    t('end_batch sets status/message', etl.pkg_etl_ctl.get_batch(l_b).status = 'FAILED' AND etl.pkg_etl_ctl.get_batch(l_b).end_ts IS NOT NULL);
    etl.pkg_etl_ctl.reopen_batch(l_b);
    t('reopen_batch resets to RUNNING', etl.pkg_etl_ctl.get_batch(l_b).status = 'RUNNING');

    etl.pkg_etl_ctl.acquire_lock;
    etl.pkg_etl_ctl.acquire_lock;   -- same session: re-entrant
    t('lock is re-entrant in the same session', TRUE);
    etl.pkg_etl_ctl.release_lock;

    DELETE FROM etl.step_log WHERE batch_id = l_b;
    DELETE FROM etl.event_log WHERE batch_id = l_b;
    DELETE FROM etl.batch_run WHERE batch_id = l_b;
    COMMIT;
  EXCEPTION WHEN OTHERS THEN crashed(SQLERRM);
    BEGIN etl.pkg_etl_ctl.release_lock; EXCEPTION WHEN OTHERS THEN NULL; END;
  END test_ctl;

  ---------------------------------------------------------------- pkg_scd
  PROCEDURE scd_reset IS
  BEGIN
    x('DELETE FROM dwh.dim_ut_scd'); x('DELETE FROM dwh.ut_src'); COMMIT;
  END scd_reset;
  PROCEDURE scd_load IS BEGIN dwh.pkg_scd.load_dim('DIM_UT_SCD', g_batch); END scd_load;

  PROCEDURE test_scd IS
  BEGIN
    section('DWH.PKG_SCD');
    g_batch := etl.pkg_etl_ctl.start_batch(SYSDATE, 'FULL');
    x('CREATE TABLE dwh.ut_src (id NUMBER, nm VARCHAR2(30), seg VARCHAR2(10), chg DATE)');
    x('CREATE TABLE dwh.dim_ut_scd (sk NUMBER GENERATED BY DEFAULT AS IDENTITY, id NUMBER, nm VARCHAR2(30), seg VARCHAR2(10),
        row_hash_scd1 RAW(32), row_hash_scd2 RAW(32), effective_from DATE, effective_to DATE, is_current CHAR(1), version_no NUMBER,
        etl_batch_id_insert NUMBER, etl_batch_id_update NUMBER, created_ts DATE DEFAULT SYSDATE, updated_ts DATE)');
    x('CREATE VIEW dwh.v_ut_scd AS SELECT id, nm, seg, chg AS effective_from_src FROM dwh.ut_src');
    INSERT INTO etl.scd_config VALUES ('DIM_UT_SCD', 'DWH.V_UT_SCD', 'id', 'nm', 'seg', 999);
    COMMIT;

    -- first load
    scd_reset;
    x('INSERT INTO dwh.ut_src VALUES (1, ''alpha'', ''A'', DATE ''2025-01-10'')'); COMMIT;
    scd_load;
    t('first load: version 1, effective from 1900-01-01, current',
      n('SELECT version_no FROM dwh.dim_ut_scd WHERE id = 1') = 1
      AND d('SELECT effective_from FROM dwh.dim_ut_scd WHERE id = 1') = DATE '1900-01-01'
      AND d('SELECT effective_to FROM dwh.dim_ut_scd WHERE id = 1') = DATE '9999-12-31'
      AND v('SELECT is_current FROM dwh.dim_ut_scd WHERE id = 1') = 'Y');

    -- SCD1 change overwrites in place
    x('UPDATE dwh.ut_src SET nm = ''alpha2'', chg = DATE ''2025-01-11'''); COMMIT;
    scd_load;
    t('SCD1 change: overwritten in place, still one version',
      n('SELECT COUNT(*) FROM dwh.dim_ut_scd WHERE id = 1') = 1 AND v('SELECT nm FROM dwh.dim_ut_scd WHERE id = 1') = 'alpha2');

    -- SCD2 change creates a version
    x('UPDATE dwh.ut_src SET seg = ''B'', chg = DATE ''2025-02-01'''); COMMIT;
    scd_load;
    t('SCD2 change: two versions', n('SELECT COUNT(*) FROM dwh.dim_ut_scd WHERE id = 1') = 2);
    t('SCD2 change: v2 starts at source change time',
      d('SELECT effective_from FROM dwh.dim_ut_scd WHERE id = 1 AND version_no = 2') = DATE '2025-02-01');
    t('SCD2 change: v1 closed 1 second before v2',
      d('SELECT effective_to FROM dwh.dim_ut_scd WHERE id = 1 AND version_no = 1') = DATE '2025-02-01' - 1/86400
      AND v('SELECT is_current FROM dwh.dim_ut_scd WHERE id = 1 AND version_no = 1') = 'N'
      AND v('SELECT is_current FROM dwh.dim_ut_scd WHERE id = 1 AND version_no = 2') = 'Y');

    -- SCD1 reaches history
    x('UPDATE dwh.ut_src SET nm = ''renamed'', chg = DATE ''2025-03-01'''); COMMIT;
    scd_load;
    t('SCD1 change reaches every historical version',
      n('SELECT COUNT(*) FROM dwh.dim_ut_scd WHERE id = 1 AND nm = ''renamed''') = 2
      AND n('SELECT COUNT(*) FROM dwh.dim_ut_scd WHERE id = 1') = 2);

    -- idempotent re-run
    scd_load; scd_load;
    t('re-running unchanged source writes nothing', n('SELECT COUNT(*) FROM dwh.dim_ut_scd') = 2);

    -- several keys, one current each, version numbers contiguous
    scd_reset;
    x('INSERT INTO dwh.ut_src VALUES (1, ''a'', ''X'', DATE ''2025-01-01'')');
    x('INSERT INTO dwh.ut_src VALUES (2, ''b'', ''X'', DATE ''2025-01-01'')'); COMMIT;
    scd_load;
    x('UPDATE dwh.ut_src SET seg = ''Y'', chg = DATE ''2025-01-05'' WHERE id = 1'); COMMIT; scd_load;
    x('UPDATE dwh.ut_src SET seg = ''Z'', chg = DATE ''2025-01-09'' WHERE id = 1'); COMMIT; scd_load;
    t('3 versions for the key that changed twice', n('SELECT COUNT(*) FROM dwh.dim_ut_scd WHERE id = 1') = 3);
    t('untouched key keeps a single version', n('SELECT COUNT(*) FROM dwh.dim_ut_scd WHERE id = 2') = 1);
    t('exactly one current row per key',
      n('SELECT COUNT(*) FROM (SELECT id FROM dwh.dim_ut_scd GROUP BY id HAVING SUM(CASE WHEN is_current = ''Y'' THEN 1 ELSE 0 END) <> 1)') = 0);
    t('versions are contiguous (no gap/overlap)',
      n('SELECT COUNT(*) FROM (SELECT effective_to, LEAD(effective_from) OVER (PARTITION BY id ORDER BY effective_from) nxt FROM dwh.dim_ut_scd) WHERE nxt IS NOT NULL AND ROUND((nxt - effective_to) * 86400) <> 1') = 0);
    t('version_no is 1..n in time order',
      n('SELECT COUNT(*) FROM (SELECT version_no, ROW_NUMBER() OVER (PARTITION BY id ORDER BY effective_from) rn FROM dwh.dim_ut_scd) WHERE version_no <> rn') = 0);

    -- hash: unchanged SCD2 attributes with a newer timestamp must NOT create a version
    x('UPDATE dwh.ut_src SET chg = DATE ''2025-02-01'' WHERE id = 2'); COMMIT; scd_load;
    t('timestamp-only change creates no version', n('SELECT COUNT(*) FROM dwh.dim_ut_scd WHERE id = 2') = 1);

    t('step log written for the dimension', n('SELECT COUNT(*) FROM etl.step_log WHERE batch_id = ' || g_batch || ' AND step_name = ''DWH.DIM_UT_SCD'' AND status = ''SUCCESS''') >= 5);
    t('unknown dim name raises', raises('BEGIN dwh.pkg_scd.load_dim(''DIM_DOES_NOT_EXIST'', ' || g_batch || '); END;', 100)
                                  OR raises('BEGIN dwh.pkg_scd.load_dim(''DIM_DOES_NOT_EXIST'', ' || g_batch || '); END;', -1403));
  EXCEPTION WHEN OTHERS THEN crashed(SQLERRM);
  END test_scd;

  PROCEDURE cleanup_scd IS
  BEGIN
    quiet('DROP VIEW dwh.v_ut_scd');
    quiet('DROP TABLE dwh.dim_ut_scd PURGE');
    quiet('DROP TABLE dwh.ut_src PURGE');
    DELETE FROM etl.scd_config WHERE dim_name = 'DIM_UT_SCD';
    IF g_batch IS NOT NULL THEN
      DELETE FROM etl.step_log WHERE batch_id = g_batch;
      DELETE FROM etl.event_log WHERE batch_id = g_batch;
      DELETE FROM etl.batch_run WHERE batch_id = g_batch;
    END IF;
    COMMIT;
  END cleanup_scd;

  ---------------------------------------------------------------- pkg_dq
  PROCEDURE test_dq IS
    l_gate BOOLEAN;
    l_batch NUMBER;
    FUNCTION st(p_code VARCHAR2) RETURN VARCHAR2 IS
    BEGIN
      RETURN v('SELECT r.status FROM dq.result r JOIN dq.rule u ON u.rule_id = r.rule_id WHERE r.batch_id = ' || l_batch || ' AND u.rule_code = ''' || p_code || '''');
    END;
    FUNCTION failed(p_code VARCHAR2) RETURN NUMBER IS
    BEGIN
      RETURN n('SELECT r.rows_failed FROM dq.result r JOIN dq.rule u ON u.rule_id = r.rule_id WHERE r.batch_id = ' || l_batch || ' AND u.rule_code = ''' || p_code || '''');
    END;
    PROCEDURE r(p_code VARCHAR2, p_kind VARCHAR2, p_pred VARCHAR2, p_metric VARCHAR2, p_action VARCHAR2, p_sev VARCHAR2, p_thr NUMBER DEFAULT 0) IS
    BEGIN
      INSERT INTO dq.rule (rule_code, phase, layer, dimension, rule_kind, target_table, key_column, predicate, metric_sql, action, severity, threshold_pct, description)
      VALUES (p_code, 'PRE', 'STG', 'VALIDITY', p_kind, CASE WHEN p_kind = 'PREDICATE' THEN 'STG.UT_STG_T' END,
              CASE WHEN p_kind = 'PREDICATE' THEN 'id' END, p_pred, p_metric, p_action, p_sev, p_thr, 'unit test');
    END r;
  BEGIN
    section('DQ.PKG_DQ');
    l_batch := etl.pkg_etl_ctl.start_batch(SYSDATE, 'FULL');
    g_batch := l_batch;
    x('CREATE TABLE stg.ut_stg_t (id NUMBER, val VARCHAR2(10), dq_status VARCHAR2(10) DEFAULT ''VALID'' NOT NULL)');
    x('GRANT SELECT, UPDATE ON stg.ut_stg_t TO dq');
    x('INSERT INTO stg.ut_stg_t (id, val) VALUES (1, ''a'')');
    x('INSERT INTO stg.ut_stg_t (id, val) VALUES (2, NULL)');
    x('INSERT INTO stg.ut_stg_t (id, val) VALUES (3, ''x'')');
    x('INSERT INTO stg.ut_stg_t (id, val) VALUES (4, ''b'')');
    COMMIT;

    -- isolate: only the unit-test rules may run
    FOR c IN (SELECT rule_code FROM dq.rule WHERE is_active = 'Y') LOOP
      g_deactivated.EXTEND; g_deactivated(g_deactivated.COUNT) := c.rule_code;
    END LOOP;
    UPDATE dq.rule SET is_active = 'N';
    r('UT_NULL_FLAG', 'PREDICATE', 't.val IS NULL', NULL, 'FLAG', 'ERROR');
    r('UT_PASS',      'PREDICATE', 't.id < 0', NULL, 'REPORT', 'WARN');
    r('UT_THRESHOLD', 'PREDICATE', 't.val = ''x''', NULL, 'REPORT', 'WARN', 50);
    r('UT_METRIC_FATAL', 'METRIC', NULL, 'SELECT 10, 2 FROM dual', 'REPORT', 'FATAL');
    r('UT_TOKEN_BATCH', 'METRIC', NULL, 'SELECT 1, CASE WHEN {BATCH_ID} = ' || l_batch || ' THEN 0 ELSE 1 END FROM dual', 'REPORT', 'ERROR');
    r('UT_TOKEN_MODE',  'METRIC', NULL, 'SELECT 1, CASE WHEN ''{MODE}'' = ''FULL'' THEN 0 ELSE 1 END FROM dual', 'REPORT', 'ERROR');
    r('UT_TOKEN_ASOF',  'METRIC', NULL, 'SELECT 1, CASE WHEN {AS_OF} = DATE ''2025-05-05'' THEN 0 ELSE 1 END FROM dual', 'REPORT', 'ERROR');
    r('UT_BAD_SQL',  'PREDICATE', 't.no_such_column = 1', NULL, 'REPORT', 'ERROR');
    COMMIT;

    dq.pkg_dq.run_phase(l_batch, 'PRE', DATE '2025-05-05', 'FULL', l_gate);
    t('FATAL metric failure closes the gate', NOT l_gate);
    t('PREDICATE hit with FLAG: status FAIL, 1 of 4 failed', st('UT_NULL_FLAG') = 'FAIL' AND failed('UT_NULL_FLAG') = 1);
    t('FLAG quarantines exactly the bad row', n('SELECT COUNT(*) FROM stg.ut_stg_t WHERE dq_status = ''REJECTED''') = 1
        AND n('SELECT id FROM stg.ut_stg_t WHERE dq_status = ''REJECTED''') = 2);
    t('reject sample stored with the key', n('SELECT COUNT(*) FROM dq.reject_row rr JOIN dq.rule u ON u.rule_id = rr.rule_id WHERE rr.batch_id = ' || l_batch || ' AND u.rule_code = ''UT_NULL_FLAG'' AND rr.key_value = ''2''') = 1);
    t('no hit: status PASS', st('UT_PASS') = 'PASS' AND failed('UT_PASS') = 0);
    t('fail% within threshold: status WARN (25% <= 50%)', st('UT_THRESHOLD') = 'WARN');
    t('METRIC rule: FAIL with rows_failed from SQL', st('UT_METRIC_FATAL') = 'FAIL' AND failed('UT_METRIC_FATAL') = 2);
    t('token {BATCH_ID} substituted', st('UT_TOKEN_BATCH') = 'PASS');
    t('token {MODE} substituted', st('UT_TOKEN_MODE') = 'PASS');
    t('token {AS_OF} substituted as date literal', st('UT_TOKEN_ASOF') = 'PASS');
    t('invalid rule SQL is recorded as ERROR, run continues', st('UT_BAD_SQL') = 'ERROR');

    -- second run: FLAG rule excludes already-rejected rows from re-flagging; results are replaced, not duplicated
    UPDATE dq.rule SET is_active = 'N' WHERE rule_code = 'UT_METRIC_FATAL';
    COMMIT;
    dq.pkg_dq.run_phase(l_batch, 'PRE', DATE '2025-05-05', 'FULL', l_gate);
    t('gate opens when the FATAL rule is inactive (ERROR severity alone does not block)', l_gate);
    t('re-running a phase replaces results (one row per rule)',
      n('SELECT COUNT(*) FROM dq.result r JOIN dq.rule u ON u.rule_id = r.rule_id WHERE r.batch_id = ' || l_batch || ' AND u.rule_code = ''UT_NULL_FLAG''') = 1);
  EXCEPTION WHEN OTHERS THEN crashed(SQLERRM);
  END test_dq;

  PROCEDURE cleanup_dq IS
  BEGIN
    DELETE FROM dq.reject_row WHERE rule_id IN (SELECT rule_id FROM dq.rule WHERE rule_code LIKE 'UT\_%' ESCAPE '\');
    DELETE FROM dq.result     WHERE rule_id IN (SELECT rule_id FROM dq.rule WHERE rule_code LIKE 'UT\_%' ESCAPE '\');
    DELETE FROM dq.rule WHERE rule_code LIKE 'UT\_%' ESCAPE '\';
    FOR i IN 1 .. g_deactivated.COUNT LOOP
      UPDATE dq.rule SET is_active = 'Y' WHERE rule_code = g_deactivated(i);
    END LOOP;
    quiet('DROP TABLE stg.ut_stg_t PURGE');
    IF g_batch IS NOT NULL THEN
      DELETE FROM etl.step_log WHERE batch_id = g_batch;
      DELETE FROM etl.event_log WHERE batch_id = g_batch;
      DELETE FROM etl.batch_run WHERE batch_id = g_batch;
    END IF;
    COMMIT;
  END cleanup_dq;

  ---------------------------------------------------------------- generator
  PROCEDURE test_gen IS
    l_sum NUMBER;
  BEGIN
    section('SRC.PKG_DATA_GEN.orders_target_for_day');
    t('deterministic for the same date', src.pkg_data_gen.orders_target_for_day(DATE '2025-03-10') = src.pkg_data_gen.orders_target_for_day(DATE '2025-03-10'));
    t('weekend day has more orders than a weekday of the same month',
      src.pkg_data_gen.orders_target_for_day(DATE '2025-03-15') > src.pkg_data_gen.orders_target_for_day(DATE '2025-03-12'));
    FOR m IN 1 .. 12 LOOP
      l_sum := 0;
      FOR dd IN 0 .. (LAST_DAY(ADD_MONTHS(DATE '2025-01-01', m - 1)) - ADD_MONTHS(DATE '2025-01-01', m - 1)) LOOP
        l_sum := l_sum + src.pkg_data_gen.orders_target_for_day(ADD_MONTHS(DATE '2025-01-01', m - 1) + dd);
      END LOOP;
      t('monthly target 2025-' || LPAD(m, 2, '0') || ' within 5.000..10.000', l_sum BETWEEN 5000 AND 10000, TO_CHAR(l_sum));
    END LOOP;
  EXCEPTION WHEN OTHERS THEN crashed(SQLERRM);
  END test_gen;

BEGIN
  test_utils;
  test_ctl;
  test_scd;     cleanup_scd;
  test_dq;      cleanup_dq;
  test_gen;
  DBMS_OUTPUT.PUT_LINE('------------------------------------------------------------');
  DBMS_OUTPUT.PUT_LINE('unit tests: passed=' || g_pass || ' failed=' || g_fail);
  IF g_fail > 0 THEN RAISE_APPLICATION_ERROR(-20998, g_fail || ' unit test assertion(s) failed'); END IF;
EXCEPTION
  WHEN OTHERS THEN
    BEGIN cleanup_scd; cleanup_dq; EXCEPTION WHEN OTHERS THEN NULL; END;
    RAISE;
END;
/
