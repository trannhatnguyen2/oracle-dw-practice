#!/usr/bin/env bash
# Usage: run_sql_file.sh <USER> <relative file>
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
run_file "$1" "$2"
