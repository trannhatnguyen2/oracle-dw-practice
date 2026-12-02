#!/usr/bin/env bash
# Usage: run_plsql.sh <USER> "<anonymous block or statement>"
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
run_sql "$1" "$2
/"
