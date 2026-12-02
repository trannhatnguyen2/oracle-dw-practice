-- DQ rule catalogue (repeatable: re-applied whenever this file changes; MERGE keeps rule_id and history)
DECLARE
  PROCEDURE r(p_code VARCHAR2, p_phase VARCHAR2, p_layer VARCHAR2, p_dim VARCHAR2, p_kind VARCHAR2,
              p_target VARCHAR2, p_key VARCHAR2, p_pred VARCHAR2, p_metric VARCHAR2,
              p_action VARCHAR2, p_sev VARCHAR2, p_thr NUMBER, p_desc VARCHAR2) IS
  BEGIN
    MERGE INTO rule d USING (SELECT p_code AS rule_code FROM dual) s ON (d.rule_code = s.rule_code)
    WHEN MATCHED THEN UPDATE SET phase = p_phase, layer = p_layer, dimension = p_dim, rule_kind = p_kind,
         target_table = p_target, key_column = p_key, predicate = p_pred, metric_sql = p_metric,
         action = p_action, severity = p_sev, threshold_pct = p_thr, description = p_desc
    WHEN NOT MATCHED THEN INSERT (rule_code, phase, layer, dimension, rule_kind, target_table, key_column, predicate,
         metric_sql, action, severity, threshold_pct, description)
         VALUES (p_code, p_phase, p_layer, p_dim, p_kind, p_target, p_key, p_pred, p_metric, p_action, p_sev, p_thr, p_desc);
  END r;

  FUNCTION recon_sql(p_table VARCHAR2, p_full BOOLEAN) RETURN VARCHAR2 IS
  BEGIN
    RETURN 'SELECT 1, CASE WHEN (SELECT COUNT(*) FROM src.' || p_table || ' s WHERE s.updated_at <= {AS_OF}'
        || CASE WHEN p_full THEN '' ELSE ' AND (''{MODE}'' = ''FULL'' OR s.updated_at > NVL((SELECT w.last_value FROM etl.watermark w WHERE w.table_name = '''
           || p_table || '''), DATE ''1900-01-01''))' END
        || ') = (SELECT COUNT(*) FROM stg.stg_' || p_table || ') THEN 0 ELSE 1 END FROM dual';
  END recon_sql;
BEGIN
  ---------------------------------------------------------------- PRE : STG row-level
  r('STG_CUST_EMAIL_NULL','PRE','STG','COMPLETENESS','PREDICATE','STG.STG_CUSTOMER','customer_id',
    q'~t.email IS NULL~',NULL,'REPORT','WARN',0,'Customer email is missing');
  r('STG_CUST_EMAIL_FORMAT','PRE','STG','VALIDITY','PREDICATE','STG.STG_CUSTOMER','customer_id',
    q'~t.email IS NOT NULL AND NOT REGEXP_LIKE(t.email, '^[^@ ]+@[^@ ]+\.[^@ ]+$')~',NULL,'REPORT','WARN',0,'Customer email is malformed');
  r('STG_CUST_EMAIL_DUP','PRE','STG','UNIQUENESS','PREDICATE','STG.STG_CUSTOMER','customer_id',
    q'~t.email IN (SELECT email FROM stg.stg_customer WHERE email IS NOT NULL GROUP BY email HAVING COUNT(*) > 1) OR EXISTS (SELECT 1 FROM dwh.dim_customer d WHERE d.email = t.email AND d.is_current = 'Y' AND d.customer_id <> t.customer_id)~',
    NULL,'REPORT','WARN',0,'Email already used by another customer');
  r('STG_CUST_SEGMENT_DOMAIN','PRE','STG','VALIDITY','PREDICATE','STG.STG_CUSTOMER','customer_id',
    q'~t.segment IS NULL OR t.segment NOT IN ('RETAIL','CORP','VIP')~',NULL,'REPORT','WARN',0,'Unknown customer segment');
  r('STG_CUST_BIRTHDATE','PRE','STG','VALIDITY','PREDICATE','STG.STG_CUSTOMER','customer_id',
    q'~t.birth_date > {AS_OF} OR t.birth_date < DATE '1900-01-01'~',NULL,'REPORT','WARN',0,'Implausible birth date');
  r('STG_PROD_PRICE','PRE','STG','VALIDITY','PREDICATE','STG.STG_PRODUCT','product_id',
    q'~t.list_price IS NULL OR t.list_price <= 0~',NULL,'REPORT','ERROR',0,'Product list price must be positive');
  r('STG_PROD_COST_VS_PRICE','PRE','STG','CONSISTENCY','PREDICATE','STG.STG_PRODUCT','product_id',
    q'~t.cost > t.list_price~',NULL,'REPORT','WARN',0,'Cost above list price');
  r('STG_PROD_CATEGORY_REF','PRE','STG','REFERENTIAL','PREDICATE','STG.STG_PRODUCT','product_id',
    q'~NOT EXISTS (SELECT 1 FROM stg.stg_product_category c WHERE c.category_id = t.category_id)~',NULL,'REPORT','ERROR',0,'Product category not found');
  r('STG_ORD_FUTURE_TS','PRE','STG','VALIDITY','PREDICATE','STG.STG_ORDERS','order_id',
    q'~t.order_ts > {AS_OF}~',NULL,'FLAG','ERROR',0,'Order timestamp in the future (quarantined)');
  r('STG_ORD_TOTAL_NEG','PRE','STG','VALIDITY','PREDICATE','STG.STG_ORDERS','order_id',
    q'~t.order_total IS NULL OR t.order_total < 0~',NULL,'FLAG','ERROR',0,'Order total null or negative (quarantined)');
  r('STG_ORD_STATUS_DOMAIN','PRE','STG','VALIDITY','PREDICATE','STG.STG_ORDERS','order_id',
    q'~t.status NOT IN ('NEW','PAID','SHIPPED','DELIVERED','CANCELLED','RETURNED')~',NULL,'FLAG','ERROR',0,'Unknown order status (quarantined)');
  r('STG_ORD_CUSTOMER_REF','PRE','STG','REFERENTIAL','PREDICATE','STG.STG_ORDERS','order_id',
    q'~NOT EXISTS (SELECT 1 FROM stg.stg_customer c WHERE c.customer_id = t.customer_id) AND NOT EXISTS (SELECT 1 FROM dwh.dim_customer d WHERE d.customer_id = t.customer_id)~',
    NULL,'FLAG','ERROR',0,'Order references unknown customer (quarantined)');
  r('STG_ORD_NO_ITEMS','PRE','STG','CONSISTENCY','PREDICATE','STG.STG_ORDERS','order_id',
    q'~NOT EXISTS (SELECT 1 FROM stg.stg_order_item i WHERE i.order_id = t.order_id) AND NOT EXISTS (SELECT 1 FROM dwh.fact_order f WHERE f.order_id = t.order_id)~',
    NULL,'REPORT','WARN',0,'Order without any line');
  r('STG_ORD_TOTAL_MISMATCH','PRE','STG','CONSISTENCY','PREDICATE','STG.STG_ORDERS','order_id',
    q'~EXISTS (SELECT 1 FROM stg.stg_order_item i WHERE i.order_id = t.order_id) AND ABS(t.order_total - (SELECT SUM(i.quantity * i.unit_price - i.discount_amt) FROM stg.stg_order_item i WHERE i.order_id = t.order_id)) > 0.01~',
    NULL,'REPORT','WARN',0,'order_total <> sum of lines');
  r('STG_ITEM_QTY_RANGE','PRE','STG','VALIDITY','PREDICATE','STG.STG_ORDER_ITEM','order_item_id',
    q'~t.quantity IS NULL OR t.quantity < 1 OR t.quantity > 1000~',NULL,'FLAG','ERROR',0,'Quantity outside 1..1000 (quarantined)');
  r('STG_ITEM_PRICE_POSITIVE','PRE','STG','VALIDITY','PREDICATE','STG.STG_ORDER_ITEM','order_item_id',
    q'~t.unit_price IS NULL OR t.unit_price <= 0~',NULL,'FLAG','ERROR',0,'Unit price not positive (quarantined)');
  r('STG_ITEM_DISCOUNT_RANGE','PRE','STG','VALIDITY','PREDICATE','STG.STG_ORDER_ITEM','order_item_id',
    q'~t.discount_amt < 0 OR t.discount_amt > t.quantity * t.unit_price~',NULL,'FLAG','ERROR',0,'Discount negative or above gross (quarantined)');
  r('STG_ITEM_PRODUCT_REF','PRE','STG','REFERENTIAL','PREDICATE','STG.STG_ORDER_ITEM','order_item_id',
    q'~NOT EXISTS (SELECT 1 FROM stg.stg_product p WHERE p.product_id = t.product_id) AND NOT EXISTS (SELECT 1 FROM dwh.dim_product d WHERE d.product_id = t.product_id AND d.product_key > 0)~',
    NULL,'FLAG','ERROR',0,'Line references unknown product (quarantined)');
  r('STG_ITEM_ORDER_REF','PRE','STG','REFERENTIAL','PREDICATE','STG.STG_ORDER_ITEM','order_item_id',
    q'~NOT EXISTS (SELECT 1 FROM stg.stg_orders o WHERE o.order_id = t.order_id AND o.dq_status = 'VALID') AND NOT EXISTS (SELECT 1 FROM dwh.fact_order f WHERE f.order_id = t.order_id)~',
    NULL,'FLAG','ERROR',0,'Line belongs to a missing/quarantined order (quarantined)');
  r('STG_ITEM_DUP','PRE','STG','UNIQUENESS','PREDICATE','STG.STG_ORDER_ITEM','order_item_id',
    q'~t.order_item_id IN (SELECT order_item_id FROM stg.stg_order_item GROUP BY order_item_id HAVING COUNT(*) > 1)~',NULL,'REPORT','ERROR',0,'Duplicate order_item_id in staging');
  r('STG_PAY_AMOUNT','PRE','STG','VALIDITY','PREDICATE','STG.STG_PAYMENT','payment_id',
    q'~t.amount IS NULL OR t.amount < 0~',NULL,'REPORT','WARN',0,'Payment amount null or negative');
  r('STG_PAY_METHOD_DOMAIN','PRE','STG','VALIDITY','PREDICATE','STG.STG_PAYMENT','payment_id',
    q'~t.method NOT IN ('CARD','CASH','WALLET','BANK')~',NULL,'REPORT','WARN',0,'Unknown payment method');
  r('STG_SHIP_DATES','PRE','STG','CONSISTENCY','PREDICATE','STG.STG_SHIPMENT','shipment_id',
    q'~t.delivered_ts < t.shipped_ts~',NULL,'REPORT','WARN',0,'Delivered before shipped');

  ---------------------------------------------------------------- PRE : reconciliation / volume / freshness
  FOR t IN (SELECT column_value AS tn, CASE WHEN column_value IN ('REGION','PRODUCT_CATEGORY','SUPPLIER') THEN 1 ELSE 0 END AS is_full
              FROM TABLE(sys.odcivarchar2list('REGION','PRODUCT_CATEGORY','SUPPLIER','STORE','EMPLOYEE','PROMOTION',
                         'CUSTOMER','PRODUCT','ORDERS','ORDER_ITEM','PAYMENT','SHIPMENT'))) LOOP
    r('RECON_SRC_STG_' || t.tn,'PRE','STG','RECONCILIATION','METRIC',NULL,NULL,NULL,
      recon_sql(t.tn, t.is_full = 1),'REPORT','FATAL',0,'Row count SRC extract window = STG for ' || t.tn);
  END LOOP;
  r('FRESHNESS_SRC_ORDERS','PRE','SRC','FRESHNESS','METRIC',NULL,NULL,NULL,
    q'~SELECT 1, CASE WHEN (SELECT MAX(updated_at) FROM src.orders WHERE updated_at <= {AS_OF}) < {AS_OF} - 3 THEN 1 ELSE 0 END FROM dual~',
    'REPORT','WARN',0,'No order activity in the last 3 days');
  r('VOLUME_ORDERS_ANOMALY','PRE','STG','VOLUME','METRIC',NULL,NULL,NULL,
    q'~SELECT 1, CASE WHEN days < 3 OR avg7 = 0 THEN 0 WHEN todays < 0.4 * avg7 OR todays > 2.5 * avg7 THEN 1 ELSE 0 END FROM (SELECT (SELECT COUNT(*) FROM stg.stg_orders WHERE TRUNC(order_ts) = TRUNC({AS_OF})) AS todays, (SELECT COUNT(*) / GREATEST(COUNT(DISTINCT TRUNC(order_ts)), 1) FROM dwh.fact_order WHERE order_ts >= TRUNC({AS_OF}) - 7 AND order_ts < TRUNC({AS_OF})) AS avg7, (SELECT COUNT(DISTINCT TRUNC(order_ts)) FROM dwh.fact_order WHERE order_ts >= TRUNC({AS_OF}) - 7 AND order_ts < TRUNC({AS_OF})) AS days FROM dual)~',
    'REPORT','WARN',0,'Today''s order volume deviates strongly from the 7-day average');
  r('REJECT_RATIO_ORDERS','PRE','STG','VALIDITY','METRIC',NULL,NULL,NULL,
    q'~SELECT COUNT(*), COUNT(CASE WHEN dq_status = 'REJECTED' THEN 1 END) FROM stg.stg_orders~','REPORT','FATAL',5,'More than 5% of orders quarantined');
  r('REJECT_RATIO_ITEMS','PRE','STG','VALIDITY','METRIC',NULL,NULL,NULL,
    q'~SELECT COUNT(*), COUNT(CASE WHEN dq_status = 'REJECTED' THEN 1 END) FROM stg.stg_order_item~','REPORT','FATAL',5,'More than 5% of order lines quarantined');

  ---------------------------------------------------------------- POST : DWH
  r('DWH_RECON_ORDERS','POST','DWH','RECONCILIATION','METRIC',NULL,NULL,NULL,
    q'~SELECT COUNT(*), COUNT(CASE WHEN f.order_id IS NULL THEN 1 END) FROM stg.stg_orders o LEFT JOIN dwh.fact_order f ON f.order_id = o.order_id WHERE o.dq_status = 'VALID'~',
    'REPORT','FATAL',0,'Every valid STG order exists in FACT_ORDER');
  r('DWH_RECON_ITEMS','POST','DWH','RECONCILIATION','METRIC',NULL,NULL,NULL,
    q'~SELECT COUNT(*), COUNT(CASE WHEN f.order_item_id IS NULL THEN 1 END) FROM stg.stg_order_item i LEFT JOIN dwh.fact_sales f ON f.order_item_id = i.order_item_id AND f.transaction_type = 'SALE' WHERE i.dq_status = 'VALID'~',
    'REPORT','FATAL',0,'Every valid STG order line exists as SALE in FACT_SALES');
  r('DWH_RECON_AMOUNT','POST','DWH','RECONCILIATION','METRIC',NULL,NULL,NULL,
    q'~SELECT 1, CASE WHEN a = b THEN 0 ELSE 1 END FROM (SELECT (SELECT NVL(SUM(i.quantity * i.unit_price - i.discount_amt), 0) FROM stg.stg_order_item i WHERE i.dq_status = 'VALID') AS a, (SELECT NVL(SUM(f.net_amount), 0) FROM dwh.fact_sales f WHERE f.transaction_type = 'SALE' AND f.order_item_id IN (SELECT order_item_id FROM stg.stg_order_item WHERE dq_status = 'VALID')) AS b FROM dual)~',
    'REPORT','FATAL',0,'Sum(net) STG lines = sum(net_amount) loaded');
  r('DWH_FACT_UNKNOWN_CUSTOMER','POST','DWH','REFERENTIAL','PREDICATE','DWH.FACT_SALES','sales_key',
    q'~t.etl_batch_id = {BATCH_ID} AND t.customer_key = -1~',NULL,'REPORT','WARN',1,'Unknown-member rate for customer in this batch');
  r('DWH_FACT_UNKNOWN_PRODUCT','POST','DWH','REFERENTIAL','PREDICATE','DWH.FACT_SALES','sales_key',
    q'~t.etl_batch_id = {BATCH_ID} AND t.product_key = -1~',NULL,'REPORT','WARN',1,'Unknown-member rate for product in this batch');
  r('DWH_FACT_GRAIN','POST','DWH','UNIQUENESS','METRIC',NULL,NULL,NULL,
    q'~SELECT COUNT(*), COUNT(*) - COUNT(DISTINCT f.order_item_id || '|' || f.transaction_type) FROM dwh.fact_sales f WHERE f.etl_batch_id = {BATCH_ID}~',
    'REPORT','FATAL',0,'No duplicate grain (order_item_id, transaction_type)');
  r('DWH_FACT_SIGN','POST','DWH','CONSISTENCY','PREDICATE','DWH.FACT_SALES','sales_key',
    q'~t.etl_batch_id = {BATCH_ID} AND ((t.transaction_type = 'SALE' AND (t.quantity <= 0 OR t.net_amount < 0)) OR (t.transaction_type <> 'SALE' AND (t.quantity >= 0 OR t.net_amount > 0)))~',
    NULL,'REPORT','ERROR',0,'SALE rows positive, CANCEL/RETURN rows negative');
  r('DWH_FACT_MARGIN','POST','DWH','CONSISTENCY','PREDICATE','DWH.FACT_SALES','sales_key',
    q'~t.etl_batch_id = {BATCH_ID} AND t.margin_amount <> t.net_amount - t.cost_amount~',NULL,'REPORT','ERROR',0,'margin = net - cost');
  r('DWH_SNAPSHOT_RECON','POST','DWH','RECONCILIATION','METRIC',NULL,NULL,NULL,
    q'~SELECT 1, CASE WHEN a = b THEN 0 ELSE 1 END FROM (SELECT (SELECT NVL(SUM(net_amount), 0) FROM dwh.fact_daily_sales_snapshot WHERE date_key IN (SELECT date_key FROM dwh.fact_sales WHERE etl_batch_id = {BATCH_ID})) AS a, (SELECT NVL(SUM(net_amount), 0) FROM dwh.fact_sales WHERE date_key IN (SELECT date_key FROM dwh.fact_sales WHERE etl_batch_id = {BATCH_ID})) AS b FROM dual)~',
    'REPORT','ERROR',0,'Daily snapshot equals ledger for touched dates');

  FOR d IN (SELECT 'CUSTOMER' AS n, 'customer_id' AS bk, 'customer_key' AS sk FROM dual UNION ALL
            SELECT 'PRODUCT', 'product_id', 'product_key' FROM dual UNION ALL
            SELECT 'EMPLOYEE', 'employee_id', 'employee_key' FROM dual) LOOP
    r('SCD_' || d.n || '_ONE_CURRENT','POST','DWH','SCD','METRIC',NULL,NULL,NULL,
      'SELECT COUNT(*), COUNT(CASE WHEN cur <> 1 THEN 1 END) FROM (SELECT ' || d.bk || ', SUM(CASE WHEN is_current = ''Y'' THEN 1 ELSE 0 END) AS cur FROM dwh.dim_' || d.n || ' WHERE ' || d.sk || ' > 0 GROUP BY ' || d.bk || ')',
      'REPORT','FATAL',0,'Exactly one current row per business key in DIM_' || d.n);
    r('SCD_' || d.n || '_NO_GAP_OVERLAP','POST','DWH','SCD','METRIC',NULL,NULL,NULL,
      'SELECT COUNT(*), COUNT(CASE WHEN nxt IS NOT NULL AND ROUND((nxt - effective_to) * 86400) <> 1 THEN 1 END) FROM (SELECT effective_to, LEAD(effective_from) OVER (PARTITION BY ' || d.bk || ' ORDER BY effective_from) AS nxt FROM dwh.dim_' || d.n || ' WHERE ' || d.sk || ' > 0)',
      'REPORT','FATAL',0,'No gap/overlap between versions of DIM_' || d.n);
    r('SCD_' || d.n || '_DATE_ORDER','POST','DWH','SCD','PREDICATE','DWH.DIM_' || d.n, d.sk,
      't.' || d.sk || ' > 0 AND (t.effective_from >= t.effective_to OR (t.is_current = ''Y'' AND t.effective_to <> DATE ''9999-12-31'') OR (t.is_current = ''N'' AND t.effective_to = DATE ''9999-12-31''))',
      NULL,'REPORT','ERROR',0,'effective_from < effective_to and open-ended current row in DIM_' || d.n);
    r('SCD_' || d.n || '_VERSION_SEQ','POST','DWH','SCD','METRIC',NULL,NULL,NULL,
      'SELECT COUNT(*), COUNT(CASE WHEN version_no <> rn THEN 1 END) FROM (SELECT version_no, ROW_NUMBER() OVER (PARTITION BY ' || d.bk || ' ORDER BY effective_from) AS rn FROM dwh.dim_' || d.n || ' WHERE ' || d.sk || ' > 0)',
      'REPORT','ERROR',0,'version_no is contiguous in DIM_' || d.n);
  END LOOP;

  ---------------------------------------------------------------- POST : MART (run after refresh)
  r('MART_DAILY_RECON','POST','MART','RECONCILIATION','METRIC',NULL,NULL,NULL,
    q'~SELECT 1, CASE WHEN (SELECT NVL(SUM(net_amount), 0) FROM mart.mv_sales_daily) = (SELECT NVL(SUM(net_amount), 0) FROM dwh.fact_sales) THEN 0 ELSE 1 END FROM dual~',
    'REPORT','ERROR',0,'MV_SALES_DAILY total = FACT_SALES total');
  COMMIT;
END;
/
