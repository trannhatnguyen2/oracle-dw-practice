CREATE OR REPLACE PACKAGE BODY pkg_fact_load AS

  gc_pkg CONSTANT VARCHAR2(30) := 'DWH.PKG_FACT_LOAD';

  PROCEDURE merge_fact_order(p_batch_id NUMBER) IS
    l_step NUMBER; l_rows NUMBER; l_in NUMBER; l_rej NUMBER;
  BEGIN
    l_step := etl.pkg_etl_log.start_step(p_batch_id, 'DWH.FACT_ORDER');
    SELECT COUNT(*), COUNT(CASE WHEN dq_status = 'REJECTED' THEN 1 END) INTO l_in, l_rej FROM stg.stg_orders;
    MERGE INTO fact_order f
    USING (
      SELECT o.order_id, o.order_ts,
             TO_NUMBER(TO_CHAR(o.order_ts, 'YYYYMMDD'))   AS order_date_key,
             NVL(c.customer_key, -1)  AS customer_key,
             NVL(e.employee_key, -1)  AS employee_key,
             NVL(st.store_key, -1)    AS store_key,
             NVL(pr.promotion_key, -1) AS promotion_key,
             NVL(os.status_key, -1)   AS status_key,
             o.status, o.order_total, o.shipping_fee,
             TO_NUMBER(TO_CHAR(o.updated_at, 'YYYYMMDD')) AS status_date_key
        FROM stg.stg_orders o
        LEFT JOIN dim_customer  c  ON c.customer_id  = o.customer_id  AND o.order_ts BETWEEN c.effective_from  AND c.effective_to
        LEFT JOIN dim_employee  e  ON e.employee_id  = o.employee_id  AND o.order_ts BETWEEN e.effective_from  AND e.effective_to
        LEFT JOIN dim_store     st ON st.store_id    = o.store_id     AND o.order_ts BETWEEN st.effective_from AND st.effective_to
        LEFT JOIN dim_promotion pr ON pr.promo_id    = o.promo_id     AND o.order_ts BETWEEN pr.effective_from AND pr.effective_to
        LEFT JOIN dim_order_status os ON os.status_code = o.status
       WHERE o.dq_status = 'VALID'
    ) s ON (f.order_id = s.order_id)
    WHEN MATCHED THEN UPDATE SET
         f.order_status_key   = s.status_key,
         f.cancelled_date_key = CASE WHEN s.status = 'CANCELLED' THEN s.status_date_key ELSE f.cancelled_date_key END,
         f.returned_date_key  = CASE WHEN s.status = 'RETURNED'  THEN s.status_date_key ELSE f.returned_date_key END,
         f.etl_batch_id_update = p_batch_id, f.updated_ts = SYSDATE
       WHERE f.order_status_key <> s.status_key
    WHEN NOT MATCHED THEN INSERT (order_id, order_ts, order_date_key, customer_key, employee_key, store_key, promotion_key,
         order_status_key, order_total, shipping_fee, cancelled_date_key, returned_date_key, etl_batch_id_insert)
       VALUES (s.order_id, s.order_ts, s.order_date_key, s.customer_key, s.employee_key, s.store_key, s.promotion_key,
         s.status_key, s.order_total, s.shipping_fee,
         CASE WHEN s.status = 'CANCELLED' THEN s.status_date_key END,
         CASE WHEN s.status = 'RETURNED'  THEN s.status_date_key END, p_batch_id);
    l_rows := SQL%ROWCOUNT;

    -- payment info
    MERGE INTO fact_order f
    USING (SELECT p.order_id, p.amount, NVL(pm.method_key, -1) AS method_key,
                  TO_NUMBER(TO_CHAR(p.paid_ts, 'YYYYMMDD')) AS paid_date_key
             FROM stg.stg_payment p LEFT JOIN dim_payment_method pm ON pm.method_code = p.method
            WHERE p.dq_status = 'VALID') s
    ON (f.order_id = s.order_id)
    WHEN MATCHED THEN UPDATE SET f.paid_amount = s.amount, f.payment_method_key = s.method_key,
         f.paid_date_key = s.paid_date_key, f.etl_batch_id_update = p_batch_id, f.updated_ts = SYSDATE;

    -- shipment info
    MERGE INTO fact_order f
    USING (SELECT sh.order_id,
                  TO_NUMBER(TO_CHAR(sh.shipped_ts, 'YYYYMMDD'))   AS shipped_date_key,
                  TO_NUMBER(TO_CHAR(sh.delivered_ts, 'YYYYMMDD')) AS delivered_date_key
             FROM stg.stg_shipment sh WHERE sh.dq_status = 'VALID') s
    ON (f.order_id = s.order_id)
    WHEN MATCHED THEN UPDATE SET f.shipped_date_key = s.shipped_date_key, f.delivered_date_key = s.delivered_date_key,
         f.etl_batch_id_update = p_batch_id, f.updated_ts = SYSDATE;

    etl.pkg_etl_log.end_step(l_step, 'SUCCESS', p_rows_in => l_in, p_rows_out => l_rows, p_rows_rejected => l_rej);
  EXCEPTION
    WHEN OTHERS THEN
      etl.pkg_etl_log.error(p_batch_id, gc_pkg, 'merge_fact_order failed: ' || SQLERRM);
      etl.pkg_etl_log.end_step(l_step, 'FAILED', p_message => SQLERRM);
      RAISE;
  END merge_fact_order;

  PROCEDURE insert_sales(p_batch_id NUMBER) IS
    l_step NUMBER; l_rows NUMBER; l_in NUMBER; l_rej NUMBER;
  BEGIN
    l_step := etl.pkg_etl_log.start_step(p_batch_id, 'DWH.FACT_SALES.SALE');
    SELECT COUNT(*), COUNT(CASE WHEN dq_status = 'REJECTED' THEN 1 END) INTO l_in, l_rej FROM stg.stg_order_item;
    INSERT INTO fact_sales (transaction_type, order_item_id, order_id, date_key, order_date_key, customer_key, product_key,
                            employee_key, store_key, promotion_key, quantity, gross_amount, discount_amount, net_amount,
                            cost_amount, margin_amount, etl_batch_id)
    SELECT 'SALE', i.order_item_id, i.order_id, fo.order_date_key, fo.order_date_key,
           fo.customer_key, NVL(dp.product_key, -1), fo.employee_key, fo.store_key, fo.promotion_key,
           i.quantity, i.quantity * i.unit_price, i.discount_amt,
           i.quantity * i.unit_price - i.discount_amt,
           i.quantity * NVL(dp.cost, 0),
           (i.quantity * i.unit_price - i.discount_amt) - i.quantity * NVL(dp.cost, 0),
           p_batch_id
      FROM stg.stg_order_item i
      JOIN fact_order fo ON fo.order_id = i.order_id
      LEFT JOIN dim_product dp ON dp.product_id = i.product_id AND fo.order_ts BETWEEN dp.effective_from AND dp.effective_to
     WHERE i.dq_status = 'VALID'
       AND NOT EXISTS (SELECT 1 FROM fact_sales f WHERE f.order_item_id = i.order_item_id AND f.transaction_type = 'SALE');
    l_rows := SQL%ROWCOUNT;
    etl.pkg_etl_log.end_step(l_step, 'SUCCESS', p_rows_in => l_in, p_rows_out => l_rows, p_rows_rejected => l_rej);
  EXCEPTION
    WHEN OTHERS THEN
      etl.pkg_etl_log.error(p_batch_id, gc_pkg, 'insert_sales failed: ' || SQLERRM);
      etl.pkg_etl_log.end_step(l_step, 'FAILED', p_message => SQLERRM);
      RAISE;
  END insert_sales;

  PROCEDURE insert_adjustments(p_batch_id NUMBER) IS
    l_step NUMBER; l_rows NUMBER;
  BEGIN
    l_step := etl.pkg_etl_log.start_step(p_batch_id, 'DWH.FACT_SALES.ADJUSTMENT');
    -- Design decision B: the original SALE row is never touched; cancel/return add a negative mirror row
    INSERT INTO fact_sales (transaction_type, order_item_id, order_id, date_key, order_date_key, customer_key, product_key,
                            employee_key, store_key, promotion_key, quantity, gross_amount, discount_amount, net_amount,
                            cost_amount, margin_amount, etl_batch_id)
    SELECT CASE o.status WHEN 'CANCELLED' THEN 'CANCEL' ELSE 'RETURN' END,
           s.order_item_id, s.order_id, TO_NUMBER(TO_CHAR(o.updated_at, 'YYYYMMDD')), s.order_date_key,
           s.customer_key, s.product_key, s.employee_key, s.store_key, s.promotion_key,
           -s.quantity, -s.gross_amount, -s.discount_amount, -s.net_amount, -s.cost_amount, -s.margin_amount, p_batch_id
      FROM stg.stg_orders o
      JOIN fact_sales s ON s.order_id = o.order_id AND s.transaction_type = 'SALE'
     WHERE o.dq_status = 'VALID' AND o.status IN ('CANCELLED', 'RETURNED')
       AND NOT EXISTS (SELECT 1 FROM fact_sales a
                        WHERE a.order_item_id = s.order_item_id
                          AND a.transaction_type = CASE o.status WHEN 'CANCELLED' THEN 'CANCEL' ELSE 'RETURN' END);
    l_rows := SQL%ROWCOUNT;

    UPDATE fact_order f
       SET f.item_count = (SELECT COUNT(*) FROM fact_sales s WHERE s.order_id = f.order_id AND s.transaction_type = 'SALE'),
           f.etl_batch_id_update = p_batch_id, f.updated_ts = SYSDATE
     WHERE f.order_id IN (SELECT order_id FROM stg.stg_orders WHERE dq_status = 'VALID'
                          UNION SELECT order_id FROM stg.stg_order_item WHERE dq_status = 'VALID')
       AND f.item_count <> (SELECT COUNT(*) FROM fact_sales s WHERE s.order_id = f.order_id AND s.transaction_type = 'SALE');

    etl.pkg_etl_log.end_step(l_step, 'SUCCESS', p_rows_out => l_rows);
  EXCEPTION
    WHEN OTHERS THEN
      etl.pkg_etl_log.error(p_batch_id, gc_pkg, 'insert_adjustments failed: ' || SQLERRM);
      etl.pkg_etl_log.end_step(l_step, 'FAILED', p_message => SQLERRM);
      RAISE;
  END insert_adjustments;

  PROCEDURE refresh_snapshot(p_batch_id NUMBER) IS
    l_step NUMBER; l_rows NUMBER;
  BEGIN
    l_step := etl.pkg_etl_log.start_step(p_batch_id, 'DWH.FACT_DAILY_SALES_SNAPSHOT');
    DELETE FROM fact_daily_sales_snapshot
     WHERE date_key IN (SELECT date_key FROM fact_sales WHERE etl_batch_id = p_batch_id);
    INSERT INTO fact_daily_sales_snapshot (date_key, store_key, category_name, units, gross_amount, discount_amount,
                                           net_amount, margin_amount, order_count, etl_batch_id)
    SELECT s.date_key, s.store_key, NVL(dp.category_name, 'Unknown'),
           SUM(s.quantity), SUM(s.gross_amount), SUM(s.discount_amount), SUM(s.net_amount), SUM(s.margin_amount),
           COUNT(DISTINCT CASE WHEN s.transaction_type = 'SALE' THEN s.order_id END), p_batch_id
      FROM fact_sales s
      JOIN dim_product dp ON dp.product_key = s.product_key
     WHERE s.date_key IN (SELECT date_key FROM fact_sales WHERE etl_batch_id = p_batch_id)
     GROUP BY s.date_key, s.store_key, NVL(dp.category_name, 'Unknown');
    l_rows := SQL%ROWCOUNT;
    etl.pkg_etl_log.end_step(l_step, 'SUCCESS', p_rows_out => l_rows);
  EXCEPTION
    WHEN OTHERS THEN
      etl.pkg_etl_log.error(p_batch_id, gc_pkg, 'refresh_snapshot failed: ' || SQLERRM);
      etl.pkg_etl_log.end_step(l_step, 'FAILED', p_message => SQLERRM);
      RAISE;
  END refresh_snapshot;

  PROCEDURE load_all(p_batch_id NUMBER) IS
  BEGIN
    merge_fact_order(p_batch_id);
    insert_sales(p_batch_id);
    insert_adjustments(p_batch_id);
    refresh_snapshot(p_batch_id);
  END load_all;

END pkg_fact_load;
/
