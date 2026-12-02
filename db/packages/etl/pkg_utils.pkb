CREATE OR REPLACE PACKAGE BODY pkg_utils AS

  FUNCTION date_key(p_date DATE) RETURN NUMBER DETERMINISTIC IS
  BEGIN
    RETURN CASE WHEN p_date IS NULL THEN NULL ELSE TO_NUMBER(TO_CHAR(p_date, 'YYYYMMDD')) END;
  END date_key;

  FUNCTION sql_date_literal(p_date DATE) RETURN VARCHAR2 DETERMINISTIC IS
  BEGIN
    RETURN 'TO_DATE(''' || TO_CHAR(p_date, 'YYYY-MM-DD HH24:MI:SS') || ''',''YYYY-MM-DD HH24:MI:SS'')';
  END sql_date_literal;

  FUNCTION split_list(p_list VARCHAR2, p_sep VARCHAR2 DEFAULT ',') RETURN SYS.ODCIVARCHAR2LIST IS
    l_out SYS.ODCIVARCHAR2LIST := SYS.ODCIVARCHAR2LIST();
    l_item VARCHAR2(200);
    i PLS_INTEGER := 1;
  BEGIN
    IF p_list IS NULL THEN RETURN l_out; END IF;
    LOOP
      l_item := TRIM(REGEXP_SUBSTR(p_list, '[^' || p_sep || ']+', 1, i));
      EXIT WHEN l_item IS NULL;
      l_out.EXTEND;
      l_out(l_out.COUNT) := l_item;
      i := i + 1;
    END LOOP;
    RETURN l_out;
  END split_list;

END pkg_utils;
/
