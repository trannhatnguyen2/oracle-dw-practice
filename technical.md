# Technical Guide — Oracle DW Learning Project

Tài liệu giải thích **kỹ thuật** của codebase: khái niệm Oracle/PL/SQL, cách các cơ chế (SCD, hash, load dim/fact, chạy pipeline) hoạt động, và bản đồ từng file.
Đọc kèm: [step-by-step.md](step-by-step.md) (các bước đã chạy), [docs/](docs/) (thiết kế), [PLAN.md](PLAN.md).

> Các sơ đồ dùng **Mermaid** (GitHub, VS Code với extension Markdown Mermaid, hoặc preview của Claude đều render được).

## Mục lục
1. [Bản đồ tổng quan & luồng chạy](#1-bản-đồ-tổng-quan--luồng-chạy)
2. [Bản đồ file: chức năng từng file](#2-bản-đồ-file-chức-năng-từng-file)
3. [Khái niệm Oracle / PL/SQL](#3-khái-niệm-oracle--plsql)
4. [Hàm & tính năng Oracle được dùng](#4-hàm--tính-năng-oracle-được-dùng)
5. [Hash value (`STANDARD_HASH`)](#5-hash-value-standard_hash)
6. [Cơ chế load SCD (`pkg_scd`)](#6-cơ-chế-load-scd-pkg_scd)
7. [Cơ chế load Dimension](#7-cơ-chế-load-dimension)
8. [Cơ chế load Fact](#8-cơ-chế-load-fact)
9. [Cơ chế chạy pipeline (orchestrator, lock, watermark, scheduler)](#9-cơ-chế-chạy-pipeline)
10. [Data Quality engine](#10-data-quality-engine)
11. [Giải thích chi tiết Bước 9 (test tình huống lỗi)](#11-giải-thích-chi-tiết-bước-9--test-tình-huống-lỗi)

---

## 1. Bản đồ tổng quan & luồng chạy

### 1.1 Luồng dữ liệu giữa các layer

```mermaid
flowchart LR
  subgraph SRC["SRC (OLTP giả lập)"]
    gen["pkg_data_gen<br/>init_master / simulate_day / inject_dirty_data"]
    clock["pkg_clock<br/>đồng hồ giả lập"]
    srct[("12 bảng: customer, product,<br/>orders, order_item, payment, ...")]
    gen --> srct
    clock -. "thời gian" .-> gen
  end
  subgraph STG["STG (staging)"]
    stgl["pkg_stg_load<br/>TRUNCATE + INSERT delta"]
    stgt[("stg_* + stg_batch_id,<br/>stg_load_ts, dq_status")]
    stgv["V_DIM_* views"]
    stgl --> stgt --> stgv
  end
  subgraph DQ["DQ (cross-cutting)"]
    dqp["pkg_dq<br/>run_phase PRE / POST"]
    dqt[("rule, result, reject_row")]
    dqp --- dqt
  end
  subgraph DWH["DWH (Kimball star)"]
    dl["pkg_dim_load.load_all"]
    scd["pkg_scd.load_dim<br/>(SCD1 + SCD2 generic)"]
    dims[("DIM_* + unknown member -1")]
    fl["pkg_fact_load.load_all"]
    facts[("FACT_ORDER, FACT_SALES,<br/>FACT_DAILY_SALES_SNAPSHOT")]
    dl --> scd --> dims
    fl --> facts
    dims -- "lookup point-in-time" --> fl
  end
  subgraph MART["MART"]
    mart["pkg_mart.refresh_all"]
    mvs[("MV_SALES_DAILY,<br/>MV_SALES_MONTHLY_CATEGORY,<br/>MV_CUSTOMER_COHORT")]
    mart --> mvs
  end
  srct -- "updated_at > watermark" --> stgl
  stgt -. "kiểm tra / quarantine" .-> dqp
  stgv -- "nguồn của dim" --> scd
  stgt -- "dq_status = VALID" --> fl
  facts --> mart
  facts -. "reconcile" .-> dqp
  mvs -. "reconcile" .-> dqp
```

### 1.2 Luồng điều khiển một batch (orchestrator)

```mermaid
flowchart TD
  start(["pkg_etl_orchestrator.run(as_of, mode)"]) --> lock["pkg_etl_ctl.acquire_lock<br/>(DBMS_LOCK, không chờ)"]
  lock -->|busy| e1["ORA-20001 lock busy"]
  lock -->|ok| sb["start_batch → batch_run (RUNNING)<br/>hoặc reopen_batch khi resume"]
  sb --> ph1
  subgraph PH["8 phase — mỗi phase: skip nếu đã SUCCESS · COMMIT khi xong · ROLLBACK khi lỗi"]
    ph1["EXTRACT<br/>pkg_stg_load"] --> ph2["DQ_PRE<br/>pkg_dq (gate)"]
    ph2 --> ph3["DIMS<br/>pkg_dim_load → pkg_scd"]
    ph3 --> ph4["FACTS<br/>pkg_fact_load"]
    ph4 --> ph5["DQ_POST<br/>pkg_dq (gate)"]
    ph5 --> ph6["MART<br/>pkg_mart"]
    ph6 --> ph7["DQ_MART<br/>pkg_dq (gate)"]
    ph7 --> ph8["FINALIZE<br/>set_watermark 12 bảng"]
  end
  ph2 -->|FATAL fail| gate["ORA-20010 → batch DQ_FAILED<br/>watermark KHÔNG tiến"]
  ph5 -->|FATAL fail| gate
  ph7 -->|FATAL fail| gate
  ph8 --> ok["end_batch SUCCESS → release_lock"]
  gate --> rel["release_lock → RAISE"]
```

### 1.3 Luồng gọi package (ai gọi ai)

```mermaid
flowchart TD
  makefile["Makefile / scripts/*.sh"] -->|sqlplus| entry
  entry{{"entry points"}}
  entry --> replay["pkg_etl_replay.run_history"]
  entry --> jobs["pkg_etl_jobs.run_now (DBMS_SCHEDULER chain)"]
  entry --> orch["pkg_etl_orchestrator.run"]
  replay --> gen["src.pkg_data_gen"]
  replay --> orch
  jobs --> orch2["pkg_etl_orchestrator.run_phase"]
  orch --> stgl["stg.pkg_stg_load"]
  orch --> dqp["dq.pkg_dq"]
  orch --> dimload["dwh.pkg_dim_load"]
  orch --> factload["dwh.pkg_fact_load"]
  orch --> martp["mart.pkg_mart"]
  orch2 --> stgl & dqp & dimload & factload & martp
  dimload --> scd["dwh.pkg_scd"]
  scd --> utils["etl.pkg_utils (split_list, sql_date_literal)"]
  dqp --> utils
  orch & stgl & dqp & scd & factload & martp --> logp["etl.pkg_etl_log (autonomous log)"]
  orch --> ctl["etl.pkg_etl_ctl (batch, watermark, lock)"]
  logp --> logt[("ETL.EVENT_LOG / STEP_LOG")]
  ctl --> ctlt[("ETL.BATCH_RUN / WATERMARK")]
  scd --> cfg[("ETL.SCD_CONFIG")]
```

### 1.4 Luồng build / triển khai (từ DB trống)

```mermaid
flowchart LR
  up["make up<br/>docker-compose + docker/init/01_create_users.sh<br/>tạo 6 user"] --> mig["make migrate<br/>scripts/migrate.sh versioned<br/>000…500 (checksum)"]
  mig --> pk["make packages<br/>scripts/build_packages.sh<br/>theo build_order.txt"]
  pk --> sd["make seeds<br/>migrate.sh repeatable<br/>R100…R120"]
  sd --> hist["make seed-history<br/>pkg_etl_replay.run_history<br/>365 batch"]
  hist --> ver["make verify (44 check)<br/>make test (61 assert)"]
```

---

## 2. Bản đồ file: chức năng từng file

### 2.1 Hạ tầng & script

| File | Chức năng |
|------|-----------|
| `docker-compose.yml` | Chạy container `gvenzl/oracle-free:23-slim`, volume persist, healthcheck, mount thư mục project vào `/workspace`. |
| `docker/init/01_create_users.sh` | Chạy 1 lần khi DB khởi tạo lần đầu: tạo 6 user/schema `SRC, STG, DWH, MART, DQ, ETL` và grant nền. |
| `.env` / `.env.example` | Mật khẩu & cổng (dev). `.env` không commit. |
| `Makefile` | Điểm vào cho người dùng: `up, down, reset, reset-db, info, migrate, packages, seeds, build, sqlplus, seed-history, etl, dirty, job-enable, job-disable, verify, test, logs`. |
| `scripts/lib.sh` | Hàm dùng chung: `run_sql`, `run_file`, `query_value` (gọi `sqlplus` trong container). |
| `scripts/migrate.sh` | Migration runner: `NNN_` chạy 1 lần + kiểm checksum; `RNNN_` chạy lại khi nội dung đổi. Ghi `ETL.SCHEMA_VERSION`. |
| `scripts/build_packages.sh` | Compile package theo `build_order.txt`, recompile object INVALID, **fail nếu còn lỗi**. |
| `scripts/reset_db.sh` | DROP 6 user → tạo lại → migrate → packages → seeds. |
| `scripts/run_plsql.sh`, `run_sql_file.sh` | Chạy 1 khối PL/SQL hoặc file `.sql` với user chỉ định. |
| `scripts/seed_history_bg.sh` | Chạy `run_history` nền (12 tháng), ghi log vào `tmp/seed_history.log`. |
| `scripts/verify.sh`, `run_tests.sh` | Chạy `db/tests/verify_pipeline.sql` / `unit_tests.sql` và kiểm kết quả. |
| `scripts/info.sh` | In thông tin kết nối cho DBeaver. |
| `.github/workflows/ci.yml` | CI: Oracle service container → build → test. |

### 2.2 Migration (`db/migrations/`)
Tên file: `NNN_SCHEMA_mô-tả.sql` — token thứ 2 là **user chạy script**.

| File | Nội dung |
|------|----------|
| `000_ETL_framework` | Bảng điều khiển: `BATCH_RUN, STEP_LOG, EVENT_LOG, WATERMARK, CONFIG, SCD_CONFIG, SCHEMA_VERSION` + sequence. |
| `010_ETL_grants` | Grant của ETL cho các schema khác. |
| `090_SRC_clock` | `SRC.PKG_CLOCK` (đồng hồ giả lập) cho trigger audit. |
| `100_SRC_tables` | 12 bảng OLTP + trigger `created_at/updated_at`, index `updated_at`. |
| `150_SRC_grants` | SRC cho STG đọc. |
| `200_STG_tables` / `210_STG_views` / `220_STG_grants` | Bảng staging (cột nguồn + 3 cột kỹ thuật), view `V_DIM_*` làm nguồn cho dimension, grants. |
| `300_DWH_tables` | Dim + fact (sinh tự động): unknown member, unique function index "1 current/BK", `FACT_SALES` interval partition, bitmap index. |
| `350_DWH_grants` | Grant cho DQ/MART đọc DWH. |
| `400_MART_objects` / `410_MART_grants` | 3 materialized view + view báo cáo. |
| `500_DQ_tables` | `RULE, RESULT, REJECT_ROW` + view scorecard. |
| `R100_DQ_rules` | Seed luật DQ (chạy lại khi sửa). |
| `R105_ETL_scd_config` | Cấu hình SCD (cột nào SCD1/SCD2) — **drive `pkg_scd`**. |
| `R110_ETL_dim_date` | Populate `DIM_DATE` 2024–2030. |
| `R120_ETL_jobs` | Tạo scheduler chain/job. |

### 2.3 Package (`db/packages/<schema>/`)
Mỗi package gồm `.pks` (spec) + `.pkb` (body). Thứ tự compile trong `build_order.txt`.

| Schema | Package | Chức năng |
|--------|---------|-----------|
| ETL | `pkg_etl_exceptions` | Hằng mã lỗi (`gc_lock_busy_code = -20001`, `gc_dq_gate_code = -20010`, `gc_bad_param_code`…). Chỉ có spec. |
| ETL | `pkg_etl_log` | Ghi log **autonomous transaction** (`info/warn/error`, `start_step/end_step`) → log không mất khi rollback. |
| ETL | `pkg_utils` | Tiện ích: `date_key`, `sql_date_literal`, `split_list`. |
| ETL | `pkg_etl_ctl` | Lock (`DBMS_LOCK`), vòng đời batch, watermark, `step_succeeded` (cho resume). |
| ETL | `pkg_etl_orchestrator` | Chạy 8 phase, gate DQ, resume, `run` / `run_phase`. |
| ETL | `pkg_etl_replay` | `run_history`: mô phỏng từng ngày rồi chạy ETL cho ngày đó. |
| ETL | `pkg_etl_jobs` | Tạo/enable/disable/chạy `DBMS_SCHEDULER` chain. |
| SRC | `pkg_data_gen` | Sinh dữ liệu: `init_master`, `simulate_day`, `inject_dirty_data` (deterministic theo seed). |
| STG | `pkg_stg_load` | Extract: truncate + insert delta theo watermark (hoặc full). |
| DQ | `pkg_dq` | Engine luật DQ (PREDICATE/METRIC), quarantine, gate. |
| DWH | `pkg_scd` | Loader SCD1/SCD2 **generic** (dynamic SQL, theo `SCD_CONFIG`). |
| DWH | `pkg_dim_load` | Lặp qua `SCD_CONFIG` gọi `pkg_scd.load_dim`. |
| DWH | `pkg_dim_date` | Populate `DIM_DATE`. |
| DWH | `pkg_fact_load` | Load `FACT_ORDER`, `FACT_SALES` (SALE + adjustment), snapshot. |
| MART | `pkg_mart` | Refresh 3 materialized view. |
| (mỗi schema) | `grants.sql` | Grant EXECUTE cho package sau khi compile (chạy sau package tương ứng). |

### 2.4 Test
| File | Chức năng |
|------|-----------|
| `db/tests/verify_pipeline.sql` | 44 check tích hợp trên dữ liệu 12 tháng (đối soát, SCD, point-in-time, DQ, idempotent). |
| `db/tests/unit_tests.sql` | 61 assertion PL/SQL thuần (`pkg_utils`, `pkg_etl_ctl/log`, `pkg_scd`, `pkg_dq`, generator). |

---

## 3. Khái niệm Oracle / PL/SQL

| Khái niệm | Giải thích |
|-----------|-----------|
| **PL/SQL** | Ngôn ngữ thủ tục của Oracle chạy *trong* database (biến, vòng lặp, exception + SQL). Logic gần dữ liệu, ít round-trip. |
| **Schema / User** | Trong Oracle, 1 user = 1 schema (tập object cùng chủ). Dự án dùng 6 schema để tách layer và phân quyền. |
| **PDB (`FREEPDB1`)** | Pluggable database: DB con trong container DB. Ứng dụng kết nối vào PDB, không vào CDB root. |
| **Package** | Gói chứa nhiều procedure/function/biến/hằng liên quan. Ưu điểm: gom nhóm, **private** (chỉ trong body) vs **public** (trong spec), biến package giữ trạng thái trong session, load 1 lần vào memory. |
| **`.pks`** | *Package Specification* — phần **khai báo/giao diện** public: chữ ký procedure/function, hằng, kiểu. Người gọi chỉ thấy phần này. |
| **`.pkb`** | *Package Body* — phần **cài đặt** + khai báo private. Sửa body **không** làm INVALID các object phụ thuộc spec (chỉ sửa spec mới gây). Vì thế `build_order.txt` compile spec trước body. |
| **Procedure vs Function** | Procedure thực hiện hành động (có thể `OUT`); function trả giá trị, dùng được trong SQL nếu không có side-effect (và là *public* — hàm private không gọi được từ SQL: lỗi `PLS-00231`). |
| **`CREATE OR REPLACE`** | Compile lại object mà không cần DROP; quyền đã grant được giữ. |
| **Anonymous block** | `DECLARE … BEGIN … END;` — khối không tên, dùng cho script/test. |
| **`%ROWTYPE` / `%TYPE`** | Kiểu suy ra từ cấu trúc bảng/cột (`etl.batch_run%ROWTYPE`) — tự đồng bộ khi bảng đổi. |
| **Exception** | `RAISE_APPLICATION_ERROR(-20xxx, msg)` ném lỗi tự định nghĩa (-20000…-20999). `EXCEPTION WHEN OTHERS THEN … RAISE;` để log rồi ném lại. |
| **`PRAGMA AUTONOMOUS_TRANSACTION`** | Chạy procedure trong transaction **riêng**: `COMMIT` bên trong không commit giao dịch cha. Dùng cho log/batch status để ghi nhận cả khi cha `ROLLBACK`. |
| **Dynamic SQL (`EXECUTE IMMEDIATE`)** | Dựng câu SQL dạng chuỗi lúc chạy (tên bảng/cột là tham số). Dùng trong `pkg_scd`, `pkg_dq`, `pkg_stg_load`. Dùng **bind variable** (`USING`) cho giá trị; tên object phải nối chuỗi. |
| **Bind variable** | `:b` — giá trị truyền riêng khỏi câu SQL, tránh SQL injection và cho phép dùng lại execution plan (soft parse). |
| **`SYS.ODCIVARCHAR2LIST`** | Collection built-in (VARRAY of VARCHAR2) dùng làm "danh sách tên cột" mà không cần tạo type riêng. |
| **Sequence** | Bộ sinh số tăng dần (`seq_batch_id.NEXTVAL`). |
| **Trigger** | Code tự chạy khi INSERT/UPDATE; ở SRC dùng để gán `created_at/updated_at` theo `SRC.PKG_CLOCK`. |
| **Materialized View (MV)** | Kết quả query lưu thành bảng; `DBMS_MVIEW.REFRESH(method=>'C')` = complete refresh. |
| **Partitioning (interval)** | `FACT_SALES` chia partition theo `date_key`, Oracle tự tạo partition mới khi có dữ liệu mới. Truy vấn theo ngày chỉ đọc partition liên quan (*partition pruning*). |
| **Bitmap index (local)** | Index bitmap cho cột ít giá trị phân biệt (FK dim) trên fact; *local* = 1 index/partition. |
| **Function-based unique index** | `UNIQUE (CASE WHEN is_current='Y' THEN bk END)` — ép "mỗi business key chỉ có 1 dòng current" ở mức DB. |
| **`DBMS_LOCK`** | Khoá ứng dụng (user-defined lock) để chặn 2 pipeline chạy song song. |
| **`DBMS_SCHEDULER`** | Lập lịch job/chain/program trong DB (thay cron). |
| **`MERGE`** | Upsert set-based: `WHEN MATCHED THEN UPDATE … WHEN NOT MATCHED THEN INSERT`. |
| **`/*+ APPEND */`** | Hint *direct-path insert*: ghi thẳng block mới, nhanh hơn cho bulk load (đòi `COMMIT` trước khi đọc lại bảng). |
| **`TRUNCATE`** | DDL xoá toàn bộ nhanh, auto-commit, không rollback. Dùng cho bảng staging (làm lại mỗi batch). |

---

## 4. Hàm & tính năng Oracle được dùng

| Hàm / tính năng | Dùng ở đâu, để làm gì |
|-----------------|-----------------------|
| `STANDARD_HASH(expr, 'SHA256')` | `pkg_scd` — tạo fingerprint 32 byte để phát hiện thay đổi (mục 5). |
| `ORA_HASH(expr, max_bucket, seed)` | `pkg_data_gen` — lấy mẫu **từng dòng** tái lập được: `ORA_HASH(pk, 999999, salt) < p*1e6`. Chỉ dùng được trong SQL (không gọi trực tiếp trong PL/SQL → `SELECT … INTO … FROM dual`). |
| `DBMS_RANDOM.VALUE` | Sinh số ngẫu nhiên. **Bẫy:** trong `WHERE` mà không tham chiếu cột thì chỉ tính 1 lần/câu lệnh. |
| `NVL(x, y)` | Gán `-1` (unknown member) khi lookup dimension không thấy. |
| `GREATEST(a, b)` | Chặn `effective_to` không nhỏ hơn `effective_from` (SCD2). |
| `CASE WHEN … THEN … END` | Phân loại `transaction_type`, điền ngày theo status. |
| `COUNT(CASE WHEN … THEN 1 END)` | Đếm có điều kiện (đếm dòng REJECTED). |
| `TRUNC(date)` | Cắt phần giờ. `date + 1/86400` = cộng 1 giây (DATE tính theo ngày). |
| `TO_CHAR(d,'YYYYMMDD')` → `TO_NUMBER` | Tạo `date_key` (smart key) cho `DIM_DATE`. |
| `REGEXP_SUBSTR` | `split_list` tách chuỗi cột; tách `owner.view`. |
| `LISTAGG` / `||` | Nối chuỗi dựng SQL động. |
| `FETCH FIRST n ROWS ONLY` | Giới hạn mẫu reject row (20 dòng/rule). |
| `RETURNING … INTO` | Lấy `step_id` vừa insert. |
| `SQL%ROWCOUNT` | Số dòng của câu DML vừa chạy → ghi vào log. |
| `DBMS_UTILITY.FORMAT_ERROR_STACK / BACKTRACE` | Lưu stack lỗi vào `EVENT_LOG`. |
| `DBMS_UTILITY.GET_TIME` | Đo thời gian (centisecond) mỗi rule DQ. |
| `DBMS_MVIEW.REFRESH` | Refresh MV (mục 9). |
| `DBMS_SCHEDULER.CREATE_CHAIN / DEFINE_CHAIN_STEP / DEFINE_CHAIN_RULE / CREATE_JOB` | Dựng chain tuần tự có nhánh lỗi. |
| `MIN(x) KEEP (DENSE_RANK FIRST ORDER BY y)` | Lấy giá trị của dòng đầu theo thứ tự (cohort: tháng mua đầu tiên) — tránh scalar subquery (ORA-22818). |
| `INTERVAL` partition, `BITMAP` index, `COMMENT ON` | Tính năng lưu trữ/hiệu năng/tài liệu hoá của DWH. |

---

## 5. Hash value (`STANDARD_HASH`)

**Mục đích:** biết "dòng nguồn có khác dòng đã lưu trong dimension không" mà không phải so sánh từng cột (nhiều cột, có NULL).

**Cách tính** (`pkg_scd.hash_expr`) — nối các cột thành một chuỗi, ngăn bởi `|`, rồi băm SHA-256:

```sql
STANDARD_HASH(
     NVL(TO_CHAR(s.segment),'~') || '|' ||
     NVL(TO_CHAR(s.status),'~')  || '|' ||
     NVL(TO_CHAR(s.city),'~'),
  'SHA256')                                  -- RAW(32)
```

| Chi tiết | Lý do |
|----------|-------|
| `NVL(..., '~')` | `NULL || 'a'` bỏ qua NULL → `(NULL,'a')` và `('a',NULL)` sẽ ra cùng hash. Thay NULL bằng ký tự đánh dấu để phân biệt. |
| Ngăn cách `\|` | Tránh va chạm kiểu `('ab','c')` vs `('a','bc')`. |
| Cột `DATE` → `TO_CHAR(..,'YYYYMMDDHH24MISS')` | Hash không phụ thuộc `NLS_DATE_FORMAT` của session. |
| SHA-256 | Xác suất va chạm coi như bằng 0; `RAW(32)` gọn khi lưu. |
| **Hai hash tách riêng** | `row_hash_scd1` (cột ghi đè) và `row_hash_scd2` (cột theo dõi lịch sử). Nhờ vậy đổi thuộc tính SCD1 không tạo version mới, còn đổi thuộc tính SCD2 thì có. |

Hash được **lưu trong dimension**, mỗi batch chỉ tính lại hash từ nguồn và so sánh `<>` với hash đã lưu.

---

## 6. Cơ chế load SCD (`pkg_scd`)

### 6.1 Khái niệm
| Loại | Hành vi | Ví dụ |
|------|---------|-------|
| **SCD1** | **Ghi đè** giá trị, không giữ lịch sử. | Sửa lỗi chính tả tên, đổi email/phone. |
| **SCD2** | Giữ **nhiều version**: đóng dòng cũ, thêm dòng mới. | Khách đổi `segment`/địa chỉ; sản phẩm đổi `list_price`/category. |
| **Hybrid** | Một dimension có cả cột SCD1 và SCD2 (customer, product, employee). | |

Cột kỹ thuật SCD2: `effective_from`, `effective_to` (`9999-12-31` nếu current), `is_current` (`Y/N`), `version_no`, `row_hash_scd1`, `row_hash_scd2`, `etl_batch_id_insert/update`.

### 6.2 Cấu hình (`ETL.SCD_CONFIG`, seed `R105`)
Mỗi dimension là 1 dòng: `source_view` (view STG), `bk_column`, `scd1_columns`, `scd2_columns`, `load_order`. Ví dụ `DIM_CUSTOMER`: SCD1 = `first_name,last_name,email,phone,birth_date,gender`; SCD2 = `segment,status,address_line,postal_code,city,state_name,country`. **Thêm dimension mới = thêm 1 dòng cấu hình** + bảng, không viết lại loader.

### 6.3 Ba bước của `load_dim` (mỗi bước là 1 câu SQL động)

```mermaid
flowchart TD
  a["Đọc SCD_CONFIG + split_list cột<br/>hash_expr → l_h1 (SCD1), l_h2 (SCD2)"] --> s1
  s1["① MERGE SCD1<br/>MATCH theo business key<br/>WHERE row_hash_scd1 ≠ hash nguồn<br/>→ UPDATE thuộc tính SCD1 trên MỌI version"]
  s1 --> s2["② MERGE SCD2 (đóng version)<br/>WHERE is_current='Y' AND row_hash_scd2 ≠ hash nguồn<br/>→ is_current='N', effective_to = from_mới − 1s"]
  s2 --> s3["③ INSERT version mới<br/>cho BK chưa có dòng current:<br/>(a) key mới hoàn toàn, (b) key vừa bị đóng ở ②"]
  s3 --> lg["end_step: scd1_updated / scd2_expired / inserted"]
```

Chi tiết quan trọng:

1. **SCD1 cập nhật mọi version** (`ON d.bk = s.bk`, không lọc `is_current`) → dữ liệu lịch sử cũng được sửa đồng nhất (đúng ngữ nghĩa "ghi đè").
2. **Đóng version SCD2:** `effective_to = GREATEST(s.eff_, d.effective_from + 1/86400) - 1/86400`, với `eff_` = `effective_from_src` = `updated_at` của nguồn. Tức version cũ hết hạn **1 giây trước** khi version mới bắt đầu → không gap, không overlap, và luôn `effective_to ≥ effective_from`.
3. **Version đầu tiên** của 1 key có `effective_from = 1900-01-01` (để mọi đơn hàng lịch sử đều tìm được version); version sau dùng `GREATEST(src_updated_at, max_from + 1s)`.
4. **Điều kiện INSERT** `NOT EXISTS (… is_current='Y')` làm bước ③ tự xử lý cả "key mới" lẫn "key vừa bị đóng" bằng 1 câu.
5. **Idempotent:** chạy lại cùng dữ liệu → hash giống nhau → ②, ① không chạm dòng nào, ③ không có BK nào thiếu current → **không tạo version thừa** (đã verify bằng `make verify`).
6. **Toàn vẹn ở DB:** unique function index chặn >1 dòng current/BK.
7. **Unknown member `-1`** có sẵn trong mỗi dim; fact lookup không thấy → gán `-1` thay vì mất dòng.

Ví dụ (customer C1 đổi segment 2025-03-10):

| key | segment | effective_from | effective_to | is_current | version |
|-----|---------|----------------|--------------|-----------|---------|
| 11 | SILVER | 1900-01-01 | 2025-03-09 23:59:59 | N | 1 |
| 12 | GOLD | 2025-03-10 | 9999-12-31 | Y | 2 |

---

## 7. Cơ chế load Dimension

`pkg_dim_load.load_all(batch)` lặp `ETL.SCD_CONFIG ORDER BY load_order` và gọi `pkg_scd.load_dim`:

| Thứ tự | Dimension | Loại | Nguồn |
|--------|-----------|------|-------|
| 10 | `DIM_STORE` | SCD1 | `STG.V_DIM_STORE` (join region) |
| 20 | `DIM_PROMOTION` | SCD1 | `STG.V_DIM_PROMOTION` |
| 30 | `DIM_EMPLOYEE` | Hybrid | `STG.V_DIM_EMPLOYEE` |
| 40 | `DIM_PRODUCT` | Hybrid | `STG.V_DIM_PRODUCT` (join category, supplier) |
| 50 | `DIM_CUSTOMER` | Hybrid | `STG.V_DIM_CUSTOMER` |

- Dimension đọc từ **view STG** (đã join/làm phẳng, ví dụ product + category cha + supplier) — loader không biết nghiệp vụ.
- Các dim cố định (`DIM_DATE`, `DIM_PAYMENT_METHOD`, `DIM_ORDER_STATUS`) được seed bằng migration/`pkg_dim_date`, không đi qua SCD.
- Surrogate key (`*_key`) sinh bằng cột **`GENERATED BY DEFAULT AS IDENTITY`** của bảng (unknown member `-1` được insert tường minh); business key (`customer_id`…) giữ để lookup.
- Mỗi dim chạy trong 1 *step* riêng (`DWH.DIM_CUSTOMER`, …) → có `rows_in/rows_out` và message trong `ETL.STEP_LOG`.

---

## 8. Cơ chế load Fact

`pkg_fact_load.load_all(batch)` chạy 4 bước theo thứ tự:

```mermaid
flowchart LR
  a["merge_fact_order<br/>FACT_ORDER<br/>(accumulating snapshot)"] --> b["insert_sales<br/>FACT_SALES 'SALE'"]
  b --> c["insert_adjustments<br/>FACT_SALES 'CANCEL' / 'RETURN'<br/>(dòng âm)"]
  c --> d["refresh_snapshot<br/>FACT_DAILY_SALES_SNAPSHOT"]
```

### 8.1 Lookup surrogate key theo thời điểm (point-in-time)
```sql
LEFT JOIN dim_customer c ON c.customer_id = o.customer_id
                        AND o.order_ts BETWEEN c.effective_from AND c.effective_to
```
Đơn hàng luôn trỏ tới **version dimension có hiệu lực lúc đặt hàng** → doanh số của tháng 2 vẫn gắn segment cũ dù khách đã lên GOLD tháng 3. Không tìm thấy → `NVL(..., -1)`.

### 8.2 `FACT_ORDER` — accumulating snapshot (grain: 1 đơn)
- `MERGE`: đơn mới → INSERT; đơn đã có → UPDATE status/ngày cancel/return (chỉ khi `order_status_key` đổi).
- Thêm 2 `MERGE` cập nhật thông tin **payment** (số tiền, phương thức, ngày trả) và **shipment** (ngày giao/nhận). Một dòng đơn dần được "điền" theo vòng đời.
- Chỉ lấy `dq_status = 'VALID'` → dòng bị quarantine không vào fact.

### 8.3 `FACT_SALES` — append-only ledger (grain: 1 order line × loại giao dịch)
- **SALE:** `INSERT … WHERE NOT EXISTS (cùng order_item_id & 'SALE')` → idempotent. Tính `gross = qty × unit_price`, `net = gross − discount`, `margin = net − qty × cost`, cost lấy từ version product tại `order_ts`.
- **Cancel / Return (quyết định thiết kế B):** *không sửa dòng SALE gốc*. Khi đơn chuyển `CANCELLED/RETURNED`, chèn **dòng gương âm** (`-quantity`, `-net_amount`, …) với `transaction_type = 'CANCEL'|'RETURN'`, `date_key` = ngày xảy ra sự kiện, `order_date_key` = ngày đặt. Chống chèn trùng bằng `NOT EXISTS`.
- Hệ quả: `SUM(net_amount)` luôn = doanh thu ròng; báo cáo theo ngày thấy đúng thời điểm tiền bị hoàn; lịch sử không bị ghi đè (audit-friendly).
- Cuối bước cập nhật `FACT_ORDER.item_count`.

### 8.4 `FACT_DAILY_SALES_SNAPSHOT` (periodic snapshot)
Xoá rồi dựng lại các `date_key` bị batch hiện tại chạm tới (gồm cả ngày của dòng âm) → idempotent, chỉ tính lại phần thay đổi.

---

## 9. Cơ chế chạy pipeline

### 9.1 Các tầng chạy
| Tầng | Lệnh | Mô tả |
|------|------|-------|
| Một batch | `pkg_etl_orchestrator.run(as_of, mode)` | Chạy 8 phase cho cửa sổ `(watermark, as_of]`. |
| Lịch sử | `pkg_etl_replay.run_history(from, to)` | Với mỗi ngày: `simulate_day` → `inject_dirty_data` → `run(as_of = cuối ngày)`. MV chỉ refresh ngày cuối (`p_refresh_mart`). |
| Định kỳ | `pkg_etl_jobs` + `DBMS_SCHEDULER` | Chain `CHN_ETL_DAILY`, job `JOB_ETL_DAILY` (02:00 hằng ngày, **mặc định disabled**; `make job-enable`). |

### 9.2 Batch & phase
- `ETL.BATCH_RUN`: 1 dòng/batch (`business_date, as_of_ts, run_mode INCREMENTAL|FULL, status RUNNING|SUCCESS|FAILED|DQ_FAILED`).
- `ETL.STEP_LOG`: mỗi step/phase 1 dòng (rows in/out/rejected, message, thời gian). Phase đặt tên `PHASE.<NAME>`.
- Mỗi phase = **một transaction**: `COMMIT` khi thành công, `ROLLBACK` khi lỗi; log ghi bằng autonomous transaction nên vẫn còn sau rollback.
- **Resume:** `run(p_resume_batch_id => N)` → `reopen_batch` rồi duyệt lại 8 phase; phase nào `step_succeeded` thì in `skip …` và bỏ qua. Đây là cách "restart từ chỗ lỗi".

### 9.3 Watermark & incremental
- `ETL.WATERMARK(table_name, last_value)` = mốc `updated_at` đã xử lý cho từng bảng nguồn.
- EXTRACT lấy `updated_at > watermark AND updated_at <= as_of`.
- Watermark chỉ được **đẩy ở phase FINALIZE** (sau khi mọi phase + DQ gate đã qua). Batch lỗi giữa chừng ⇒ watermark đứng yên ⇒ lần sau lấy lại cùng cửa sổ ⇒ không mất dữ liệu (kết hợp với tính idempotent của dim/fact).
- Bảng tham chiếu nhỏ (`REGION, PRODUCT_CATEGORY, SUPPLIER`) luôn load FULL. `mode = FULL` đặt watermark ảo `1900-01-01` để nạp lại toàn bộ.

### 9.4 Lock chống chạy song song
`acquire_lock` → `DBMS_LOCK.ALLOCATE_UNIQUE` + `REQUEST(X_MODE, timeout=0, release_on_commit=FALSE)`. Không chờ: nếu người khác giữ → `ORA-20001`. `release_const_on_commit=FALSE` vì mỗi phase có `COMMIT`. Lock gắn với session; session chết thì Oracle tự nhả.

### 9.5 DQ gate
`DQ_PRE`, `DQ_POST`, `DQ_MART` gọi `pkg_dq.run_phase` → trả `p_gate_ok`. Có rule `FATAL` fail ⇒ `RAISE_APPLICATION_ERROR(-20010)` ⇒ batch `DQ_FAILED`, các phase sau không chạy.

### 9.6 Scheduler chain
```mermaid
flowchart LR
  S["S_START<br/>tạo batch, lưu CONFIG.CHAIN_BATCH_ID"] --> E[S_EXTRACT] --> P1[S_DQ_PRE] --> D[S_DIMS] --> F[S_FACTS] --> P2[S_DQ_POST] --> M[S_MART] --> P3[S_DQ_MART] --> Z[S_FINALIZE]
  Z -->|SUCCEEDED| OK(["END 0"])
  S -. FAILED .-> X["S_FAIL<br/>end_batch FAILED"]
  E -. FAILED .-> X
  P1 -. FAILED .-> X
  D -. FAILED .-> X
  F -. FAILED .-> X
  P2 -. FAILED .-> X
  M -. FAILED .-> X
  P3 -. FAILED .-> X
  Z -. FAILED .-> X
  X --> NO(["END 1"])
```
Mỗi step là 1 `PROGRAM` kiểu `STORED_PROCEDURE` trỏ `PKG_ETL_JOBS.STEP_<X>` → gọi `orchestrator.run_phase(current_batch, phase)`. Các chain step chạy ở **session riêng**, nên batch id được truyền qua bảng `ETL.CONFIG` (`CHAIN_BATCH_ID`) chứ không qua biến package.

---

## 10. Data Quality engine

- **Table-driven:** luật nằm trong `DQ.RULE` (seed `R100`), engine `pkg_dq` không hard-code luật.
- **Hai loại luật:**
  - `PREDICATE`: điều kiện **dòng xấu** (`WHERE <predicate>` trên `target_table`) — đếm, lấy mẫu vào `REJECT_ROW`, và nếu `action='FLAG'` thì `UPDATE … SET dq_status='REJECTED'` (**quarantine**: dòng vẫn ở STG nhưng fact/dim không dùng).
  - `METRIC`: câu SQL trả `(rows_checked, rows_failed)` (đối soát số lượng, tiền, volume bất thường, freshness…).
- **Token** thay thế trước khi chạy: `{BATCH_ID}`, `{AS_OF}`, `{MODE}`.
- **Trạng thái:** `PASS` (0 lỗi) · `WARN` (`fail_pct ≤ threshold_pct`) · `FAIL` · `ERROR` (rule tự lỗi). `severity = FATAL` + không PASS/WARN ⇒ **đóng gate**.
- **Layer/phase:** `PRE` (sau extract, trước dim/fact), `POST` (sau fact: reconcile, SCD integrity, unknown rate…), `layer = MART` tách riêng cho `DQ_MART`.
- Chạy lại phase của cùng batch xoá kết quả cũ rồi ghi lại.

---

## 11. Giải thích chi tiết Bước 9 — Test tình huống lỗi

Mục tiêu: chứng minh các cơ chế **bảo vệ** (gate, resume, lock, scheduler) hoạt động khi có sự cố, không chỉ khi chạy "đường đẹp".

### 9.1 DQ gate chặn pipeline
**Kịch bản:** sinh dữ liệu ngày `2026-01-01` với **50%** dòng bẩn (`inject_dirty_data(day, 0.5)`), rồi `run(as_of => cuối ngày)`.

**Chuỗi sự kiện:**
1. `EXTRACT` thành công (STG nhận cả dòng bẩn — STG không từ chối).
2. `DQ_PRE` chạy luật; luật tỉ lệ reject (`REJECT_RATIO*`, severity FATAL) vượt ngưỡng → `p_gate_ok = FALSE`.
3. `check_gate` → `RAISE_APPLICATION_ERROR(-20010, 'Data quality gate closed in phase DQ_PRE …')`.
4. `exec_phase` bắt lỗi: `ROLLBACK`, ghi `EVENT_LOG`, `STEP_LOG` phase = `FAILED`, ném tiếp.
5. `run` bắt ở khối ngoài: `SQLCODE = -20010` → `end_batch('DQ_FAILED')`, `release_lock`, `RAISE`.

**Kiểm chứng:** batch `DQ_FAILED`; `DIMS/FACTS…` không chạy; `watermark(ORDERS)` vẫn `2025-12-31` (vì FINALIZE chưa tới) → dữ liệu xấu **không vào DWH** và lần sau sẽ lấy lại đúng cửa sổ.

**Bài học:** phân biệt `DQ_FAILED` (lỗi dữ liệu, cần người xem) với `FAILED` (lỗi kỹ thuật).

### 9.2 Resume batch lỗi
**Kịch bản:** batch 367 (kết quả 9.1) cần chạy tiếp sau khi chấp nhận dữ liệu — tạm `is_active='N'` hai rule `REJECT_RATIO*`, rồi `run(p_resume_batch_id => 367)`.

**Chuỗi sự kiện:**
1. `acquire_lock` → `reopen_batch(367)` (status về `RUNNING`, xoá error).
2. Duyệt 8 phase; `PHASE.EXTRACT` đã `SUCCESS` → `step_succeeded = TRUE` → log `skip PHASE.EXTRACT (already succeeded in this batch)`.
3. `DQ_PRE` chưa SUCCESS → chạy lại (`run_phase` xoá kết quả cũ của batch rồi ghi mới) → gate mở.
4. `DIMS → … → FINALIZE` chạy bình thường, watermark tiến; batch `SUCCESS`.
5. Bật lại hai rule.

**Ý nghĩa:** không phải trích xuất lại từ đầu; dựa trên `STEP_LOG` làm "checkpoint". (Lưu ý: phase `FAILED` được chạy lại, phase `SUCCESS` được bỏ qua.)

### 9.3 Chặn chạy song song
**Kịch bản:** session A lấy lock 12 giây (giữ giả lập pipeline đang chạy); session B gọi `run`.

**Chuỗi sự kiện:** B → `DBMS_LOCK.REQUEST(timeout=0)` trả `rc=1` (timeout) → không phải `0/4` → `ORA-20001 Another ETL run is in progress (…rc=1)`. Không tạo batch nào (lock được lấy **trước** `start_batch`).

**Mã trả về `REQUEST`:** `0` thành công · `1` timeout · `2` deadlock · `3` lỗi tham số · `4` đã giữ (cùng session — coi là ok, nên `acquire_lock` chấp nhận `0` và `4`).

### 9.4 Scheduler chain (và lỗi MV refresh treo)
**Kịch bản:** `EXEC pkg_etl_jobs.run_now` → `DBMS_SCHEDULER.RUN_JOB(use_current_session => FALSE)`.

**Lần 1 — treo ở `PHASE.MART`:**
- Triệu chứng: session job chờ sự kiện `pipe get`, batch không tiến.
- Nguyên nhân: `DBMS_MVIEW.REFRESH(list => 'MV1,MV2,MV3')` (nhiều MV) mặc định có thể dùng **job-queue slave** (parallelism/helper job) để refresh song song; trong ngữ cảnh một scheduler job không còn slave rảnh nên session cha chờ vô hạn.
- Sửa (`pkg_mart.refresh_all`): lặp từng MV, mỗi lần gọi riêng với `parallelism => 0`, `method => 'C'`, `atomic_refresh => FALSE` (dùng TRUNCATE+INSERT nhanh hơn DELETE).
- Dọn dẹp: dừng job treo, `end_batch(…,'FAILED')` thủ công để batch cũ không kẹt `RUNNING` (nếu không, `step_start` sẽ từ chối vì thấy batch RUNNING < 6 giờ).

**Lần 2:** chain chạy S_START → … → S_FINALIZE, batch `SUCCESS` đủ 8 phase.

**Điểm kỹ thuật cần nhớ:**
- `step_start` kiểm tra "không có batch RUNNING trong 6 giờ" (lớp bảo vệ riêng cho scheduler, vì mỗi chain step là session khác nên `DBMS_LOCK` theo session không bao trùm cả chain).
- Rule `S_x FAILED OR … → START S_FAIL` đảm bảo batch luôn được đóng (`FAILED`) khi bất kỳ step nào lỗi.

### Bảng tóm tắt bước 9

| Test | Cơ chế được kiểm | Kết quả mong đợi | Quan sát |
|------|------------------|------------------|----------|
| 9.1 | DQ gate + watermark chỉ tiến ở FINALIZE | `DQ_FAILED`, watermark đứng yên | ✅ ORA-20010 |
| 9.2 | Resume dựa trên `STEP_LOG` | Skip phase xong, chạy tiếp phần còn lại | ✅ batch SUCCESS |
| 9.3 | `DBMS_LOCK` | Run thứ 2 bị từ chối | ✅ ORA-20001 |
| 9.4 | Scheduler chain end-to-end | 8 phase SUCCESS | ✅ sau khi sửa `pkg_mart` |
