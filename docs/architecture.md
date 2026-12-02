# Kiến trúc

## Luồng dữ liệu
1. **Extract** (`pkg_stg_load`): SRC → STG. Bảng tham chiếu (region, category, supplier) load full; các bảng còn lại
   incremental theo `updated_at ∈ (watermark, as_of]`. STG được `TRUNCATE` mỗi batch (batch lỗi chỉ cần đọc lại).
2. **DQ_PRE** (`pkg_dq`): rule trên STG. Dòng lỗi mức ERROR có `action=FLAG` bị **quarantine** (`dq_status='REJECTED'`)
   và không đi tiếp. Rule FATAL (đối soát count, tỉ lệ reject > 5%) → đóng *gate*, dừng pipeline.
3. **DIMS** (`pkg_dim_load` → `pkg_scd`): SCD1/SCD2 theo metadata `ETL.SCD_CONFIG`.
4. **FACTS** (`pkg_fact_load`): FACT_ORDER (MERGE), FACT_SALES (append-only; cancel/return = dòng âm), snapshot ngày.
5. **DQ_POST**: đối soát STG↔DWH, toàn vẹn SCD, unknown-member rate, grain, dấu của measure.
6. **MART** + **DQ_MART**: refresh MV và đối soát tổng.
7. **FINALIZE**: ghi watermark (chỉ khi mọi phase thành công).

Mỗi phase = 1 transaction + 1 dòng `STEP_LOG` (`PHASE.<tên>`); chạy lại batch lỗi (`p_resume_batch_id`) sẽ bỏ qua phase đã SUCCESS.

## Time simulation
OLTP chỉ giữ trạng thái hiện tại nên SCD2 không thể dựng lại từ một lần load. `pkg_etl_replay.run_history` chạy từng ngày:
`simulate_day(d)` (đổi master data, đơn mới, cancel/ship/deliver/return) → `orchestrator.run(as_of = cuối ngày d)`.
`SRC.PKG_CLOCK` cho phép trigger audit ghi `created_at/updated_at` theo thời gian giả lập.

## Concurrency & scheduling
- Lock phiên `DBMS_LOCK` (`ETL_PIPELINE_RUN`) ngăn 2 batch chạy đồng thời.
- `DBMS_SCHEDULER`: `JOB_ETL_DAILY` (02:00 hằng ngày, **disabled** mặc định) chạy chain `CHN_ETL_DAILY`:
  `START → EXTRACT → DQ_PRE → DIMS → FACTS → DQ_POST → MART → DQ_MART → FINALIZE`, lỗi → `FAIL`.
  Bật/tắt: `make job-enable` / `make job-disable`.

## Quyết định thiết kế đáng chú ý (ADR rút gọn)
| Quyết định | Lý do |
|-----------|-------|
| 4 layer SRC/STG/DWH/MART | 1 nguồn, domain nhỏ → không cần ODS |
| FACT_SALES append-only (phương án B) | giữ nguyên báo cáo quá khứ; doanh thu ngày hủy/trả thấy rõ |
| FACT_ORDER = accumulating snapshot | gom lifecycle (paid/shipped/delivered/cancelled/returned) 1 dòng/đơn |
| `effective_from` = `updated_at` nguồn; version đầu = 1900-01-01 | lookup point-in-time không bao giờ hụt |
| Hash SHA-256 tách SCD1/SCD2 | dim hybrid; phát hiện thay đổi không cần so sánh từng cột |
| Unique function index `CASE WHEN is_current='Y'` | DB bảo đảm 1 current/BK |
| Sampling bằng `ORA_HASH(pk, ..., salt)` thay `DBMS_RANDOM.VALUE` trong WHERE | `DBMS_RANDOM.VALUE` trong WHERE không tham chiếu cột bị tính **một lần** cho cả câu lệnh |
| Bỏ bảng CUSTOMER_ADDRESS (so với PLAN) | địa chỉ nằm trên CUSTOMER để SCD2 đơn giản hơn |
| Không có inferred member | thiếu dim → `-1` Unknown + rule DQ cảnh báo |
