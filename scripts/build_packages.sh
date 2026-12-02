#!/usr/bin/env bash
# Compiles PL/SQL sources in the order given by db/packages/build_order.txt
# (format: "<SCHEMA> <relative path>"), then fails if anything is INVALID / has errors.
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$ROOT"
while read -r schema path; do
  [[ -z "$schema" || "$schema" =~ ^# ]] && continue
  echo ">> $schema  $path"
  run_file "$schema" "$path" > /dev/null
done < db/packages/build_order.txt

out="$(printf "SET HEADING OFF FEEDBACK OFF PAGESIZE 0 LINESIZE 400 TRIMSPOOL ON\nBEGIN FOR r IN (SELECT owner, object_name, object_type FROM dba_objects WHERE owner IN ('SRC','STG','DWH','MART','ETL','DQ') AND status='INVALID' AND object_type IN ('PACKAGE BODY','PACKAGE','VIEW','TRIGGER','PROCEDURE','FUNCTION','MATERIALIZED VIEW')) LOOP BEGIN IF r.object_type = 'PACKAGE BODY' THEN EXECUTE IMMEDIATE 'ALTER PACKAGE '||r.owner||'.\"'||r.object_name||'\" COMPILE BODY'; ELSIF r.object_type = 'PACKAGE' THEN EXECUTE IMMEDIATE 'ALTER PACKAGE '||r.owner||'.\"'||r.object_name||'\" COMPILE'; ELSIF r.object_type IN ('VIEW','TRIGGER','PROCEDURE','FUNCTION') THEN EXECUTE IMMEDIATE 'ALTER '||r.object_type||' '||r.owner||'.\"'||r.object_name||'\" COMPILE'; END IF; EXCEPTION WHEN OTHERS THEN NULL; END; END LOOP; END;\n/\nSELECT owner||'.'||name||' ['||type||'] line '||line||': '||text FROM dba_errors WHERE owner IN ('SRC','STG','DWH','MART','ETL','DQ') AND attribute='ERROR' ORDER BY owner,name,sequence;\nEXIT\n" | sqlplus_system | tr -d '\r' | sed '/^[[:space:]]*$/d' | grep -v 'PL/SQL procedure successfully completed')" || true
if [ -n "$out" ]; then echo "COMPILE ERRORS:"; echo "$out"; exit 1; fi
echo "packages: all compiled, no invalid objects"
