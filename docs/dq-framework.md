# Data Quality framework (`DQ.PKG_DQ`)

Thêm rule = `INSERT`/`MERGE` 1 dòng vào `DQ.RULE` (xem `db/migrations/R100_DQ_rules.sql`).

| Cột | Ý nghĩa |
|-----|---------|
| `phase` | `PRE` (trên STG, trước transform) / `POST` (sau khi load DWH/MART) |
| `rule_kind` | `PREDICATE`: `predicate` đúng với dòng **xấu** của `target_table` (alias `t`) · `METRIC`: `metric_sql` trả 1 dòng `(rows_checked, rows_failed)` |
| `action` | `REPORT` chỉ ghi nhận · `FLAG` quarantine (`dq_status='REJECTED'`) |
| `severity` | `INFO/WARN/ERROR/FATAL` — FATAL + FAIL ⇒ gate đóng, batch dừng (`DQ_FAILED`) |
| `threshold_pct` | `fail% <= threshold` ⇒ status `WARN` thay vì `FAIL` |

Token trong SQL: `{BATCH_ID}`, `{AS_OF}` (date literal), `{MODE}`.
Kết quả: `DQ.RESULT` (mỗi rule/batch), `DQ.REJECT_ROW` (mẫu ≤ 20 dòng/rule), views `V_DQ_LATEST`, `V_DQ_SCORECARD`.

Nhóm rule: completeness, validity, uniqueness, referential, consistency, volume (so với TB 7 ngày), freshness,
reconciliation (SRC↔STG, STG↔FACT số dòng & tiền), SCD integrity.
Demo: `make dirty` (hoặc `inject_dirty_data`) sinh qty=0, giá âm, product mồ côi, order tương lai, email lỗi/trùng.
