CREATE OR REPLACE PACKAGE BODY pkg_dq AS

  gc_pkg       CONSTANT VARCHAR2(30) := 'DQ.PKG_DQ';
  gc_sample    CONSTANT PLS_INTEGER  := 20;   -- max sample rows stored per rule

  FUNCTION resolve_tokens(p_sql VARCHAR2, p_batch_id NUMBER, p_as_of DATE, p_mode VARCHAR2) RETURN VARCHAR2 IS
    l_sql VARCHAR2(8000) := p_sql;
  BEGIN
    l_sql := REPLACE(l_sql, '{BATCH_ID}', TO_CHAR(p_batch_id));
    l_sql := REPLACE(l_sql, '{AS_OF}', etl.pkg_utils.sql_date_literal(p_as_of));
    l_sql := REPLACE(l_sql, '{MODE}', p_mode);
    RETURN l_sql;
  END resolve_tokens;

  PROCEDURE save_result(p_batch_id NUMBER, p_rule rule%ROWTYPE, p_checked NUMBER, p_failed NUMBER,
                        p_flagged NUMBER, p_ms NUMBER, p_error VARCHAR2) IS
    l_pct    NUMBER;
    l_status VARCHAR2(5);
  BEGIN
    l_pct := CASE WHEN NVL(p_checked, 0) = 0 THEN 0 ELSE ROUND(100 * p_failed / p_checked, 4) END;
    l_status := CASE
                  WHEN p_error IS NOT NULL THEN 'ERROR'
                  WHEN NVL(p_failed, 0) = 0 THEN 'PASS'
                  WHEN l_pct <= p_rule.threshold_pct THEN 'WARN'
                  ELSE 'FAIL'
                END;
    INSERT INTO result (batch_id, rule_id, phase, rows_checked, rows_failed, fail_pct, status, severity,
                        rows_flagged, duration_ms, message)
    VALUES (p_batch_id, p_rule.rule_id, p_rule.phase, p_checked, p_failed, l_pct, l_status, p_rule.severity,
            p_flagged, p_ms, SUBSTR(p_error, 1, 4000));
  END save_result;

  PROCEDURE run_predicate(p_batch_id NUMBER, p_rule rule%ROWTYPE, p_as_of DATE, p_mode VARCHAR2,
                          p_checked OUT NUMBER, p_failed OUT NUMBER, p_flagged OUT NUMBER) IS
    l_pred VARCHAR2(8000) := resolve_tokens(p_rule.predicate, p_batch_id, p_as_of, p_mode);
  BEGIN
    p_flagged := 0;
    EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM ' || p_rule.target_table || ' t' INTO p_checked;
    EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM ' || p_rule.target_table || ' t WHERE ' || l_pred INTO p_failed;
    IF p_failed > 0 THEN
      IF p_rule.key_column IS NOT NULL THEN
        EXECUTE IMMEDIATE
          'INSERT INTO reject_row (batch_id, rule_id, target_table, key_value, reason) '
          || 'SELECT :b, :r, :tt, TO_CHAR(t.' || p_rule.key_column || '), :why FROM ' || p_rule.target_table
          || ' t WHERE ' || l_pred || ' FETCH FIRST ' || gc_sample || ' ROWS ONLY'
          USING p_batch_id, p_rule.rule_id, p_rule.target_table, p_rule.rule_code;
      END IF;
      IF p_rule.action = 'FLAG' THEN
        EXECUTE IMMEDIATE 'UPDATE ' || p_rule.target_table || ' t SET dq_status = ''REJECTED'' '
                       || 'WHERE t.dq_status = ''VALID'' AND (' || l_pred || ')';
        p_flagged := SQL%ROWCOUNT;
      END IF;
    END IF;
  END run_predicate;

  PROCEDURE run_metric(p_batch_id NUMBER, p_rule rule%ROWTYPE, p_as_of DATE, p_mode VARCHAR2,
                       p_checked OUT NUMBER, p_failed OUT NUMBER) IS
  BEGIN
    EXECUTE IMMEDIATE resolve_tokens(p_rule.metric_sql, p_batch_id, p_as_of, p_mode) INTO p_checked, p_failed;
  END run_metric;

  PROCEDURE run_phase(p_batch_id NUMBER, p_phase VARCHAR2, p_as_of DATE, p_mode VARCHAR2,
                      p_gate_ok OUT BOOLEAN, p_only_layer VARCHAR2 DEFAULT NULL, p_skip_layer VARCHAR2 DEFAULT NULL) IS
    l_checked NUMBER; l_failed NUMBER; l_flagged NUMBER; l_t0 NUMBER; l_err VARCHAR2(4000);
    l_n_pass PLS_INTEGER := 0; l_n_warn PLS_INTEGER := 0; l_n_fail PLS_INTEGER := 0; l_n_fatal PLS_INTEGER := 0;
    l_status VARCHAR2(5);
  BEGIN
    p_gate_ok := TRUE;
    -- re-running a phase for the same batch replaces its previous results
    DELETE FROM reject_row WHERE batch_id = p_batch_id AND rule_id IN
      (SELECT rule_id FROM rule WHERE phase = p_phase AND layer = NVL(p_only_layer, layer) AND layer <> NVL(p_skip_layer, '-'));
    DELETE FROM result WHERE batch_id = p_batch_id AND phase = p_phase AND rule_id IN
      (SELECT rule_id FROM rule WHERE layer = NVL(p_only_layer, layer) AND layer <> NVL(p_skip_layer, '-'));

    FOR r IN (SELECT * FROM rule
               WHERE phase = p_phase AND is_active = 'Y'
                 AND layer = NVL(p_only_layer, layer) AND layer <> NVL(p_skip_layer, '-')
               ORDER BY rule_id) LOOP
      l_t0 := DBMS_UTILITY.GET_TIME; l_err := NULL; l_checked := NULL; l_failed := NULL; l_flagged := 0;
      BEGIN
        IF r.rule_kind = 'PREDICATE' THEN
          run_predicate(p_batch_id, r, p_as_of, p_mode, l_checked, l_failed, l_flagged);
        ELSE
          run_metric(p_batch_id, r, p_as_of, p_mode, l_checked, l_failed);
        END IF;
      EXCEPTION
        WHEN OTHERS THEN l_err := SQLERRM;
      END;
      save_result(p_batch_id, r, l_checked, l_failed, l_flagged, (DBMS_UTILITY.GET_TIME - l_t0) * 10, l_err);

      SELECT status INTO l_status FROM result WHERE batch_id = p_batch_id AND rule_id = r.rule_id AND phase = p_phase;
      IF l_status = 'PASS' THEN l_n_pass := l_n_pass + 1;
      ELSIF l_status = 'WARN' THEN l_n_warn := l_n_warn + 1;
      ELSE
        l_n_fail := l_n_fail + 1;
        IF r.severity = 'FATAL' THEN l_n_fatal := l_n_fatal + 1; p_gate_ok := FALSE; END IF;
        etl.pkg_etl_log.warn(p_batch_id, gc_pkg, r.rule_code || ' ' || l_status || ' failed=' || l_failed || '/' || l_checked
                             || ' flagged=' || l_flagged || ' sev=' || r.severity || NVL(' ' || l_err, ''));
      END IF;
    END LOOP;
    COMMIT;
    etl.pkg_etl_log.info(p_batch_id, gc_pkg, 'phase ' || p_phase || ' done: pass=' || l_n_pass || ' warn=' || l_n_warn
                         || ' fail=' || l_n_fail || ' fatal=' || l_n_fatal || ' gate=' || CASE WHEN p_gate_ok THEN 'OPEN' ELSE 'CLOSED' END);
  END run_phase;

END pkg_dq;
/
