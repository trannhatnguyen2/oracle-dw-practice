BEGIN
  FOR t IN (SELECT object_name FROM user_objects WHERE object_type IN ('TABLE','VIEW')) LOOP
    EXECUTE IMMEDIATE 'GRANT SELECT ON ' || t.object_name || ' TO dwh';
  END LOOP;
  FOR t IN (SELECT table_name FROM user_tables) LOOP
    EXECUTE IMMEDIATE 'GRANT SELECT, UPDATE ON ' || t.table_name || ' TO dq';
  END LOOP;
END;
/
