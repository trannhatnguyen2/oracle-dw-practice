#!/usr/bin/env bash
# Usage: migrate.sh [versioned|repeatable]
#   versioned  : db/migrations/NNN_SCHEMA_desc.sql  - applied once, checksum-protected
#   repeatable : db/migrations/RNNN_SCHEMA_desc.sql - re-applied whenever checksum changes
# The schema token (2nd '_' field) is the Oracle user the script runs as.
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
mode="${1:-versioned}"
cd "$ROOT"
applied_n=0; skipped_n=0
for f in $(ls db/migrations/*.sql | sort); do
  base="$(basename "$f")"
  if [[ "$base" =~ ^R ]]; then kind=repeatable; else kind=versioned; fi
  [ "$kind" = "$mode" ] || continue
  schema="$(echo "$base" | cut -d_ -f2)"
  sum="$(sha256sum "$f" | cut -d' ' -f1)"
  prev="$(query_value ETL "SELECT checksum FROM etl.schema_version WHERE file_name = '$base';")"
  [[ "$prev" =~ ^[0-9a-f]{64}$ ]] || prev=""
  if [ "$prev" = "$sum" ]; then skipped_n=$((skipped_n+1)); continue; fi
  if [ -n "$prev" ] && [ "$kind" = "versioned" ]; then
    echo "ERROR: $base was already applied but its content changed (checksum mismatch)." >&2
    echo "       Never edit an applied migration - add a new one." >&2
    exit 1
  fi
  echo ">> [$kind] $base  (as $schema)"
  run_file "$schema" "$f"
  run_sql ETL "MERGE INTO etl.schema_version v USING dual ON (v.file_name = '$base')
WHEN MATCHED THEN UPDATE SET checksum = '$sum', applied_at = SYSDATE
WHEN NOT MATCHED THEN INSERT (file_name, checksum) VALUES ('$base', '$sum');
COMMIT;" > /dev/null
  applied_n=$((applied_n+1))
done
echo "migrate($mode): applied=$applied_n skipped=$skipped_n"
