#!/bin/bash
# Creates the application schemas inside the PDB. Runs on first container start
# (gvenzl initdb.d) and from `make reset-db` (users dropped + recreated).
set -e
: "${DW_PASSWORD:?DW_PASSWORD must be set}"
PDB="${ORACLE_PDB:-FREEPDB1}"

sqlplus -s / as sysdba <<SQL
WHENEVER SQLERROR EXIT SQL.SQLCODE
ALTER SESSION SET CONTAINER = ${PDB};

DECLARE
  PROCEDURE mk(p_user VARCHAR2, p_privs VARCHAR2) IS
    l_cnt NUMBER;
  BEGIN
    SELECT COUNT(*) INTO l_cnt FROM dba_users WHERE username = p_user;
    IF l_cnt = 0 THEN
      EXECUTE IMMEDIATE 'CREATE USER ' || p_user || ' IDENTIFIED BY "${DW_PASSWORD}" '
                     || 'DEFAULT TABLESPACE users QUOTA UNLIMITED ON users';
    END IF;
    EXECUTE IMMEDIATE 'GRANT CREATE SESSION, CREATE TABLE, CREATE SEQUENCE, CREATE VIEW, '
                   || 'CREATE PROCEDURE, CREATE TRIGGER, CREATE TYPE, CREATE SYNONYM' || p_privs
                   || ' TO ' || p_user;
  END;
BEGIN
  mk('SRC',  '');
  mk('STG',  '');
  mk('DWH',  '');
  mk('MART', ', CREATE MATERIALIZED VIEW');
  mk('DQ',   '');
  mk('ETL',  ', CREATE JOB, CREATE EVALUATION CONTEXT, CREATE RULE SET, CREATE RULE');
END;
/
GRANT EXECUTE ON SYS.DBMS_LOCK TO etl;
EXIT
SQL
