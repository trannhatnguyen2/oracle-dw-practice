CREATE OR REPLACE PACKAGE BODY pkg_etl_replay AS
  PROCEDURE run_history(p_from DATE DEFAULT DATE '2025-01-01', p_to DATE DEFAULT DATE '2025-12-31',
                        p_seed NUMBER DEFAULT 42, p_dirty_ratio NUMBER DEFAULT 0.002, p_init BOOLEAN DEFAULT TRUE) IS
    l_day DATE;
  BEGIN
    IF p_init THEN src.pkg_data_gen.init_master(p_seed, TRUNC(p_from)); END IF;
    FOR d IN 0 .. TRUNC(p_to) - TRUNC(p_from) LOOP
      l_day := TRUNC(p_from) + d;
      src.pkg_data_gen.simulate_day(l_day, p_seed);
      IF p_dirty_ratio > 0 THEN src.pkg_data_gen.inject_dirty_data(l_day, p_dirty_ratio); END IF;
      pkg_etl_orchestrator.run(p_as_of => l_day + 86399 / 86400, p_mode => 'INCREMENTAL',
                               p_refresh_mart => (l_day = TRUNC(p_to)));
      IF MOD(d + 1, 10) = 0 OR l_day = TRUNC(p_to) THEN
        pkg_etl_log.info(NULL, 'ETL.PKG_ETL_REPLAY', 'replayed through ' || TO_CHAR(l_day, 'YYYY-MM-DD'));
      END IF;
    END LOOP;
  END run_history;
END pkg_etl_replay;
/
