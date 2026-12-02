CREATE OR REPLACE PACKAGE pkg_scd AS
  -- Generic SCD loader driven by ETL.SCD_CONFIG. The source is a conformed STG view with one row per
  -- business key and an `effective_from_src` column (the change timestamp of the source row).
  --   SCD1 columns: overwritten on EVERY version of the business key when their hash changes.
  --   SCD2 columns: a change expires the current version and inserts a new one.
  -- Dimensions with no SCD2 columns behave as pure Type 1 (single version per key).
  -- Safe to re-run: unchanged rows produce no writes.
  PROCEDURE load_dim(p_dim_name VARCHAR2, p_batch_id NUMBER);
END pkg_scd;
/
