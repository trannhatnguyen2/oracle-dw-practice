CREATE OR REPLACE PACKAGE BODY pkg_dim_load AS
  PROCEDURE load_all(p_batch_id NUMBER) IS
  BEGIN
    FOR c IN (SELECT dim_name FROM etl.scd_config ORDER BY load_order) LOOP
      pkg_scd.load_dim(c.dim_name, p_batch_id);
    END LOOP;
  END load_all;
END pkg_dim_load;
/
