#!/usr/bin/env bash
# helper: full rebuild + 12 month replay, logging to tmp/seed_history.log
cd "$(dirname "${BASH_SOURCE[0]}")/.." && mkdir -p tmp
( make reset-db && time make seed-history ) > tmp/seed_history.log 2>&1
