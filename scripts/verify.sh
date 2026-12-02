#!/usr/bin/env bash
# Runs the integration checks as SYSTEM (needs read access to all schemas).
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
printf 'WHENEVER SQLERROR EXIT SQL.SQLCODE ROLLBACK\nSET DEFINE OFF\nSET LINESIZE 220\n@/workspace/db/tests/verify_pipeline.sql\nEXIT\n' | sqlplus_system
