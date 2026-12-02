CREATE OR REPLACE PACKAGE pkg_dim_date AS
  -- Generates DIM_DATE rows for [p_from, p_to] (missing days only; idempotent).
  PROCEDURE populate(p_from DATE, p_to DATE);
END pkg_dim_date;
/
