-- Conformed dimension feeds: one row per business key, only rows that passed DQ.
-- Column order is irrelevant; pkg_scd matches by name (see ETL.SCD_CONFIG).
CREATE OR REPLACE VIEW v_dim_customer AS
SELECT c.customer_id, c.first_name, c.last_name, c.email, c.phone, c.birth_date, c.gender,
       c.segment,
       CASE WHEN c.is_deleted = 1 THEN 'DELETED' ELSE c.status END AS status,
       c.address_line, c.postal_code, r.city, r.state_name, r.country,
       c.updated_at AS effective_from_src
  FROM stg_customer c
  LEFT JOIN stg_region r ON r.region_id = c.region_id
 WHERE c.dq_status = 'VALID';

CREATE OR REPLACE VIEW v_dim_product AS
SELECT p.product_id, p.sku, p.product_name, p.description, p.cost,
       CASE WHEN p.is_deleted = 1 THEN 'DELETED' ELSE p.status END AS status,
       c.category_name, pc.category_name AS parent_category_name, p.list_price,
       s.supplier_name,
       p.updated_at AS effective_from_src
  FROM stg_product p
  LEFT JOIN stg_product_category c  ON c.category_id = p.category_id
  LEFT JOIN stg_product_category pc ON pc.category_id = c.parent_category_id
  LEFT JOIN stg_supplier s          ON s.supplier_id = p.supplier_id
 WHERE p.dq_status = 'VALID';

CREATE OR REPLACE VIEW v_dim_employee AS
SELECT e.employee_id, e.employee_name, e.hire_date, e.title, e.store_id, e.manager_id,
       e.updated_at AS effective_from_src
  FROM stg_employee e
 WHERE e.dq_status = 'VALID';

CREATE OR REPLACE VIEW v_dim_store AS
SELECT s.store_id, s.store_name, s.channel, r.city, r.state_name, r.country,
       s.updated_at AS effective_from_src
  FROM stg_store s
  LEFT JOIN stg_region r ON r.region_id = s.region_id
 WHERE s.dq_status = 'VALID';

CREATE OR REPLACE VIEW v_dim_promotion AS
SELECT p.promo_id, p.promo_name, p.discount_pct, p.start_date, p.end_date,
       p.updated_at AS effective_from_src
  FROM stg_promotion p
 WHERE p.dq_status = 'VALID';
