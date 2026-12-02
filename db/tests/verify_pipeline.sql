-- Integration checks for the loaded warehouse (run as SYSTEM: needs to read every schema).
-- Assumes the history replay has been executed. Prints PASS/FAIL per check and fails the script on any FAIL.
SET SERVEROUTPUT ON SIZE UNLIMITED
SET FEEDBACK OFF
DECLARE
  g_fail PLS_INTEGER := 0;
  g_pass PLS_INTEGER := 0;
  l_a NUMBER; l_b NUMBER; l_c NUMBER;
  l_as_of DATE;
  l_fs_before NUMBER; l_fo_before NUMBER; l_dim_before NUMBER;

  PROCEDURE chk(p_name VARCHAR2, p_ok BOOLEAN, p_detail VARCHAR2 DEFAULT NULL) IS
  BEGIN
    IF p_ok THEN g_pass := g_pass + 1; ELSE g_fail := g_fail + 1; END IF;
    DBMS_OUTPUT.PUT_LINE(RPAD(CASE WHEN p_ok THEN '[PASS] ' ELSE '[FAIL] ' END || p_name, 70) || NVL(p_detail, ''));
  END chk;

  FUNCTION n(p_sql VARCHAR2) RETURN NUMBER IS l NUMBER;
  BEGIN EXECUTE IMMEDIATE p_sql INTO l; RETURN NVL(l, 0); END n;

BEGIN
  DBMS_OUTPUT.PUT_LINE('=== Pipeline execution ===');
  chk('all batches SUCCESS', n('SELECT COUNT(*) FROM etl.batch_run WHERE status <> ''SUCCESS''') = 0,
      'batches=' || n('SELECT COUNT(*) FROM etl.batch_run'));
  chk('no FAILED steps', n('SELECT COUNT(*) FROM etl.step_log WHERE status = ''FAILED''') = 0);
  chk('no FATAL DQ failure ever', n('SELECT COUNT(*) FROM dq.result r JOIN dq.rule u ON u.rule_id = r.rule_id WHERE u.severity = ''FATAL'' AND r.status IN (''FAIL'',''ERROR'')') = 0);
  chk('no DQ rule execution ERROR', n('SELECT COUNT(*) FROM dq.result WHERE status = ''ERROR''') = 0);

  DBMS_OUTPUT.PUT_LINE('=== Source vs warehouse reconciliation ===');
  l_a := n('SELECT COUNT(*) FROM dwh.fact_order');
  l_b := n('SELECT COUNT(*) FROM src.orders');
  l_c := n('SELECT COUNT(DISTINCT rr.key_value) FROM dq.reject_row rr JOIN dq.rule r ON r.rule_id = rr.rule_id WHERE r.target_table = ''STG.STG_ORDERS'' AND r.action = ''FLAG''');
  chk('orders: SRC = FACT_ORDER + quarantined', l_a + l_c = l_b, 'src=' || l_b || ' fact=' || l_a || ' quarantined=' || l_c);

  l_a := n('SELECT COUNT(*) FROM dwh.fact_sales WHERE transaction_type = ''SALE''');
  l_b := n('SELECT COUNT(*) FROM src.order_item');
  l_c := n('SELECT COUNT(DISTINCT rr.key_value) FROM dq.reject_row rr JOIN dq.rule r ON r.rule_id = rr.rule_id WHERE r.target_table = ''STG.STG_ORDER_ITEM'' AND r.action = ''FLAG''');
  chk('lines: SRC = SALE rows + quarantined', l_a + l_c = l_b, 'src=' || l_b || ' sale=' || l_a || ' quarantined=' || l_c);

  l_a := n('SELECT COUNT(*) FROM dwh.fact_sales WHERE transaction_type = ''CANCEL''');
  l_b := n('SELECT COUNT(*) FROM src.order_item i JOIN src.orders o ON o.order_id = i.order_id JOIN dwh.fact_sales s ON s.order_item_id = i.order_item_id AND s.transaction_type = ''SALE'' WHERE o.status = ''CANCELLED''');
  chk('CANCEL rows = lines of cancelled orders', l_a = l_b, 'cancel_rows=' || l_a || ' expected=' || l_b);

  l_a := n('SELECT COUNT(*) FROM dwh.fact_sales WHERE transaction_type = ''RETURN''');
  l_b := n('SELECT COUNT(*) FROM src.order_item i JOIN src.orders o ON o.order_id = i.order_id JOIN dwh.fact_sales s ON s.order_item_id = i.order_item_id AND s.transaction_type = ''SALE'' WHERE o.status = ''RETURNED''');
  chk('RETURN rows = lines of returned orders', l_a = l_b, 'return_rows=' || l_a || ' expected=' || l_b);

  l_a := n('SELECT SUM(net_amount) FROM dwh.fact_sales');
  l_b := n('SELECT SUM(i.quantity * i.unit_price - i.discount_amt) FROM src.order_item i JOIN src.orders o ON o.order_id = i.order_id JOIN dwh.fact_sales s ON s.order_item_id = i.order_item_id AND s.transaction_type = ''SALE'' WHERE o.status NOT IN (''CANCELLED'',''RETURNED'')');
  chk('net revenue (ledger incl. negatives) = SRC net of cancel/return', ROUND(l_a, 2) = ROUND(l_b, 2), 'dwh=' || l_a || ' src=' || l_b);

  chk('FACT_SALES quantity/amount of ledger never negative in total per order',
      n('SELECT COUNT(*) FROM (SELECT order_id FROM dwh.fact_sales GROUP BY order_id HAVING SUM(net_amount) < 0)') = 0);

  l_a := n('SELECT SUM(net_amount) FROM dwh.fact_daily_sales_snapshot');
  l_b := n('SELECT SUM(net_amount) FROM dwh.fact_sales');
  chk('daily snapshot total = ledger total', ROUND(l_a, 2) = ROUND(l_b, 2), 'snapshot=' || l_a || ' ledger=' || l_b);

  l_a := n('SELECT SUM(net_amount) FROM mart.mv_sales_daily');
  chk('MART daily total = ledger total', ROUND(l_a, 2) = ROUND(l_b, 2), 'mart=' || l_a);

  DBMS_OUTPUT.PUT_LINE('=== Dimensions / SCD ===');
  chk('DIM_CUSTOMER has history (SCD2 versions > keys)',
      n('SELECT COUNT(*) FROM dwh.dim_customer WHERE customer_key > 0') > n('SELECT COUNT(DISTINCT customer_id) FROM dwh.dim_customer WHERE customer_key > 0'),
      'rows=' || n('SELECT COUNT(*) FROM dwh.dim_customer') || ' keys=' || n('SELECT COUNT(DISTINCT customer_id) FROM dwh.dim_customer'));
  chk('DIM_PRODUCT has history (price/category changes)',
      n('SELECT COUNT(*) FROM dwh.dim_product WHERE product_key > 0') > n('SELECT COUNT(DISTINCT product_id) FROM dwh.dim_product WHERE product_key > 0'),
      'rows=' || n('SELECT COUNT(*) FROM dwh.dim_product') || ' keys=' || n('SELECT COUNT(DISTINCT product_id) FROM dwh.dim_product'));
  chk('DIM_EMPLOYEE has history',
      n('SELECT COUNT(*) FROM dwh.dim_employee WHERE employee_key > 0') > n('SELECT COUNT(DISTINCT employee_id) FROM dwh.dim_employee WHERE employee_key > 0'),
      'rows=' || n('SELECT COUNT(*) FROM dwh.dim_employee') || ' keys=' || n('SELECT COUNT(DISTINCT employee_id) FROM dwh.dim_employee'));
  chk('DIM_STORE / DIM_PROMOTION are Type 1 (1 row per key)',
      n('SELECT COUNT(*) FROM (SELECT store_id FROM dwh.dim_store GROUP BY store_id HAVING COUNT(*) > 1)') = 0 AND
      n('SELECT COUNT(*) FROM (SELECT promo_id FROM dwh.dim_promotion GROUP BY promo_id HAVING COUNT(*) > 1)') = 0);
  chk('SCD1 overwrite reaches every version (customer email consistent)',
      n('SELECT COUNT(*) FROM (SELECT customer_id FROM dwh.dim_customer GROUP BY customer_id HAVING COUNT(DISTINCT email) > 1)') = 0);
  chk('SCD1 current value = source (customer phone)',
      n('SELECT COUNT(*) FROM dwh.dim_customer d JOIN src.customer s ON s.customer_id = d.customer_id WHERE d.is_current = ''Y'' AND NVL(d.phone,''~'') <> NVL(s.phone,''~'')') = 0);
  chk('SCD2 current value = source (customer segment)',
      n('SELECT COUNT(*) FROM dwh.dim_customer d JOIN src.customer s ON s.customer_id = d.customer_id WHERE d.is_current = ''Y'' AND NVL(d.segment,''~'') <> NVL(s.segment,''~'')') = 0);
  chk('SCD2 current value = source (product price)',
      n('SELECT COUNT(*) FROM dwh.dim_product d JOIN src.product s ON s.product_id = d.product_id WHERE d.is_current = ''Y'' AND d.list_price <> s.list_price') = 0);
  chk('exactly one current row per key (all SCD2 dims)',
      n('SELECT COUNT(*) FROM (SELECT customer_id FROM dwh.dim_customer WHERE customer_key > 0 GROUP BY customer_id HAVING SUM(CASE WHEN is_current = ''Y'' THEN 1 ELSE 0 END) <> 1)') = 0 AND
      n('SELECT COUNT(*) FROM (SELECT product_id FROM dwh.dim_product WHERE product_key > 0 GROUP BY product_id HAVING SUM(CASE WHEN is_current = ''Y'' THEN 1 ELSE 0 END) <> 1)') = 0 AND
      n('SELECT COUNT(*) FROM (SELECT employee_id FROM dwh.dim_employee WHERE employee_key > 0 GROUP BY employee_id HAVING SUM(CASE WHEN is_current = ''Y'' THEN 1 ELSE 0 END) <> 1)') = 0);

  DBMS_OUTPUT.PUT_LINE('=== Point-in-time surrogate keys ===');
  chk('fact product_key valid at order time',
      n('SELECT COUNT(*) FROM dwh.fact_sales f JOIN dwh.fact_order o ON o.order_id = f.order_id JOIN dwh.dim_product p ON p.product_key = f.product_key WHERE f.product_key > 0 AND o.order_ts NOT BETWEEN p.effective_from AND p.effective_to') = 0);
  chk('fact customer_key valid at order time',
      n('SELECT COUNT(*) FROM dwh.fact_order o JOIN dwh.dim_customer c ON c.customer_key = o.customer_key WHERE o.customer_key > 0 AND o.order_ts NOT BETWEEN c.effective_from AND c.effective_to') = 0);
  chk('price change => old facts keep the OLD product version',
      n('SELECT COUNT(*) FROM (SELECT p.product_id FROM dwh.fact_sales f JOIN dwh.dim_product p ON p.product_key = f.product_key WHERE f.transaction_type = ''SALE'' GROUP BY p.product_id HAVING COUNT(DISTINCT p.product_key) > 1)') > 0,
      'products sold under >1 version=' || n('SELECT COUNT(*) FROM (SELECT p.product_id FROM dwh.fact_sales f JOIN dwh.dim_product p ON p.product_key = f.product_key WHERE f.transaction_type = ''SALE'' GROUP BY p.product_id HAVING COUNT(DISTINCT p.product_key) > 1)'));
  chk('segment history visible in sales (customers with 2 segments over time)',
      n('SELECT COUNT(*) FROM (SELECT c.customer_id FROM dwh.fact_sales f JOIN dwh.dim_customer c ON c.customer_key = f.customer_key GROUP BY c.customer_id HAVING COUNT(DISTINCT c.segment) > 1)') > 0);
  chk('no unknown-member keys in facts',
      n('SELECT COUNT(*) FROM dwh.fact_sales WHERE customer_key = -1 OR product_key = -1 OR employee_key = -1 OR store_key = -1') = 0);

  DBMS_OUTPUT.PUT_LINE('=== Volume (5.000-10.000 orders / month) ===');
  FOR m IN (SELECT TO_CHAR(order_ts, 'YYYY-MM') AS ym, COUNT(*) AS c FROM src.orders GROUP BY TO_CHAR(order_ts, 'YYYY-MM') ORDER BY 1) LOOP
    IF TO_NUMBER(SUBSTR(m.ym, 6, 2)) BETWEEN 1 AND 12 AND m.ym < '2026-01' THEN
      chk('orders in ' || m.ym || ' within 5.000..10.000', m.c BETWEEN 5000 AND 10000, TO_CHAR(m.c));
    END IF;
  END LOOP;

  DBMS_OUTPUT.PUT_LINE('=== Data quality framework actually caught the dirty data ===');
  chk('dirty order lines were quarantined', n('SELECT COUNT(*) FROM dq.result r JOIN dq.rule u ON u.rule_id = r.rule_id WHERE u.rule_code LIKE ''STG_ITEM_%'' AND r.rows_flagged > 0') > 0);
  chk('dirty customers were reported', n('SELECT COUNT(*) FROM dq.result r JOIN dq.rule u ON u.rule_id = r.rule_id WHERE u.rule_code LIKE ''STG_CUST_EMAIL%'' AND r.rows_failed > 0') > 0);
  chk('no quarantined row reached the fact',
      n('SELECT COUNT(*) FROM dwh.fact_sales f JOIN dq.reject_row rr ON TO_CHAR(f.order_item_id) = rr.key_value JOIN dq.rule r ON r.rule_id = rr.rule_id AND r.target_table = ''STG.STG_ORDER_ITEM'' AND r.action = ''FLAG'' WHERE f.transaction_type = ''SALE''') = 0);

  DBMS_OUTPUT.PUT_LINE('=== Idempotency: FULL re-run over the same window changes nothing ===');
  SELECT MAX(as_of_ts) INTO l_as_of FROM etl.batch_run;
  l_fs_before  := n('SELECT COUNT(*) FROM dwh.fact_sales');
  l_fo_before  := n('SELECT SUM(order_status_key) + COUNT(*) FROM dwh.fact_order');
  l_dim_before := n('SELECT (SELECT COUNT(*) FROM dwh.dim_customer) + (SELECT COUNT(*) FROM dwh.dim_product) + (SELECT COUNT(*) FROM dwh.dim_employee)');
  EXECUTE IMMEDIATE 'BEGIN etl.pkg_etl_orchestrator.run(p_as_of => :1, p_mode => ''FULL'', p_refresh_mart => FALSE); END;' USING l_as_of;
  chk('FACT_SALES row count unchanged', n('SELECT COUNT(*) FROM dwh.fact_sales') = l_fs_before);
  chk('FACT_ORDER unchanged', n('SELECT SUM(order_status_key) + COUNT(*) FROM dwh.fact_order') = l_fo_before);
  chk('dimension versions unchanged', n('SELECT (SELECT COUNT(*) FROM dwh.dim_customer) + (SELECT COUNT(*) FROM dwh.dim_product) + (SELECT COUNT(*) FROM dwh.dim_employee)') = l_dim_before);

  DBMS_OUTPUT.PUT_LINE('------------------------------------------------------------');
  DBMS_OUTPUT.PUT_LINE('passed=' || g_pass || ' failed=' || g_fail);
  IF g_fail > 0 THEN RAISE_APPLICATION_ERROR(-20999, g_fail || ' verification check(s) failed'); END IF;
END;
/
