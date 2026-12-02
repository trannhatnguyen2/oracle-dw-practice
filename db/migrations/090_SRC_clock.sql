-- Simulation clock: lets the data generator control created_at/updated_at (trigger-maintained)
CREATE OR REPLACE PACKAGE pkg_clock AS
  PROCEDURE set_now(p_now DATE);
  PROCEDURE reset;
  FUNCTION now RETURN DATE;
END pkg_clock;
/
CREATE OR REPLACE PACKAGE BODY pkg_clock AS
  g_now DATE;
  PROCEDURE set_now(p_now DATE) IS BEGIN g_now := p_now; END;
  PROCEDURE reset IS BEGIN g_now := NULL; END;
  FUNCTION now RETURN DATE IS BEGIN RETURN NVL(g_now, SYSDATE); END;
END pkg_clock;
/
