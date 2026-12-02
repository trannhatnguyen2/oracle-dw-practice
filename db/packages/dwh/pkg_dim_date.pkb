CREATE OR REPLACE PACKAGE BODY pkg_dim_date AS
  PROCEDURE populate(p_from DATE, p_to DATE) IS
  BEGIN
    INSERT INTO dim_date (date_key, full_date, day_of_week, day_name, day_of_month, day_of_year, week_of_year,
                          month_num, month_name, year_month, quarter_num, year_num, is_weekend, is_holiday, holiday_name)
    SELECT TO_NUMBER(TO_CHAR(d, 'YYYYMMDD')), d,
           d - TRUNC(d, 'IW') + 1,
           TRIM(TO_CHAR(d, 'Day', 'NLS_DATE_LANGUAGE=ENGLISH')),
           TO_NUMBER(TO_CHAR(d, 'DD')), TO_NUMBER(TO_CHAR(d, 'DDD')), TO_NUMBER(TO_CHAR(d, 'IW')),
           TO_NUMBER(TO_CHAR(d, 'MM')), TRIM(TO_CHAR(d, 'Month', 'NLS_DATE_LANGUAGE=ENGLISH')),
           TO_CHAR(d, 'YYYY-MM'), TO_NUMBER(TO_CHAR(d, 'Q')), TO_NUMBER(TO_CHAR(d, 'YYYY')),
           CASE WHEN d - TRUNC(d, 'IW') >= 5 THEN 'Y' ELSE 'N' END,
           CASE WHEN TO_CHAR(d, 'MM-DD') IN ('01-01','02-14','07-04','09-02','12-25') THEN 'Y' ELSE 'N' END,
           CASE TO_CHAR(d, 'MM-DD') WHEN '01-01' THEN 'New Year' WHEN '02-14' THEN 'Valentine''s Day'
                WHEN '07-04' THEN 'Independence Day (US)' WHEN '09-02' THEN 'National Day (VN)'
                WHEN '12-25' THEN 'Christmas' END
      FROM (SELECT TRUNC(p_from) + LEVEL - 1 AS d FROM dual CONNECT BY LEVEL <= TRUNC(p_to) - TRUNC(p_from) + 1) g
     WHERE NOT EXISTS (SELECT 1 FROM dim_date x WHERE x.date_key = TO_NUMBER(TO_CHAR(g.d, 'YYYYMMDD')));
    COMMIT;
  END populate;
END pkg_dim_date;
/
