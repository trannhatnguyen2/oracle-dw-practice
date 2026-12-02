# Step-by-step: cách dự án được build, test và chạy full pipeline

Tài liệu ghi lại **đúng những gì đã chạy** (lệnh, kết quả, lỗi gặp và cách sửa), theo thứ tự thực tế.
Bạn có thể lặp lại từng bước để tái hiện.

> Môi trường: Linux, Docker 27 + Compose v2, GNU Make. Image `gvenzl/oracle-free:23-slim`
> (thực tế báo *Oracle AI Database 26ai Free 23.26.4*). DBeaver kết nối riêng, xem `make info`.

---

## Bước 0 — Chuẩn bị
```bash
docker --version && docker compose version && make --version
docker pull gvenzl/oracle-free:23-slim
ss -ltn | grep 1521        # cổng 1521 phải trống
```
Kết quả: Docker 27.2, image tải xong, cổng 1521 trống (các container `oe-*` có sẵn trên máy không liên quan).

## Bước 1 — Dựng hạ tầng (Phase 0)
```bash
cp .env.example .env
make up                    # docker compose up -d + chờ healthy
```
- Container khởi động ~1–2 phút; `docker/init/01_create_users.sh` tự chạy lần đầu, tạo 6 user `SRC STG DWH MART DQ ETL`.
- Kiểm tra: `SELECT username FROM dba_users` trả đủ 6 user.

**Kiểm tra tính năng Free edition** (chạy bằng sqlplus với SYSTEM):
| Tính năng | Kết quả |
|-----------|---------|
| Interval partitioning (`PARTITION BY RANGE ... INTERVAL (100)`) | OK (tự tạo partition mới) |
| `CREATE BITMAP INDEX ... LOCAL` | OK |
| `DBMS_LOCK` (ETL được cấp EXECUTE) | OK, `lock rc=0` |
| `DBMS_SCHEDULER` chain, materialized view | OK (kiểm ở bước 11 và 8) |

## Bước 2 — Migration runner (Phase 0)
```bash
scripts/migrate.sh versioned     # lần 1
scripts/migrate.sh versioned     # lần 2
```
- Lần 1: `applied=4 skipped=0` (000 ETL, 090 clock, 100 SRC, 150 grants).
- Lần 2: `applied=0 skipped=4` → **idempotent** (checksum SHA-256 trong `ETL.SCHEMA_VERSION`).
- Sửa migration đã áp dụng → runner báo `checksum mismatch` và dừng (thiết kế có chủ đích).

Các migration còn lại được thêm dần (STG, DWH, MART, DQ). Hai lỗi gặp khi áp dụng:
| Lỗi | Nguyên nhân | Sửa |
|-----|-------------|-----|
| `ORA-22818 subquery expressions not allowed here` (MV cohort) | scalar subquery trong SELECT có GROUP BY | tính `first_month` bằng `MIN(...) KEEP (DENSE_RANK FIRST ...)` trong CTE |
| Migration lỗi giữa chừng để lại 2 MV | file chưa được ghi vào `schema_version` | drop MV rồi chạy lại |

## Bước 3 — Compile package (Phase 1–9)
```bash
make packages              # scripts/build_packages.sh, theo db/packages/build_order.txt
```
Script compile theo thứ tự, recompile object INVALID và **fail nếu còn lỗi**. Lỗi compile đã gặp và sửa:
| Lỗi | Sửa |
|-----|-----|
| `PLS-00201 ORA_HASH must be declared` | `ORA_HASH` chỉ dùng được trong SQL → `SELECT ... INTO ... FROM dual` |
| `PLS-00231 function PICK/RND may not be used in SQL` | hàm private không dùng trong câu INSERT → gán ra biến trước |
| `PLS-00103 ... G_SALT` | biến package phải khai báo trước subprogram |
Kết quả cuối: `packages: all compiled, no invalid objects`.

## Bước 4 — Thử generator 1 tháng (Phase 1)
```sql
-- user SRC
BEGIN pkg_data_gen.init_master;
  FOR d IN 0..30 LOOP pkg_data_gen.simulate_day(DATE '2025-01-01' + d); END LOOP; END;
```
- ~5 giây cho 31 ngày. Tháng 1: **5.256 order**, ~11k order line, ~1.350 customer.
- **Phát hiện bug quan trọng:** không có đơn `CANCELLED`, đơn `RETURNED` dồn hết vào 1 ngày.
  Nguyên nhân: `DBMS_RANDOM.VALUE < 0.02` trong `WHERE` (không tham chiếu cột) chỉ được Oracle tính **một lần cho cả câu lệnh** → hoặc chọn tất cả hoặc không dòng nào
  (xác nhận: `... AND DBMS_RANDOM.VALUE < 0.5` trả về 167/167).
- Sửa: lấy mẫu từng dòng bằng `ORA_HASH(pk, 999999, g_salt)` (salt đổi mỗi câu lệnh/ngày → vẫn tái lập được).
- Chạy lại: `DELIVERED 4395 / CANCELLED 103 / RETURNED 104 / SHIPPED 479 / PAID 155` → tỉ lệ cancel ~2%, return ~3% đúng thiết kế.

## Bước 5 — Seeds và build từ DB trống
```bash
make reset-db      # DROP 6 user + tạo lại + migrate + packages + seeds
```
Seeds (`R*.sql`, chạy lại khi nội dung đổi): `R100` luật DQ, `R105` cấu hình SCD, `R110` `DIM_DATE` 2024–2030, `R120` tạo job/chain scheduler.
Kết quả: build sạch từ trống, không object INVALID.

## Bước 6 — Replay 10 ngày để kiểm tra pipeline (Phase 2–7)
```bash
make seed-history FROM=2025-01-01 TO=2025-01-10     # ~17 giây
```
Kiểm tra bằng truy vấn:
- `v_etl_run_history`: 10 batch, tất cả `SUCCESS`, 1–4 giây/batch.
- `step_log` của batch 10: đủ 8 phase (`EXTRACT → DQ_PRE → DIMS → FACTS → DQ_POST → MART → DQ_MART → FINALIZE`) và các bước con
  (`STG.*`, `DWH.DIM_*`, `DWH.FACT_*`, `MART.REFRESH`) kèm `rows_in/out/rejected`.
- `DIM_CUSTOMER`: `scd1_updated=1 scd2_expired=3 inserted=13` → SCD đang hoạt động.
- `dq.result`: 558 PASS, 29 FAIL, 13 WARN, 1 ERROR — FAIL/WARN đến từ dữ liệu bẩn được cố ý chèn.

Hai vấn đề DQ phát hiện được và đã sửa:
| Vấn đề | Sửa |
|--------|-----|
| `VOLUME_ORDERS_ANOMALY` báo FAIL ở các ngày đầu (chưa đủ lịch sử để so với TB 7 ngày) | chỉ đánh giá khi có ≥ 3 ngày lịch sử; tính TB theo số ngày thực có |
| `MART_DAILY_RECON` lỗi `ERROR` (thiếu quyền đọc MV) | thêm migration `410_MART_grants.sql` (`GRANT SELECT ON mv_sales_daily TO dq`) |

## Bước 7 — Replay đầy đủ 12 tháng (Phase 9)
```bash
make reset-db && make seed-history      # 2025-01-01 → 2025-12-31, ~21 phút
```
Mỗi ngày: `simulate_day` (đổi master data, đơn mới, cancel/ship/deliver/return) → `inject_dirty_data` (tỉ lệ 0,2%) → `pkg_etl_orchestrator.run(as_of = cuối ngày)`.
MV chỉ refresh ở ngày cuối. Kết quả: **365 batch, tất cả SUCCESS**.

## Bước 8 — Kiểm tra tích hợp `make verify` (44 check)
```bash
make verify
```
Lần đầu có hai lỗi **trong chính script test** (không phải pipeline): khai báo biến sau hàm (PLS-00103) và thiếu `;` trong khối `EXECUTE IMMEDIATE`. Sửa xong:

| Nhóm | Kết quả |
|------|---------|
| Thực thi | 365 batch SUCCESS · không step FAILED · không FATAL DQ · không rule ERROR |
| Đối soát | orders: `src=84.508 = fact 84.426 + quarantine 82` · lines: `src=181.143 = SALE 180.600 + quarantine 543` |
| Cancel/Return | `CANCEL=3.804`, `RETURN=5.201` đúng bằng số dòng của đơn tương ứng ở nguồn |
| Doanh thu | ledger gồm dòng âm = `47.379.050,76` = nguồn (loại đơn cancel/return); snapshot và MART khớp |
| SCD | customer 7.406 version/5.186 key · product 1.586/497 · employee 195/51 · store, promotion 1 dòng/key · SCD1 đồng nhất mọi version · SCD2 current = nguồn · 1 current/key |
| Point-in-time | fact khớp version hiệu lực tại `order_ts`; 431 sản phẩm bán dưới >1 version; khách đổi segment thấy được trong doanh số |
| Volume | 12 tháng: 5.226 · 5.707 · 7.639 · 8.009 · 6.019 · 6.782 · 8.289 · 7.349 · 7.980 · 6.290 · 8.986 · 6.150 order |
| DQ | dòng hàng bẩn bị quarantine; email bẩn được báo cáo; không dòng quarantine nào vào fact |
| Idempotent | chạy lại `FULL` cùng cửa sổ: fact, `FACT_ORDER`, số version dimension không đổi |

Kết quả: `passed=44 failed=0`.

## Bước 9 — Test các tình huống lỗi (thủ công)
**9.1 DQ gate chặn pipeline.** Sinh ngày `2026-01-01` với 50% dữ liệu bẩn rồi chạy ETL:
- `ORA-20010: Data quality gate closed in phase DQ_PRE`, batch `DQ_FAILED`.
- Phase `DQ_PRE` = FAILED, các phase sau không chạy, `watermark(orders)` vẫn `2025-12-31` (không tiến).

**9.2 Resume batch lỗi.** Tạm tắt hai rule `REJECT_RATIO*` rồi `run(p_resume_batch_id => 367)`:
- Log: `skip PHASE.EXTRACT (already succeeded in this batch)`; `DQ_PRE` chạy lại → SUCCESS; các phase sau SUCCESS; batch SUCCESS. Sau đó bật lại rule.

**9.3 Chặn chạy song song.** Session A giữ lock 12 giây, session B chạy ETL:
- B nhận `ORA-20001: Another ETL run is in progress (lock ETL_PIPELINE_RUN, rc=1)`.

**9.4 DBMS_SCHEDULER chain.** `EXEC pkg_etl_jobs.run_now`:
- Lần 1: chain **treo** ở `PHASE.MART` (session chờ `pipe get`). Nguyên nhân: `DBMS_MVIEW.REFRESH` với danh sách 3 MV cần job-queue slave phụ, không có trong job context.
- Sửa: refresh từng MV bằng 1 lệnh riêng, `parallelism => 0` (`pkg_mart`); dừng job treo, đánh dấu batch cũ FAILED.
- Lần 2: batch SUCCESS, đủ 8 phase.

## Bước 10 — Dọn dữ liệu test và build lại sạch
Các bước 9.1–9.4 để lại dữ liệu ngày 2026-01-01 (50% bẩn) và batch thử trong DB, nên chạy lại từ đầu:
```bash
make reset-db && make seed-history     # 21 phút, rồi make verify → 44/44 PASS
```
DB cuối cùng chỉ chứa dữ liệu 2025 sạch (kèm dữ liệu bẩn 0,2% có chủ đích), 365 batch + 1 batch FULL của bước idempotency.

## Bước 11 — Unit test
**11.1 utPLSQL (đã thử, đã gỡ).** Tải và cài utPLSQL v3.1.14 rồi v3.2.3 từ GitHub vào schema `UT3` (sửa đường dẫn installer, quyền thư mục trong container, `INHERIT PRIVILEGES`, tham số `DEFINE`).
Cài thành công nhưng `ut.run(...)` luôn báo `ORA-20204: Suite package ... does not exist` — kể cả package probe tối giản; bảng `ut_suite_cache` luôn rỗng.
Kết luận: không tương thích với image Oracle 26ai này (chưa tìm ra nguyên nhân gốc) → gỡ hoàn toàn.

**11.2 Test PL/SQL thuần (đang dùng).**
```bash
make test
```
`db/tests/unit_tests.sql` chạy bằng SYSTEM, tạo bảng/rule tạm, kiểm tra rồi dọn:
| Nhóm | Assertion |
|------|-----------|
| `pkg_utils` | 6 |
| `pkg_etl_ctl` / `pkg_etl_log` | 13 |
| `pkg_scd` | 15 |
| `pkg_dq` | 13 |
| generator (`orders_target_for_day`) | 14 |
Kết quả: **`passed=61 failed=0`**. Sau test: 0 rule thật bị tắt, 0 object test còn sót, `make verify` vẫn 44/44.

---

## Chạy lại toàn bộ từ đầu
```bash
cp .env.example .env
make up                 # ~1–2 phút
make build              # migrate + packages + seeds
make seed-history       # ~21 phút
make test               # 61 assertion
make verify             # 44 check
make info               # thông tin kết nối DBeaver
```

## Các bẫy đáng nhớ rút ra
1. `DBMS_RANDOM.VALUE` trong `WHERE` không tham chiếu cột chỉ chạy một lần/câu lệnh → dùng `ORA_HASH(pk, n, salt)`.
2. Refresh nhiều MV trong một lệnh `DBMS_MVIEW.REFRESH` có thể treo trong scheduler job → refresh từng MV, `parallelism => 0`.
3. Biến package/khai báo phải đứng trước subprogram; hàm private không gọi được trong SQL nhúng.
4. Migration đã áp dụng không được sửa; thay đổi dùng migration mới hoặc seed `R*.sql`.
5. OLTP chỉ giữ trạng thái hiện tại → muốn có lịch sử SCD2 phải replay theo từng ngày (`pkg_etl_replay`).
