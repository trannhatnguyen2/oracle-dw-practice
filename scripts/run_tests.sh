#!/usr/bin/env bash
# Pure PL/SQL unit tests (db/tests/unit_tests.sql), run as SYSTEM.
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
printf 'WHENEVER SQLERROR EXIT SQL.SQLCODE ROLLBACK\nSET DEFINE OFF\nSET LINESIZE 220\n@/workspace/db/tests/unit_tests.sql\nEXIT\n' | sqlplus_system
