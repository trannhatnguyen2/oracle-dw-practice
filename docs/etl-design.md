# ETL design

- **Incremental**: `ETL.WATERMARK` (mỗi bảng nguồn). Cửa sổ `(watermark, as_of]`; watermark chỉ tiến ở phase FINALIZE.
- **Restart**: `pkg_etl_orchestrator.run(p_resume_batch_id => <id>)` bỏ qua phase đã SUCCESS.
- **FULL mode**: bỏ qua watermark; do mọi load idempotent nên chạy lại cùng cửa sổ không đổi kết quả (được kiểm trong `make verify`).
- **Logging**: `pkg_etl_log` dùng `AUTONOMOUS_TRANSACTION` nên log còn nguyên khi rollback. Xem `ETL.BATCH_RUN`, `STEP_LOG`, `EVENT_LOG`.
- **Lỗi**: phase lỗi ⇒ `ROLLBACK` phase, `STEP_LOG.status=FAILED`, batch `FAILED`/`DQ_FAILED`, lock được nhả.
- **Kỹ thuật PL/SQL** thể hiện trong code: BULK COLLECT/FORALL…RETURNING (generator), dynamic SQL (`pkg_scd`, `pkg_dq`, `pkg_stg_load`),
  direct-path `INSERT /*+ APPEND */`, MERGE, autonomous transaction, collections/records, `PRAGMA EXCEPTION_INIT`, `DBMS_LOCK`,
  `DBMS_SCHEDULER` chain, `DBMS_MVIEW`, analytic functions, partitioning.

## Chạy tay
```sql
-- user ETL
EXEC pkg_etl_orchestrator.run;                                   -- incremental, as_of = SYSDATE
EXEC pkg_etl_orchestrator.run(p_mode => 'FULL');                 -- đọc lại toàn bộ
EXEC pkg_etl_orchestrator.run(p_resume_batch_id => 123);         -- chạy tiếp batch lỗi
EXEC pkg_etl_jobs.run_now;                                       -- chạy chain qua scheduler
```
