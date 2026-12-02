#!/usr/bin/env bash
# Shared helpers for all scripts. Source this file; do not execute.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ -f "$ROOT/.env" ]; then set -a; . "$ROOT/.env"; set +a; fi
: "${ORACLE_CONTAINER:=oracle-dw}"
: "${ORACLE_PDB:=FREEPDB1}"
: "${DW_PASSWORD:?DW_PASSWORD missing - copy .env.example to .env}"
: "${ORACLE_SYS_PASSWORD:?ORACLE_SYS_PASSWORD missing - copy .env.example to .env}"
CONN_TAIL="@//localhost:1521/${ORACLE_PDB}"

# sqlplus_as <user> : reads script from stdin
sqlplus_as() {
  docker exec -i "$ORACLE_CONTAINER" sqlplus -s -L "$1/${DW_PASSWORD}${CONN_TAIL}"
}
sqlplus_system() {
  docker exec -i "$ORACLE_CONTAINER" sqlplus -s -L "system/${ORACLE_SYS_PASSWORD}${CONN_TAIL}"
}

# run_file <user> <path relative to project root>   (fails on first SQL error)
run_file() {
  local user="$1" file="$2"
  printf 'WHENEVER SQLERROR EXIT SQL.SQLCODE ROLLBACK\nSET DEFINE OFF\nSET SERVEROUTPUT ON SIZE UNLIMITED\nSET LINESIZE 220\nSET TRIMSPOOL ON\nSET FEEDBACK OFF\n@/workspace/%s\nEXIT\n' "$file" | sqlplus_as "$user"
}

# run_sql <user> <sql text>  (fails on first SQL error)
run_sql() {
  printf 'WHENEVER SQLERROR EXIT SQL.SQLCODE ROLLBACK\nSET DEFINE OFF\nSET SERVEROUTPUT ON SIZE UNLIMITED\nSET LINESIZE 220\n%s\nEXIT\n' "$2" | sqlplus_as "$1"
}

# query_value <user> <select ...;>  -> first output line, trimmed (empty on error)
query_value() {
  printf 'SET HEADING OFF FEEDBACK OFF PAGESIZE 0 VERIFY OFF ECHO OFF TRIMSPOOL ON\nWHENEVER SQLERROR CONTINUE\n%s\nEXIT\n' "$2" \
    | sqlplus_as "$1" | tr -d '\r' | sed '/^[[:space:]]*$/d' | head -1 | xargs || true
}

wait_for_db() {
  echo -n "Waiting for Oracle to be healthy"
  for _ in $(seq 1 90); do
    st="$(docker inspect -f '{{.State.Health.Status}}' "$ORACLE_CONTAINER" 2>/dev/null || echo none)"
    if [ "$st" = "healthy" ]; then echo " - ready"; return 0; fi
    echo -n "."; sleep 5
  done
  echo " - TIMEOUT"; return 1
}
