CREATE OR REPLACE PACKAGE pkg_data_gen AS
  -- Deterministic Sales data generator (seeded DBMS_RANDOM). Time is simulated through pkg_clock so that
  -- created_at/updated_at look like real history.
  --   init_master      : reference data + initial customers/products (run once on an empty SRC)
  --   simulate_day     : one business day of changes + orders + order lifecycle transitions
  --   inject_dirty_data: corrupt a fraction of rows created on a day (for the DQ demo)
  PROCEDURE init_master(p_seed NUMBER DEFAULT 42, p_start_date DATE DEFAULT DATE '2025-01-01',
                        p_customers PLS_INTEGER DEFAULT 1000, p_products PLS_INTEGER DEFAULT 400);
  PROCEDURE simulate_day(p_date DATE, p_seed NUMBER DEFAULT 42);
  PROCEDURE inject_dirty_data(p_date DATE, p_ratio NUMBER DEFAULT 0.002);
  FUNCTION  orders_target_for_day(p_date DATE) RETURN NUMBER;  -- expected number of new orders that day
END pkg_data_gen;
/
