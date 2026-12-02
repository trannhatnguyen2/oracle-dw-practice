CREATE OR REPLACE PACKAGE pkg_dim_load AS
  -- Loads every dimension listed in ETL.SCD_CONFIG (in load_order) through pkg_scd.
  PROCEDURE load_all(p_batch_id NUMBER);
END pkg_dim_load;
/
