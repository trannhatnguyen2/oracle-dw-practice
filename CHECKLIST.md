# Implementation Checklist (theo Phase của PLAN.md)

Quy ước: `[ ]` chưa làm · `[x]` xong và đã verify. Mỗi phase chỉ được tick **Done** khi mọi mục (code + test/verify + doc) đã tick.

---

## Phase 0 — Foundation
- [x] `docker-compose.yml` (gvenzl/oracle-free:23-slim, volume persist, healthcheck, mount `/workspace`)
- [x] `.env.example`, `.env` (gitignored), `.gitignore`, `.editorconfig`
- [x] `docker/init/01_create_users.sh` tạo user SRC/STG/DWH/MART/ETL/DQ + grants
- [x] `scripts/` : lib, migrate (versioned + repeatable, checksum), build_packages (kiểm tra lỗi compile), info
- [x] `ETL.SCHEMA_VERSION` + migration runner chạy idempotent (chạy 2 lần không đổi gì)
- [x] `Makefile`: up / down / reset / info / build / migrate / packages / sqlplus / logs
- [x] Xác minh Free edition: partitioning, bitmap index, MV, DBMS_SCHEDULER, DBMS_LOCK
- [x] `make up && make build` chạy sạch từ DB trống; `make info` in connection info
- [x] Unit test: `make test` (61 assertion PL/SQL thuần). utPLSQL đã thử (v3.1.14, v3.2.3) nhưng không phát hiện suite trên Oracle 26ai image → thay bằng test thuần PL/SQL, đã gỡ utPLSQL
- **Done khi:** `make reset && make build` thành công, không object INVALID. ✅

## Phase 1 — Source & data generator
- [x] DDL SRC (12 bảng) + PK/FK + index `updated_at`
- [x] `SRC.PKG_CLOCK` + trigger audit (`created_at`/`updated_at`)
- [x] `pkg_data_gen.init_master` (region, category, supplier, store, employee, promotion, customer, product)
- [x] `pkg_data_gen.simulate_day` (đơn mới, đổi customer/product/employee/store, cancel/ship/deliver/return)
- [x] `pkg_data_gen.inject_dirty_data`
- [x] Volume 5.000–10.000 order/tháng, trải 12 tháng; deterministic theo seed
- [x] Verify: số order/tháng nằm trong khoảng; chạy lại cùng seed ra cùng kết quả
- **Done khi:** sinh được 1 tháng dữ liệu, thống kê đúng.

## Phase 2 — ETL framework
- [x] ETL tables: CONFIG, BATCH_RUN, STEP_LOG, EVENT_LOG, WATERMARK, SCD_CONFIG
- [x] `pkg_etl_exceptions`, `pkg_etl_log` (autonomous), `pkg_etl_ctl` (batch, watermark, lock), `pkg_utils`
- [x] Concurrency guard (DBMS_LOCK): chạy song song bị chặn
- [x] Verify: 1 batch giả → step log đủ; step SUCCESS được skip khi resume
- **Done khi:** batch giả chạy, log đủ, restart đúng.

## Phase 3 — Staging
- [x] STG tables (12) + cột `stg_batch_id`, `stg_load_ts`, `dq_status`
- [x] `pkg_stg_load` (full cho reference, incremental theo watermark cho còn lại)
- [x] Verify: COUNT SRC = STG; incremental chỉ lấy delta; rerun idempotent
- **Done khi:** đối soát count khớp.

## Phase 4 — DQ framework (pre)
- [x] DQ tables: RULE, RESULT, REJECT_ROW
- [x] `pkg_dq` (PREDICATE + METRIC, token `{BATCH_ID}/{AS_OF}/{MODE}`, flag/quarantine, gate)
- [x] Rule seed PRE (completeness, validity, uniqueness, referential, volume, freshness, reconcile)
- [x] Verify: dirty data bị bắt đúng rule; FATAL chặn pipeline; dòng lỗi bị quarantine
- **Done khi:** inject dirty → rule tương ứng FAIL, dòng REJECTED không vào DWH.

## Phase 5 — Dimensions
- [x] DIM_DATE (+populate), DIM_PAYMENT_METHOD, DIM_ORDER_STATUS
- [x] DIM_STORE, DIM_PROMOTION (SCD1)
- [x] DIM_CUSTOMER, DIM_PRODUCT, DIM_EMPLOYEE (SCD2, hybrid 1+2)
- [x] Unknown member `-1` cho mọi dim; unique index đảm bảo 1 current/BK
- [x] `pkg_scd` generic (dynamic SQL) + `pkg_dim_load`
- [x] Verify: đổi SCD1 → ghi đè mọi version; đổi SCD2 → version mới; rerun không tạo version thừa
- **Done khi:** SCD1/SCD2 hoạt động trên dữ liệu mô phỏng.

## Phase 6 — Facts
- [x] FACT_ORDER (accumulating lifecycle), FACT_SALES (append-only, partitioned), FACT_DAILY_SALES_SNAPSHOT
- [x] Surrogate key lookup theo thời điểm giao dịch (point-in-time)
- [x] Cancel/Return = dòng điều chỉnh âm (`transaction_type`), idempotent
- [x] Verify: đổi giá sản phẩm → fact cũ giữ SK version cũ; SUM(net) = doanh thu ròng đúng
- **Done khi:** reconciliation STG↔FACT khớp 100%.

## Phase 7 — DQ post & reconciliation
- [x] Rule POST: reconcile count/amount, SCD integrity (1 current, no overlap/gap), unknown rate, fact grain, measure sign
- [x] View scorecard `DQ.V_DQ_SCORECARD`
- [x] Verify: dataset sạch → xanh; phá dữ liệu cố ý → đỏ
- **Done khi:** scorecard phản ánh đúng.

## Phase 8 — Mart
- [x] MV/view: daily sales, monthly by category, top products, customer cohort, segment (historical), fulfillment
- [x] `pkg_mart.refresh_all`
- [x] Verify: tổng MART = tổng FACT theo ngày
- **Done khi:** đối soát khớp.

## Phase 9 — Orchestration
- [x] `pkg_etl_orchestrator.run` (phases, resume, DQ gate, watermark commit, lock)
- [x] `pkg_etl_replay.run_history` (mô phỏng từng ngày × 12 tháng)
- [x] `DBMS_SCHEDULER`: job hằng ngày + chain; `make job-enable/disable`
- [x] `make seed-history` chạy 12 tháng end-to-end; rerun idempotent
- [x] Integration test `db/tests/verify_pipeline.sql` (`make verify`)
- **Done khi:** 12 tháng chạy xong, verify xanh.

## Phase 10 — Maintain
- Thực hiện theo `PLAN_MAINTAIN.md` — **chưa làm** (chờ review riêng).

---

## Cross-cutting
- [x] README.md quickstart + connection info
- [x] docs/: architecture, data-model, etl-design, dq-framework, scd-design, coding-standards, runbook, learning-path, adr
- [x] Unit tests: `db/tests/unit_tests.sql` (utils, ctl/log, pkg_scd, pkg_dq, generator)
- [x] `.github/workflows/ci.yml`


---
## Kết quả test
`make test`: 61/61 assertion PASS (pkg_utils, pkg_etl_ctl/log, pkg_scd, pkg_dq, generator).

## Kết quả verify (12 tháng, `make verify`)
44/44 check PASS: 365 batch SUCCESS · SRC=FACT+quarantine (orders & lines) · CANCEL/RETURN khớp nguồn · doanh thu ròng khớp đến từng xu ·
SCD1 ghi đè mọi version, SCD2 1 current/BK, không gap/overlap · surrogate key point-in-time · 12 tháng đều trong 5.000–10.000 order ·
DQ bắt dirty data và không dòng quarantine nào lọt vào fact · chạy lại FULL không đổi kết quả.
Đã test thủ công: DQ gate chặn batch (`DQ_FAILED`, watermark không tiến) · resume batch bỏ qua phase đã xong ·
lock chặn chạy song song (ORA-20001) · `DBMS_SCHEDULER` chain chạy end-to-end (`pkg_etl_jobs.run_now`).
