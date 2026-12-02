#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cat <<TXT
=== DBeaver connection info (Oracle) ===
Host          : localhost
Port          : ${ORACLE_PORT:-1521}
Connect by    : Service name  ->  ${ORACLE_PDB}
JDBC URL      : jdbc:oracle:thin:@//localhost:${ORACLE_PORT:-1521}/${ORACLE_PDB}

Application users (all share DW_PASSWORD from .env):
  SRC  STG  DWH  MART  ETL  DQ
  password    : ${DW_PASSWORD}
Admin user    : SYSTEM  / ${ORACLE_SYS_PASSWORD}   (or SYS as SYSDBA)

Tip: connect as ETL to see batch/step logs, as DQ for scorecards, as MART for reports.
TXT
