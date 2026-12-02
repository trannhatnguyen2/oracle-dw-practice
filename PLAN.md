# Oracle PL/SQL Data Warehouse — Learning Project Plan

> Trạng thái: **DRAFT — chờ review, chưa implement.**
> Mục tiêu: dự án học PL/SQL qua bài toán Sales: OLTP nguồn → ETL → Data Warehouse (star schema), có Data Quality, SCD Type 1/2 và các phần hỗ trợ vận hành ở mức enterprise.

---

## 1. Mục tiêu & phạm vi

| # | Yêu cầu | Cách đáp ứng |
|---|---------|--------------|
| 1 | Chủ yếu dùng PL/SQL | Toàn bộ ETL, DQ, SCD, logging, orchestration viết bằng PL/SQL packages. Shell/Make chỉ để bootstrap. |
| 2 | Giả lập data Sales | Generator bằng PL/SQL (`DBMS_RANDOM` + seed) + procedure mô phỏng thay đổi theo ngày |
| 3 | Codebase chuẩn | Cấu trúc thư mục, naming convention, formatter, unit test (PL/SQL thuần), CI |
| 4 | Oracle Docker + UI | `docker-compose` với Oracle Free + DBeaver (hướng dẫn kết nối) |
| 5 | ETL → star schema | SRC → STG → DWH → MART, orchestrated bởi package |
| 6 | DQ trước/sau transform | Framework DQ table-driven, có gate chặn pipeline |
| 7 | Historical SCD1 & SCD2 | Generic SCD package + dim cụ thể |
| 8 | Gợi ý enterprise | Plan riêng: [PLAN_MAINTAIN.md](PLAN_MAINTAIN.md) |

**Ngoài phạm vi (không thực hiện):** streaming/CDC thật, BI tool, Airflow, cloud, ODS/HIST/Data Vault, đa nguồn.

---

## 2. Môi trường & công cụ

### 2.1 Oracle image
- **Đã chốt:** `gvenzl/oracle-free:23-slim` (Oracle Database 23ai Free) — nhỏ, khởi động nhanh (~30-60s), hỗ trợ init scripts, có healthcheck.
- Thay thế: `container-registry.oracle.com/database/free` (chính thức, nặng hơn).
- **Giới hạn Free edition:** 2 CPU threads, 2GB RAM, 12GB user data → đủ cho learning (volume mặc định ~ vài trăm nghìn dòng fact). Cần **xác minh** khi implement: Partitioning/Materialized View/Scheduler hoạt động trên Free (dự kiến có).
- Container: PDB `FREEPDB1`, port `1521`, volume persist `oracle_data`.

### 2.2 UI
- **DBeaver đã cài sẵn trên máy bạn** → project **không** tạo connection, không viết hướng dẫn setup. Chỉ cung cấp thông tin kết nối (in bằng `make info` và ghi trong README):

| Thông số | Giá trị |
|----------|---------|
| Host / Port | `localhost` / `1521` |
| Service name (PDB) | `FREEPDB1` (chọn *Service name*, không phải SID) |
| JDBC URL | `jdbc:oracle:thin:@//localhost:1521/FREEPDB1` |
| User ứng dụng | `SRC`, `STG`, `DWH`, `MART`, `ETL`, `DQ` (mỗi schema 1 user) |
| User admin | `SYSTEM` (hoặc `SYS as SYSDBA`) |
| Password | định nghĩa trong `.env` (copy từ `.env.example`, chỉ dùng cho dev local) |

- Không dùng APEX/ORDS. SQLcl/sqlplus trong container chỉ dùng để Make chạy script.

### 2.3 Tooling
| Mục đích | Công cụ |
|----------|---------|
| Chạy script | `Makefile` + `sqlplus`/`sqlcl` qua `docker exec` |
| Unit test PL/SQL | Test PL/SQL thuần (`db/tests/unit_tests.sql`, `make test`) — utPLSQL không chạy được trên Oracle 26ai image |
| Format code | Trivadis PL/SQL & SQL Formatter settings (SQLcl `format`) |
| Lint/quy ước | Trivadis PL/SQL & SQL Coding Guidelines (tài liệu hóa trong `docs/`) |
| Migration | Script đánh số + bảng `ETL.SCHEMA_VERSION` (tự viết bằng PL/SQL; tránh Liquibase để tập trung học PL/SQL) |
| CI | GitHub Actions: service container Oracle → build → unit test → báo cáo |
| Git | `.gitignore`, pre-commit hook (format check) |

---

## 3. Kiến trúc layer (gợi ý cho Sales domain)

### 3.1 Số layer khuyến nghị: **4 layer + 2 schema xuyên suốt**

```mermaid
flowchart LR
  SRC[(SRC<br/>OLTP nguồn)] -->|extract + DQ pre| STG[(STG<br/>staging/raw)]
  STG -->|transform + SCD| DWH[(DWH<br/>star schema)]
  DWH -->|aggregate| MART[(MART<br/>reporting)]
  ETL[[ETL: control, log, watermark]] -.-> STG & DWH & MART
  DQ[[DQ: rules, results, rejects]] -.-> STG & DWH & MART
```

| Layer / Schema | Vai trò | Đặc điểm |
|----------------|---------|----------|
| `SRC` | Giả lập hệ thống OLTP Sales (3NF) | Có `created_at/updated_at`, soft delete. Được generator ghi |
| `STG` | Landing — copy gần như nguyên bản từ SRC | Truncate/insert hoặc append theo batch; thêm `batch_id`, `load_ts`; cho phép dữ liệu bẩn; **DQ pre-transform chạy ở đây** |
| `DWH` | Core warehouse: dims + facts (Kimball star) | Surrogate key, SCD1/2, unknown member `-1`; **DQ post-transform chạy ở đây** |
| `MART` | Aggregate/semantic cho báo cáo | Views + materialized views (daily sales, top product, customer cohort) |
| `ETL` (xuyên suốt) | Control framework | `batch_run`, `step_log`, `watermark`, `config`, `schema_version`, error log |
| `DQ` (xuyên suốt) | Data Quality framework | `rule`, `rule_run`, `result`, `reject_row` |

### 3.2 Vì sao 4 layer (không phải 3 hoặc 5)?
- **Bỏ ODS/Clean layer riêng:** với 1 nguồn và domain nhỏ, bước cleanse gộp được vào STG→DWH. Thêm layer chỉ tăng boilerplate mà ít học thêm.
- **Giữ STG tách biệt:** để decouple khỏi nguồn, chạy DQ pre-load, replay được.
- **Có MART:** để học aggregate, MV, query rewrite — gần thực tế.
- **Đã chốt 4 layer**, không thêm ODS/HIST/Data Vault.

---

## 4. Mô hình dữ liệu nguồn (SRC — OLTP)

```mermaid
erDiagram
  REGION ||--o{ CUSTOMER : has
  CUSTOMER ||--o{ CUSTOMER_ADDRESS : has
  CUSTOMER ||--o{ ORDERS : places
  EMPLOYEE ||--o{ ORDERS : handles
  STORE ||--o{ ORDERS : "fulfilled at"
  PROMOTION ||--o{ ORDERS : applied
  ORDERS ||--|{ ORDER_ITEM : contains
  PRODUCT ||--o{ ORDER_ITEM : "sold as"
  PRODUCT_CATEGORY ||--o{ PRODUCT : groups
  SUPPLIER ||--o{ PRODUCT : supplies
  ORDERS ||--o{ PAYMENT : paid_by
  ORDERS ||--o| SHIPMENT : shipped_by
```

| Bảng | Cột chính (dự kiến) |
|------|--------------------|
| `REGION` | region_id, country, state, city |
| `CUSTOMER` | customer_id, first_name, last_name, email, phone, birth_date, gender, segment (RETAIL/CORP/VIP), status, region_id, created_at, updated_at |
| `CUSTOMER_ADDRESS` | address_id, customer_id, type, line1, city, postal_code, is_primary |
| `PRODUCT_CATEGORY` | category_id, name, parent_category_id (hierarchy 2 cấp) |
| `SUPPLIER` | supplier_id, name, country |
| `PRODUCT` | product_id, sku, name, description, category_id, supplier_id, list_price, cost, status, created_at, updated_at |
| `EMPLOYEE` | employee_id, name, title, manager_id, hire_date, store_id |
| `STORE` | store_id, name, channel (ONLINE/RETAIL/PARTNER), region_id |
| `PROMOTION` | promo_id, name, discount_pct, start_date, end_date |
| `ORDERS` | order_id, customer_id, employee_id, store_id, promo_id, order_ts, status (NEW/PAID/SHIPPED/CANCELLED/RETURNED), currency, updated_at |
| `ORDER_ITEM` | order_item_id, order_id, product_id, quantity, unit_price, discount_amt |
| `PAYMENT` | payment_id, order_id, method (CARD/CASH/WALLET/BANK), amount, paid_ts, status |
| `SHIPMENT` | shipment_id, order_id, carrier, shipped_ts, delivered_ts, status |

Quy ước nguồn: PK/FK/CHECK constraints đầy đủ, `updated_at` trigger-maintained (để học trigger), `is_deleted` soft-delete.

### 4.1 Data generator (PL/SQL)
- `pkg_data_gen.init_master(p_seed, p_customers, p_products, ...)` — sinh master data.
- `pkg_data_gen.gen_orders(p_date_from, p_date_to, p_orders_per_day)` — sinh orders/items/payments/shipments với seasonality (cuối tuần, tháng 11-12 tăng).
- `pkg_data_gen.simulate_day(p_business_date)` — **mô phỏng thay đổi để test SCD & incremental**:
  - đổi địa chỉ/segment khách hàng (→ SCD2),
  - đổi giá, chuyển category sản phẩm (→ SCD2),
  - sửa typo tên/description sản phẩm, đổi tên store (→ SCD1),
  - order mới, order bị cancel/return, update status,
  - late-arriving data (order tham chiếu customer mới tạo sau).
- `pkg_data_gen.inject_dirty_data(p_ratio)` — cố ý tạo dữ liệu bẩn (null email, giá âm, qty = 0, FK mồ côi, trùng email, ngày tương lai…) để demo DQ.
- Deterministic (seed) → test lặp lại được. **Volume & khoảng thời gian (đã chốt hướng):** data trải **12 tháng** (mặc định `2025-01-01 → 2025-12-31`, cấu hình được), **~5.000–10.000 order/tháng** (random theo tháng, có seasonality) → ~60–120k order, ~200–350k order_item toàn kỳ; ~5k customer, ~500 product, ~50 employee, ~10 store. Customer/product được tạo dần theo thời gian (không tạo hết ngày đầu) để dim có lịch sử tự nhiên. Backfill 12 tháng chạy bằng 1 lệnh `make seed-history`; sau đó `simulate_day` chạy tiếp từng ngày để demo incremental.
> Giả định: "5000-1000 order" trong yêu cầu = 5.000–10.000 order/tháng. Báo lại nếu sai.

---

## 5. Mô hình Data Warehouse (DWH — Star Schema)

### 5.1 Dimension

| Dimension | SCD | Business key | Thuộc tính theo dõi lịch sử (SCD2) | Thuộc tính ghi đè (SCD1) |
|-----------|-----|--------------|-----------------------------------|--------------------------|
| `DIM_CUSTOMER` | **2** | customer_id | segment, city/region, status | email, phone (sửa lỗi) |
| `DIM_PRODUCT` | **2** (+1) | product_id | category, list_price, supplier | name/description (typo) |
| `DIM_EMPLOYEE` | 2 | employee_id | title, store, manager | name |
| `DIM_STORE` | **1** | store_id | — | tất cả |
| `DIM_PROMOTION` | **1** | promo_id | — | tất cả |
| `DIM_PAYMENT_METHOD` | 0 | method | — | — |
| `DIM_DATE` | 0 | date_key (YYYYMMDD) | — | — (sinh bằng PL/SQL, 2015–2035, có fiscal, weekend, holiday flag) |
| `DIM_ORDER_STATUS` / junk | 0 | status | — | — |

Cột chuẩn của dim SCD2: `<dim>_key` (surrogate, sequence/identity), `<business_key>`, `row_hash`, `effective_from`, `effective_to` (`9999-12-31` cho current), `is_current`, `version_no`, `etl_batch_id_insert`, `etl_batch_id_update`, `created_ts`, `updated_ts`.
Mỗi dim có **unknown member** (`key = -1`, "Unknown") và **not applicable** (`-2`) để xử lý FK null/late-arriving.

### 5.2 Fact

| Fact | Grain | Measures | Loại |
|------|-------|----------|------|
| `FACT_SALES` | 1 dòng / order_item | quantity, gross_amount, discount_amount, net_amount, cost_amount, margin | Transaction |
| `FACT_ORDER` | 1 dòng / order | item_count, order_total, shipping_fee, paid_amount | Transaction (header-level) |
| `FACT_DAILY_SALES_SNAPSHOT` | ngày × store × category | units, revenue, order_count | Periodic snapshot |
| `FACT_ORDER_FULFILLMENT` *(optional)* | 1 dòng / order | order_ts → paid_ts → shipped_ts → delivered_ts + lag days | Accumulating snapshot |

- FK facts → surrogate key của dim **tại thời điểm giao dịch** (lookup theo `order_ts BETWEEN effective_from AND effective_to`).
- Degenerate dimension: `order_id`, `order_item_id` giữ trong fact.
- Fact load: incremental (watermark `updated_at`), **idempotent** (MERGE theo business key), xử lý cancel/return theo mục 5.4.
- Partition `FACT_SALES` theo `order_date_key` (range-interval theo tháng); bitmap index cho FK dims (nếu Free hỗ trợ).

### 5.3 SCD implementation (trọng tâm học PL/SQL)
**Type 1:** `MERGE INTO dim USING stg ON (bk) WHEN MATCHED THEN UPDATE ... WHERE row_hash <> src_hash WHEN NOT MATCHED THEN INSERT`.

**Type 2** (2 bước trong 1 transaction):
1. Expire: `UPDATE dim SET effective_to = :load_ts - 1 sec, is_current='N' WHERE bk IN (changed) AND is_current='Y'`.
2. Insert version mới: `effective_from = :load_ts`, `version_no = prev + 1`, `is_current='Y'`.
- Phát hiện thay đổi bằng `STANDARD_HASH` trên danh sách cột SCD2 (`row_hash_scd2`) và SCD1 (`row_hash_scd1`) tách riêng → dim hybrid (1+2).
- Xử lý: record bị xóa ở nguồn (soft-delete → đóng version hoặc flag `is_deleted`), thay đổi nhiều lần trong 1 batch (lấy bản mới nhất, hoặc replay theo `updated_at`), chạy lại cùng batch (idempotent), late-arriving dimension (inferred member → cập nhật khi nguồn về).
- Package generic `pkg_scd` nhận metadata (tên dim, BK, cột SCD1, cột SCD2) và sinh **dynamic SQL** (`EXECUTE IMMEDIATE` / `DBMS_SQL`) — vừa học dynamic SQL, vừa tránh lặp code. Bản viết tay cho `DIM_CUSTOMER` làm baseline so sánh.
- SCD2 **chỉ** áp dụng cho `DIM_CUSTOMER`, `DIM_PRODUCT`, `DIM_EMPLOYEE` (đã chốt). Các dim còn lại là SCD1 hoặc Type 0.

### 5.4 Cancel / Return trong fact (giải thích + đề xuất)

Tình huống: ngày 10/03 khách mua 2 sản phẩm = 200$. Ngày 15/03 đơn bị cancel (hoặc khách trả hàng). Fact phải phản ánh thế nào?

| | **A. Update tại chỗ** | **B. Dòng điều chỉnh (đề xuất)** |
|---|---|---|
| Cách làm | Sửa dòng cũ: `status='CANCELLED'`, hoặc `net_amount=0` | Giữ nguyên dòng bán gốc, **thêm dòng mới** `transaction_type='CANCEL'` với measures **âm** (−200$), `date_key` = ngày 15/03 |
| Doanh thu 10/03 | Biến mất (sửa ngược quá khứ) | Vẫn 200$ (đúng như báo cáo đã phát hành lúc đó) |
| Doanh thu 15/03 | Không thấy gì | −200$ → thấy rõ "ngày nào mất doanh thu" |
| Doanh thu ròng tháng | Đúng | Đúng (`SUM` gồm cả dòng âm) |
| Audit / báo cáo cũ | Số liệu quá khứ thay đổi, khó đối soát | Fact append-only, đối soát dễ, không đổi lịch sử |
| Độ phức tạp ETL | Thấp (MERGE update) | Cao hơn (phát hiện đổi trạng thái, sinh dòng đối ứng đúng 1 lần, idempotent) |
| Truy vấn | Phải lọc status | Có thể `SUM` trực tiếp; lọc `transaction_type` khi cần |

**Đề xuất B**: `FACT_SALES` có `transaction_type` (`SALE`/`CANCEL`/`RETURN`), `original_order_item_id`; ETL phát hiện order đổi status sang CANCELLED/RETURNED ở STG → chèn dòng âm (kiểm tra chưa tồn tại để rerun an toàn). B học được nhiều PL/SQL/ETL hơn và là cách enterprise thường dùng. A đơn giản hơn nếu muốn bắt đầu nhẹ.
→ **Đã chốt: B.**

---

## 6. ETL Design

### 6.1 Luồng
```mermaid
flowchart TD
  A[Start batch<br/>pkg_etl_ctl.start_batch] --> B[Extract SRC→STG<br/>incremental/full]
  B --> C{DQ PRE<br/>STG rules}
  C -- FATAL --> X[Abort + alert]
  C -- pass/warn --> D[Transform dims<br/>SCD1/SCD2]
  D --> E[Transform facts<br/>surrogate key lookup]
  E --> F{DQ POST<br/>DWH rules + reconciliation}
  F -- FATAL --> X
  F -- pass/warn --> G[Refresh MART / MV]
  G --> H[Gather stats + End batch]
```

### 6.2 PL/SQL packages (dự kiến)

| Package | Trách nhiệm | Kỹ thuật PL/SQL luyện tập |
|---------|-------------|----------------------------|
| `pkg_etl_ctl` | start/end batch, step tracking, watermark, retry/restart | records, `AUTONOMOUS_TRANSACTION`, constants |
| `pkg_etl_log` | log level (DEBUG/INFO/WARN/ERROR), error stack | `DBMS_UTILITY.FORMAT_ERROR_BACKTRACE`, autonomous tx |
| `pkg_etl_exceptions` | custom exceptions + error codes | `PRAGMA EXCEPTION_INIT`, `RAISE_APPLICATION_ERROR` |
| `pkg_stg_load` | SRC→STG (full/incremental) | `BULK COLLECT … LIMIT`, `FORALL … SAVE EXCEPTIONS`, direct-path `INSERT /*+ APPEND */` |
| `pkg_dq` | chạy rule, ghi kết quả, gate | dynamic SQL, `REF CURSOR`, collections |
| `pkg_scd` | generic SCD1/SCD2 | dynamic SQL, `MERGE`, hash, `DBMS_SQL` |
| `pkg_dim_*` | load từng dim (`customer`, `product`, …) | gọi `pkg_scd`, record/type |
| `pkg_dim_date` | sinh dim_date | `CONNECT BY LEVEL`, hàm ngày |
| `pkg_fact_sales` … | load fact + lookup SK | analytic functions, `LOG ERRORS INTO` |
| `pkg_mart` | refresh aggregates/MV | `DBMS_MVIEW`, partition exchange |
| `pkg_etl_orchestrator` | điều phối end-to-end, chạy theo business date, backfill | procedure chaining, exception handling |
| `pkg_utils` | helper (hash, date, string, assert) | deterministic/result_cache functions, pipelined functions |
| `pkg_data_gen` | sinh data (mục 4.1) | `DBMS_RANDOM`, collections |

Chuẩn: mỗi package có spec rõ ràng (public API tối thiểu), constants/types trong spec, body có header comment, không `COMMIT` rải rác (commit ở orchestrator/step boundary).

### 6.3 Incremental & rerun
- Bảng `ETL.WATERMARK(table_name, last_value, last_batch_id)`; extract `WHERE updated_at > :wm - overlap` (overlap nhỏ để chịu trễ), dedup bằng MERGE.
- **Restartable:** step đã `SUCCESS` trong batch thì bỏ qua khi chạy lại; step `FAILED` chạy lại từ đó.
- **Backfill/reprocess** theo khoảng ngày: `pkg_etl_orchestrator.run(p_from_date, p_to_date, p_mode => 'INCREMENTAL'|'FULL')`.
- **Concurrency guard:** `DBMS_LOCK` (hoặc bảng lock) để không chạy 2 batch đồng thời.
- **Scheduling & chạy pipeline (đã chốt):** dùng **`DBMS_SCHEDULER`** — scheduler gốc của Oracle, chạy ngay trong DB nên toàn bộ pipeline vẫn là PL/SQL, không cần cài thêm tool.
  - `JOB_ETL_DAILY`: `repeat_interval => 'FREQ=DAILY;BYHOUR=2;BYMINUTE=0'`, gọi `pkg_etl_orchestrator.run`.
  - Dùng **Scheduler Chain** (`DBMS_SCHEDULER.CREATE_CHAIN`) cho các bước: `extract → dq_pre → dims → facts → dq_post → mart`, rẽ nhánh theo kết quả (lỗi → step alert/abort). Cũng là bài học riêng về chain/program/rules.
  - Job `JOB_DQ_SCORECARD` (tổng hợp DQ) và `JOB_PURGE_LOG` (dọn log) chạy riêng.
  - Giám sát qua `USER_SCHEDULER_JOB_RUN_DETAILS` + bảng `ETL.BATCH_RUN`.
  - Chạy tay khi học/debug: `make etl` (gọi orchestrator qua sqlplus) hoặc `EXEC pkg_etl_orchestrator.run(...)` trong DBeaver; `make job-enable/job-disable` bật tắt schedule. Vì data là giả lập, mặc định job **tắt**; backfill chạy tay.
  - Không dùng cron/Airflow (đã loại).

### 6.4 Xử lý lỗi
- Row-level: `LOG ERRORS INTO ETL.ERR_<table>` / `SAVE EXCEPTIONS` → reject, không dừng batch (trong ngưỡng).
- Batch-level: vượt ngưỡng reject hoặc DQ FATAL → rollback step, ghi `batch_run.status='FAILED'`, dừng.

---

## 7. Data Quality Framework

### 7.1 Thiết kế (table-driven)
- `DQ.RULE`: `rule_id, rule_code, layer (SRC/STG/DWH/MART), phase (PRE/POST), target_table, target_column, rule_type, rule_sql/expression, severity (INFO/WARN/ERROR/FATAL), threshold_pct, is_active, owner, description`.
- `DQ.RULE_RUN`: mỗi lần chạy rule gắn `batch_id`.
- `DQ.RESULT`: `rule_id, batch_id, rows_checked, rows_failed, fail_pct, status (PASS/WARN/FAIL), run_ts, duration`.
- `DQ.REJECT_ROW`: mẫu dòng lỗi (key + giá trị + lý do), giới hạn N dòng/rule.
- `pkg_dq.run_phase(p_batch_id, p_phase)` → thực thi tất cả rule active; trả `GATE_PASS/GATE_FAIL`.
- Rule type: `NOT_NULL, UNIQUE, RANGE, DOMAIN (in-list), REGEX/FORMAT, REFERENTIAL, ROW_COUNT, FRESHNESS, RECONCILE, CUSTOM_SQL`.
- Thêm rule mới = `INSERT` 1 dòng vào `DQ.RULE` (không đổi code) → vừa dùng cho enterprise governance.

### 7.2 DQ trước transform (SRC → STG, `phase = PRE`)
| Nhóm | Ví dụ rule |
|------|-----------|
| Completeness | email/customer_id NOT NULL; order phải có ≥ 1 item |
| Validity | `unit_price > 0`, `quantity BETWEEN 1 AND 1000`, email regex, status ∈ domain, `order_ts <= SYSDATE` |
| Uniqueness | PK STG không trùng; email khách hàng trùng (WARN) |
| Referential | order.customer_id tồn tại; order_item.product_id tồn tại |
| Consistency | `order_total = Σ(item amount)`; `delivered_ts >= shipped_ts` |
| Volume | row count SRC vs STG khớp; số dòng mới trong ngày không lệch > X% so với trung bình 7 ngày |
| Freshness | `MAX(updated_at)` không cũ hơn N giờ |
| Schema | cột/kiểu dữ liệu STG khớp metadata kỳ vọng |

Hành vi: dòng vi phạm mức ERROR → **quarantine** (đẩy `REJECT`, loại khỏi luồng transform); FATAL (vd. count mismatch, > 5% reject) → dừng batch.

### 7.3 DQ sau transform (STG → DWH → MART, `phase = POST`)
| Nhóm | Ví dụ rule |
|------|-----------|
| Reconciliation | `COUNT(STG order_item) = COUNT(FACT_SALES)` + số bị reject; `SUM(net_amount)` STG vs FACT (sai số 0) |
| Referential integrity | mọi FK của fact tồn tại trong dim (kể cả `-1`); tỉ lệ unknown member < ngưỡng |
| SCD integrity | mỗi BK có **đúng 1** `is_current='Y'`; không overlap/gap giữa các version; `effective_from < effective_to`; `version_no` liên tục |
| Dimension | surrogate key unique; BK unique trong nhóm current |
| Fact | không duplicate grain; measures không âm (trừ return); `margin = net - cost` |
| Mart | tổng MART = tổng FACT theo ngày; MV fresh |
| Trend | revenue ngày vs trung bình → cảnh báo bất thường (z-score đơn giản) |

### 7.4 Báo cáo DQ
- View `DQ.V_LATEST_SCORECARD` (pass rate theo layer/table), `V_DQ_TREND`; export dùng DBeaver.

---

## 8. Cấu trúc thư mục codebase

```
oracle_dw/
├── PLAN.md                       # tài liệu này
├── PLAN_MAINTAIN.md              # plan riêng: maintain / enterprise
├── README.md                     # quickstart
├── Makefile                      # up/down/build/seed/etl/test/reset
├── docker-compose.yml
├── .env.example
├── .gitignore  .editorconfig
├── docker/
│   └── init/                     # chạy lần đầu (gvenzl initdb.d)
│       ├── 01_create_users.sql   # SRC, STG, DWH, MART, ETL, DQ + grants
├── db/
│   ├── migrations/               # đánh số, chạy tuần tự, ghi schema_version
│   │   ├── 000_etl_framework/
│   │   ├── 100_src/              # tables, constraints, triggers, sequences
│   │   ├── 200_stg/
│   │   ├── 300_dwh/              # dims, facts, indexes, partitions
│   │   ├── 400_mart/
│   │   └── 500_dq/
│   ├── packages/                 # *.pks / *.pkb  (một package một cặp file)
│   │   ├── etl/  stg/  dq/  dwh/  mart/  gen/  common/
│   ├── views/
│   ├── jobs/                     # DBMS_SCHEDULER
│   ├── seeds/                    # dq_rule seed, dim_payment_method, config
│   └── tests/                    # unit_tests.sql, verify_pipeline.sql
├── scripts/                      # build.sh, run_sql.sh, reset.sh, run_tests.sh
├── docs/
│   ├── architecture.md           # layer, data flow
│   ├── data-model.md             # ERD (mermaid), data dictionary
│   ├── etl-design.md  dq-framework.md  scd-design.md
│   ├── coding-standards.md       # naming, formatting, error handling
│   ├── runbook.md                # vận hành, xử lý lỗi, restart
│   ├── learning-path.md          # bài tập theo phase
│   └── adr/                      # architecture decision records
└── .github/workflows/ci.yml
```

### 8.1 Naming & coding standards
- Table: `UPPER_SNAKE`, số ít (`CUSTOMER`); prefix `DIM_`, `FACT_`, `STG_`/(schema đã nói rõ layer nhưng giữ suffix `_STG` khi cần), `V_` view, `MV_` materialized view, `PKG_` package.
- Biến: `l_` local, `g_` global, `c_` constant, `p_` parameter, `r_` record, `t_` type, `e_` exception, `cur_` cursor.
- Mọi bảng có audit columns; mọi package có `gc_package_name` dùng cho log.
- Không dùng `SELECT *` trong code ETL; không `WHEN OTHERS THEN NULL`; bind variable; `%TYPE/%ROWTYPE`.
- Mỗi file đầu có header: mục đích, tác giả, ngày, lịch sử thay đổi.

---

## 9. Testing

- **Unit test PL/SQL thuần**: unit test cho `pkg_scd` (SCD1/SCD2: insert mới, thay đổi, không đổi, multi-change, rerun), `pkg_dq` (từng rule type), `pkg_utils`, transform logic (SK lookup, unknown member).
- **Integration test** (script): reset → seed → chạy N ngày `simulate_day` + ETL → assert: row count, scorecard DQ, SCD integrity.
- **Regression dataset nhỏ, cố định (seed)** cho test; dataset lớn cho thử performance.
- `make test` chạy trong container, xuất JUnit/coverage report cho CI.

---

## 10. Lộ trình triển khai (phases + acceptance)

| Phase | Nội dung | Acceptance criteria |
|-------|----------|--------------------|
| **0. Foundation** | docker-compose, users/schemas, Makefile, migration runner, `schema_version`, `make info` (in connection info) | `make up` → bạn tự connect DBeaver bằng info được in ra thành công; `make test` chạy được test mẫu |
| **1. Source & data gen** | DDL SRC, generator, simulate_day, dirty data | `make seed` tạo dataset; chạy lại cùng seed ra cùng kết quả |
| **2. ETL framework** | `pkg_etl_ctl/log/exceptions`, watermark, lock | 1 batch giả chạy, log đủ step, restart đúng |
| **3. Staging** | DDL STG, `pkg_stg_load` full + incremental | Count SRC = STG; incremental chỉ lấy delta |
| **4. DQ framework** | tables, `pkg_dq`, rule seed PRE, quarantine, gate | Dirty data bị bắt đúng rule; FATAL dừng pipeline |
| **5. Dimensions** | `DIM_DATE`, `DIM_STORE/PROMOTION` (SCD1), `DIM_CUSTOMER/PRODUCT/EMPLOYEE` (SCD2), `pkg_scd` generic | Test SCD1/SCD2 pass; unknown member có sẵn |
| **6. Facts** | `FACT_SALES/ORDER`, SK lookup theo thời điểm, late-arriving, partition | Reconciliation khớp 100%; đổi giá sản phẩm → fact cũ giữ SK version cũ |
| **7. DQ post & recon** | rule POST, SCD integrity, scorecard view | Scorecard xanh trên dataset sạch, đỏ khi inject lỗi |
| **8. Mart** | aggregates, MV, `FACT_DAILY_SALES_SNAPSHOT` | Tổng mart = tổng fact |
| **9. Orchestration** | orchestrator, backfill, scheduler job, concurrency guard | Chạy 30 ngày liên tiếp end-to-end, rerun idempotent |
| **10. Maintain & hardening** | thực hiện theo [PLAN_MAINTAIN.md](PLAN_MAINTAIN.md) (sau khi Phase 0–9 xong) | CI xanh; docs hoàn chỉnh |

Mỗi phase kết thúc bằng: code + test + doc + tick checklist trong `docs/learning-path.md` (kèm bài tập tự luyện).

---

## 11. Maintain & Enterprise

Tách thành plan riêng: **[PLAN_MAINTAIN.md](PLAN_MAINTAIN.md)** (thực hiện sau Phase 9). Không có hạng mục mở rộng nào khác ngoài plan này.

---

## 12. Rủi ro & lưu ý
| Rủi ro | Giảm thiểu |
|--------|-----------|
| Free edition giới hạn tài nguyên/tính năng | Volume cấu hình được; xác minh tính năng ở Phase 0, ghi vào ADR |
| Scope quá rộng | Làm theo phase, mỗi phase có acceptance |
| `pkg_scd` generic quá phức tạp | Viết bản tay `DIM_CUSTOMER` trước, rồi refactor thành generic |
| Backfill 12 tháng chạy chậm | Dùng bulk/set-based, direct-path insert; đo ở Phase 1 |
| Data random khó debug | Seed cố định, dataset regression nhỏ cho test |

---

## 13. Quyết định đã chốt

| # | Chủ đề | Quyết định |
|---|--------|-----------|
| 1 | Oracle image | `gvenzl/oracle-free:23-slim` |
| 2 | DBeaver | Đã cài; chỉ cung cấp connection info (`make info`) |
| 3 | Scheduler | `DBMS_SCHEDULER` (job + chain), chạy tay qua `make etl` |
| 4 | Layer | 4 layer: SRC / STG / DWH / MART (+ ETL, DQ) |
| 5 | SCD2 | Chỉ `DIM_CUSTOMER`, `DIM_PRODUCT`, `DIM_EMPLOYEE`; còn lại SCD1/Type 0 |
| 6 | Migration | Script đánh số tự viết |
| 7 | Unit test | PL/SQL thuần (utPLSQL không tương thích image) |
| 8 | Ngôn ngữ | Code & comment tiếng Anh, docs tiếng Việt |
| 9 | Volume | 12 tháng, ~5.000–10.000 order/tháng |
| 10 | Maintain/enterprise | Plan riêng `PLAN_MAINTAIN.md` |
| 11 | Cancel/Return | **B** — dòng điều chỉnh âm, fact append-only |
| 12 | Mở rộng (ODS, Data Vault, đa nguồn, CDC, BI…) | Không thực hiện |

## 14. Còn chờ chốt
1. Xác nhận giả định volume: 5.000–10.000 order/tháng (mục 4.1).
