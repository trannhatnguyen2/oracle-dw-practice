CREATE OR REPLACE PACKAGE pkg_stg_load AS
  -- SRC -> STG. Reference tables are reloaded in full each batch; the rest incrementally
  -- (updated_at > watermark AND updated_at <= batch as_of). STG tables are truncated first,
  -- so a failed batch can simply be re-extracted.
  PROCEDURE load_all(p_batch_id NUMBER, p_as_of DATE, p_mode VARCHAR2);
END pkg_stg_load;
/
