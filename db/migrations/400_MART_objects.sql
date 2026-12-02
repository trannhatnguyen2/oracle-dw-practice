-- Reporting layer. Materialized views are refreshed on demand by pkg_mart.
CREATE MATERIALIZED VIEW mv_sales_daily
  BUILD IMMEDIATE REFRESH COMPLETE ON DEMAND AS
SELECT d.full_date, d.year_month, d.day_name, d.is_weekend,
       SUM(f.units)         AS units,
       SUM(f.gross_amount)  AS gross_amount,
       SUM(f.discount_amount) AS discount_amount,
       SUM(f.net_amount)    AS net_amount,
       SUM(f.margin_amount) AS margin_amount,
       SUM(f.order_count)   AS order_count
  FROM dwh.fact_daily_sales_snapshot f
  JOIN dwh.dim_date d ON d.date_key = f.date_key
 GROUP BY d.full_date, d.year_month, d.day_name, d.is_weekend;

CREATE MATERIALIZED VIEW mv_sales_monthly_category
  BUILD IMMEDIATE REFRESH COMPLETE ON DEMAND AS
SELECT d.year_month, f.category_name, s.channel,
       SUM(f.units) AS units, SUM(f.net_amount) AS net_amount, SUM(f.margin_amount) AS margin_amount
  FROM dwh.fact_daily_sales_snapshot f
  JOIN dwh.dim_date  d ON d.date_key  = f.date_key
  JOIN dwh.dim_store s ON s.store_key = f.store_key
 GROUP BY d.year_month, f.category_name, s.channel;

CREATE MATERIALIZED VIEW mv_customer_cohort
  BUILD IMMEDIATE REFRESH COMPLETE ON DEMAND AS
WITH sales AS (
  SELECT c.customer_id, d.year_num * 12 + d.month_num AS month_idx, d.year_month, f.net_amount
    FROM dwh.fact_sales f
    JOIN dwh.dim_customer c ON c.customer_key = f.customer_key
    JOIN dwh.dim_date     d ON d.date_key     = f.date_key
   WHERE c.customer_key > 0
), first_m AS (
  SELECT customer_id, MIN(month_idx) AS first_idx,
         MIN(year_month) KEEP (DENSE_RANK FIRST ORDER BY month_idx) AS first_month
    FROM sales GROUP BY customer_id
)
SELECT fm.first_idx AS cohort_idx,
       fm.first_month AS cohort_month,
       s.month_idx - fm.first_idx AS months_since_first,
       COUNT(DISTINCT s.customer_id) AS active_customers,
       SUM(s.net_amount) AS net_amount
  FROM sales s JOIN first_m fm ON fm.customer_id = s.customer_id
 GROUP BY fm.first_idx, fm.first_month, s.month_idx - fm.first_idx;

-- Segment AS OF the sale (point-in-time SCD2 attribute carried by the fact's customer_key)
CREATE OR REPLACE VIEW v_sales_by_segment_monthly AS
SELECT d.year_month, c.segment, SUM(f.net_amount) AS net_amount, SUM(f.quantity) AS units
  FROM dwh.fact_sales f
  JOIN dwh.dim_customer c ON c.customer_key = f.customer_key
  JOIN dwh.dim_date     d ON d.date_key     = f.date_key
 GROUP BY d.year_month, c.segment;

CREATE OR REPLACE VIEW v_top_products_monthly AS
SELECT * FROM (
  SELECT d.year_month, p.product_id, MAX(p.product_name) AS product_name, MAX(p.category_name) AS category_name,
         SUM(f.quantity) AS units, SUM(f.net_amount) AS net_amount,
         RANK() OVER (PARTITION BY d.year_month ORDER BY SUM(f.net_amount) DESC) AS rnk
    FROM dwh.fact_sales f
    JOIN dwh.dim_product p ON p.product_key = f.product_key
    JOIN dwh.dim_date    d ON d.date_key    = f.date_key
   GROUP BY d.year_month, p.product_id
) WHERE rnk <= 10;

CREATE OR REPLACE VIEW v_order_fulfillment AS
SELECT d.year_month,
       COUNT(*) AS orders,
       ROUND(AVG(ds.full_date - d.full_date), 2) AS avg_days_to_ship,
       ROUND(AVG(dd.full_date - d.full_date), 2) AS avg_days_to_deliver,
       SUM(CASE WHEN o.cancelled_date_key IS NOT NULL THEN 1 ELSE 0 END) AS cancelled,
       SUM(CASE WHEN o.returned_date_key  IS NOT NULL THEN 1 ELSE 0 END) AS returned
  FROM dwh.fact_order o
  JOIN dwh.dim_date d  ON d.date_key  = o.order_date_key
  LEFT JOIN dwh.dim_date ds ON ds.date_key = o.shipped_date_key
  LEFT JOIN dwh.dim_date dd ON dd.date_key = o.delivered_date_key
 GROUP BY d.year_month;
