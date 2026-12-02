CREATE OR REPLACE PACKAGE pkg_etl_exceptions AS
  -- Application error codes (-20000..-20999 are reserved for applications)
  gc_lock_busy_code   CONSTANT PLS_INTEGER := -20001;
  gc_bad_param_code   CONSTANT PLS_INTEGER := -20002;
  gc_dq_gate_code     CONSTANT PLS_INTEGER := -20010;
  gc_reject_limit_code CONSTANT PLS_INTEGER := -20011;

  e_lock_busy   EXCEPTION; PRAGMA EXCEPTION_INIT(e_lock_busy,   -20001);
  e_bad_param   EXCEPTION; PRAGMA EXCEPTION_INIT(e_bad_param,   -20002);
  e_dq_gate     EXCEPTION; PRAGMA EXCEPTION_INIT(e_dq_gate,     -20010);
  e_reject_limit EXCEPTION; PRAGMA EXCEPTION_INIT(e_reject_limit, -20011);
END pkg_etl_exceptions;
/
