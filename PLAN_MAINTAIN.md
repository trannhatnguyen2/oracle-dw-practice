# Plan: Maintain & Enterprise Hardening

> Trạng thái: **DRAFT — chờ review.** Thực hiện **sau** khi core pipeline (PLAN.md Phase 0–9) chạy ổn.
> Mục tiêu: các hạng mục giúp vận hành, bảo trì và mở rộng DWH theo chuẩn enterprise, vẫn viết chủ yếu bằng PL/SQL.
> Mỗi hạng mục có mức ưu tiên: **P1** (nên làm), **P2** (nên có), **P3** (nâng cao, tùy hứng).

---

## M1. Observability & vận hành ETL (P1)

| Hạng mục | Mô tả | Deliverable |
|----------|-------|-------------|
| Run history | Mỗi batch/step có status, start/end, rows in/out/reject, error stack | `ETL.BATCH_RUN`, `ETL.STEP_LOG`, view `V_ETL_RUN_HISTORY` |
| Duration trend | So sánh thời lượng step theo ngày, phát hiện chậm bất thường | `V_STEP_DURATION_TREND` |
| Watermark status | Mỗi bảng đang load tới đâu, độ trễ | `V_WATERMARK_STATUS` |
| Alerting | Ghi `ETL.ALERT` khi FAILED/DQ FAIL/SLA vi phạm; gửi qua hook (mô phỏng: log + bảng; không gửi email thật) | `pkg_etl_alert` |
| SLA | Định nghĩa deadline theo pipeline (vd. xong trước 06:00), job kiểm tra | `ETL.SLA_CONFIG`, `JOB_SLA_CHECK` |
| Retry/Restart | Retry step lỗi tạm thời (backoff), restart từ step lỗi, reprocess theo `batch_id` | trong `pkg_etl_orchestrator` |
| Runbook | Lỗi thường gặp → nguyên nhân → cách xử lý (lock treo, DQ FATAL, reject quá ngưỡng, watermark lệch…) | `docs/runbook.md` |

## M2. Metadata, lineage, data dictionary (P1)

- `ETL.CONFIG` (tham số: batch size, overlap, ngưỡng DQ) và `ETL.TABLE_METADATA` (nguồn, đích, loại load, cột SCD) — drive `pkg_scd`.
- `COMMENT ON TABLE/COLUMN` **bắt buộc** cho mọi object ở DWH/MART; script kiểm tra thiếu comment (fail CI).
- `META.COLUMN_LINEAGE`: source column → STG → DWH column + transform rule; view tra cứu ngược "cột này lấy từ đâu".
- Tự sinh data dictionary markdown từ `USER_TAB_COMMENTS/USER_COL_COMMENTS` (`make docs-dict`).
- Data contract cho nguồn (schema, SLA, owner) → DQ schema-check kiểm tra khớp contract.
- Audit column + `batch_id` trên mọi dòng để truy ngược lần load.

## M3. Data Quality nâng cao (P2)

- Scorecard theo layer/table/dimension (completeness, validity, uniqueness…), điểm tổng, trend theo ngày: `V_DQ_SCORECARD`, `V_DQ_TREND`.
- Phát hiện bất thường đơn giản (z-score so với 7/30 ngày) cho row count và revenue.
- Quy trình xử lý reject: bảng reject có `status (OPEN/FIXED/IGNORED)`, procedure re-inject sau khi sửa.
- Rule ownership + severity review (ai chịu trách nhiệm từng rule).

## M4. Hiệu năng & lưu trữ (P2)

- Partition `FACT_SALES` (interval theo tháng), **partition exchange loading** cho bulk backfill.
- `INSERT /*+ APPEND PARALLEL */`, bitmap index FK, compression, gather stats incremental sau mỗi load.
- Benchmark bài học: row-by-row vs `BULK COLLECT/FORALL` vs set-based `MERGE` (ghi kết quả vào `docs/benchmarks.md`).
- Materialized view + query rewrite cho MART; `RESULT_CACHE` cho lookup nhỏ.
- Bài tập tuning: `EXPLAIN PLAN`, `DBMS_XPLAN`, SQL Monitor trên 3 query chậm điển hình.
- **Retention/archival:** purge `STG`, `ETL.STEP_LOG`, `DQ.RESULT` quá N ngày (`JOB_PURGE_LOG`); drop/archive partition cũ.
- *Lưu ý:* kiểm tra Free edition hỗ trợ tính năng nào (partition, parallel, compression) ở Phase 0; hạng mục nào không hỗ trợ thì đánh dấu skip trong ADR.

## M5. Bảo mật (P2)

- Role tách quyền: `DW_READER` (chỉ MART), `DW_ETL`, `DW_ADMIN`; least privilege giữa các schema (grant tường minh, không dùng `ANY`).
- **Data Redaction** (`DBMS_REDACT`) che email/phone ở MART cho `DW_READER`.
- (P3) VPD/RLS: reader chỉ thấy region được phép.
- Quy trình xóa/ẩn danh dữ liệu cá nhân (GDPR-style) trên `DIM_CUSTOMER` SCD2: anonymize mọi version + ghi audit.
- Không hard-code password; dùng `.env`; tài liệu hóa trong `docs/security.md`.

## M6. Engineering practices (P1)

- **ADR** trong `docs/adr/` cho mọi quyết định lớn (4 layer, cancel/return A/B, hash method, SCD strategy, scheduler…).
- **CI** (GitHub Actions): Oracle service container → build từ DB trống → migration → utPLSQL → check format → check comment → upload report.
- Migration: script đánh số idempotent, có ghi chú rollback, `schema_version` kiểm checksum (phát hiện sửa file đã chạy).
- Code review checklist cho PL/SQL (exception handling, bind var, commit boundary, SELECT *…).
- Pre-commit hook: format (Trivadis settings) + kiểm tra naming.
- Coverage utPLSQL (`ut_coverage`), mục tiêu ≥ 80% cho `pkg_scd`, `pkg_dq`, `pkg_utils`.
- Release: tag version + `CHANGELOG.md`.

## M7. Khả năng phục hồi & thay đổi (P3)

- Flashback Query/Table: bài tập khôi phục dim bị update nhầm.
- Quy trình thay đổi schema DWH có dữ liệu (thêm cột vào dim SCD2, đổi grain…) kèm script migrate mẫu.
- Reprocess/backfill theo khoảng ngày kèm dọn dẹp dữ liệu cũ đúng cách (đặc biệt SCD2).
- Chaos test: giết session giữa batch, mất lock, dữ liệu nguồn đến muộn → xác nhận restart/idempotent.

---

## Lộ trình thực hiện

| Phase | Hạng mục | Acceptance criteria |
|-------|----------|--------------------|
| **M-A** | M1 + M6 (observability, ADR, CI, migration checksum) | Dashboard run history có dữ liệu; CI xanh từ DB trống |
| **M-B** | M2 (metadata, lineage, dictionary) | `make docs-dict` sinh tài liệu; CI fail nếu thiếu comment |
| **M-C** | M3 + M4 (DQ nâng cao, performance, retention) | Scorecard + trend chạy; benchmark có số liệu; purge job hoạt động |
| **M-D** | M5 (security) | `DW_READER` thấy email đã che; test quyền pass |
| **M-E** | M7 (optional) | Chaos test ghi lại trong runbook |

## Chốt khi review
1. Hạng mục P3 (VPD, chaos test, Flashback) làm hay bỏ?
2. CI dùng GitHub Actions đúng chứ, hay chỉ cần chạy local (`make ci`)?
3. Có muốn thứ tự khác (vd. security trước performance)?
