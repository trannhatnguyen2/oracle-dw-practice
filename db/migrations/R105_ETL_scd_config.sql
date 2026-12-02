-- Metadata that drives pkg_scd (repeatable)
DECLARE
  PROCEDURE c(p_dim VARCHAR2, p_view VARCHAR2, p_bk VARCHAR2, p_scd1 VARCHAR2, p_scd2 VARCHAR2, p_order NUMBER) IS
  BEGIN
    MERGE INTO scd_config d USING (SELECT p_dim AS dim_name FROM dual) s ON (d.dim_name = s.dim_name)
    WHEN MATCHED THEN UPDATE SET source_view = p_view, bk_column = p_bk, scd1_columns = p_scd1, scd2_columns = p_scd2, load_order = p_order
    WHEN NOT MATCHED THEN INSERT (dim_name, source_view, bk_column, scd1_columns, scd2_columns, load_order)
         VALUES (p_dim, p_view, p_bk, p_scd1, p_scd2, p_order);
  END;
BEGIN
  c('DIM_STORE',     'STG.V_DIM_STORE',     'store_id',    'store_name,channel,city,state_name,country', NULL, 10);
  c('DIM_PROMOTION', 'STG.V_DIM_PROMOTION', 'promo_id',    'promo_name,discount_pct,start_date,end_date', NULL, 20);
  c('DIM_EMPLOYEE',  'STG.V_DIM_EMPLOYEE',  'employee_id', 'employee_name,hire_date', 'title,store_id,manager_id', 30);
  c('DIM_PRODUCT',   'STG.V_DIM_PRODUCT',   'product_id',  'sku,product_name,description,cost,status',
                     'category_name,parent_category_name,list_price,supplier_name', 40);
  c('DIM_CUSTOMER',  'STG.V_DIM_CUSTOMER',  'customer_id', 'first_name,last_name,email,phone,birth_date,gender',
                     'segment,status,address_line,postal_code,city,state_name,country', 50);
  COMMIT;
END;
/
