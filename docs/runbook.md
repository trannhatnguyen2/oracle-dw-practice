# Runbook (sự cố thường gặp)

| Triệu chứng | Nguyên nhân | Cách xử lý |
|-------------|-------------|-----------|
| `ORA-20001 Another ETL run is in progress` | batch khác đang giữ lock / chain đang chạy | `SELECT * FROM etl.v_etl_run_history WHERE status='RUNNING'`; chờ hoặc kill session; batch treo: `UPDATE batch_run SET status='FAILED'` |
| Batch `DQ_FAILED` | rule FATAL fail | `SELECT * FROM dq.v_dq_latest WHERE status IN ('FAIL','ERROR')`; sửa nguồn/rule rồi `run(p_resume_batch_id => id)` |
| Step `FAILED` | lỗi SQL trong phase | xem `etl.event_log` (có error backtrace) → sửa → resume |
| Số liệu lệch SRC↔DWH | reject/quarantine | `dq.reject_row` + `make verify` cho biết số quarantined |
| `make migrate`: checksum mismatch | sửa migration đã áp dụng | revert file, thêm migration mới |
| Container không lên | volume cũ/lỗi | `make reset` (xóa dữ liệu) |
