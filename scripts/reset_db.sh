#!/usr/bin/env bash
# Drops and recreates the six application schemas (fast alternative to `make reset`).
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
echo ">> dropping schemas"
printf "WHENEVER SQLERROR CONTINUE\nBEGIN FOR r IN (SELECT username FROM dba_users WHERE username IN ('SRC','STG','DWH','MART','DQ','ETL')) LOOP EXECUTE IMMEDIATE 'DROP USER '||r.username||' CASCADE'; END LOOP; END;\n/\nEXIT\n" | sqlplus_system
echo ">> recreating schemas"
docker exec -e DW_PASSWORD="$DW_PASSWORD" -e ORACLE_PDB="$ORACLE_PDB" "$ORACLE_CONTAINER" bash /container-entrypoint-initdb.d/01_create_users.sh
