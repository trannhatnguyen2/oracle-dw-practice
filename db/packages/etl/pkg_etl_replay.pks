CREATE OR REPLACE PACKAGE pkg_etl_replay AS
  -- Simulates business time: for each day generate source activity (SRC) and immediately run the daily ETL
  -- with as_of = end of that day. This is the only way to obtain a realistic SCD2 history from an OLTP
  -- source that only keeps current state.
  PROCEDURE run_history(p_from DATE DEFAULT DATE '2025-01-01', p_to DATE DEFAULT DATE '2025-12-31',
                        p_seed NUMBER DEFAULT 42, p_dirty_ratio NUMBER DEFAULT 0.002, p_init BOOLEAN DEFAULT TRUE);
END pkg_etl_replay;
/
