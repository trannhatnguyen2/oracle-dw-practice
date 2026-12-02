-- Staging = structural copy of each source table + load metadata.
-- No PK/unique constraints on purpose: staging must be able to hold dirty/duplicate rows.
BEGIN
  FOR t IN (SELECT column_value AS tn FROM TABLE(sys.odcivarchar2list(
              'REGION','PRODUCT_CATEGORY','SUPPLIER','STORE','EMPLOYEE','PROMOTION',
              'CUSTOMER','PRODUCT','ORDERS','ORDER_ITEM','PAYMENT','SHIPMENT'))) LOOP
    EXECUTE IMMEDIATE 'CREATE TABLE stg_' || t.tn || ' AS SELECT * FROM src.' || t.tn || ' WHERE 1 = 0';
    EXECUTE IMMEDIATE 'ALTER TABLE stg_' || t.tn || ' ADD (stg_batch_id NUMBER, stg_load_ts DATE, '
                   || 'dq_status VARCHAR2(10) DEFAULT ''VALID'' NOT NULL)';
  END LOOP;
END;
/
CREATE INDEX ix_stg_orders_id       ON stg_orders (order_id);
CREATE INDEX ix_stg_item_order      ON stg_order_item (order_id);
CREATE INDEX ix_stg_item_id         ON stg_order_item (order_item_id);
CREATE INDEX ix_stg_item_product    ON stg_order_item (product_id);
CREATE INDEX ix_stg_payment_order   ON stg_payment (order_id);
CREATE INDEX ix_stg_shipment_order  ON stg_shipment (order_id);
CREATE INDEX ix_stg_customer_id     ON stg_customer (customer_id);
CREATE INDEX ix_stg_product_id      ON stg_product (product_id);
