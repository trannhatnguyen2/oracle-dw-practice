# Oracle PL/SQL Data Warehouse — Sales (learning project)

Dự án thực hành **PL/SQL** qua bài toán Sales: OLTP nguồn → staging → Data Warehouse (star schema) → mart,
có Data Quality, SCD Type 1/2, orchestration bằng `DBMS_SCHEDULER`. Toàn bộ logic ETL viết bằng PL/SQL.

- Kế hoạch & quyết định thiết kế: [PLAN.md](PLAN.md) · Maintain/enterprise (chưa làm): [PLAN_MAINTAIN.md](PLAN_MAINTAIN.md)
- Tiến độ theo phase: [CHECKLIST.md](CHECKLIST.md) · Tài liệu chi tiết: [docs/](docs/)

## Quickstart

Yêu cầu: Docker + Docker Compose, GNU Make. (DBeaver bạn tự kết nối bằng thông tin ở `make info`.)

```bash
cp .env.example .env     # lần đầu (đã có sẵn nếu bạn clone từ máy này)
make up                  # chạy Oracle 23ai Free (slim) và chờ healthy (~1-2 phút lần đầu)
make build               # migrations + compile packages + seeds (DQ rules, SCD config, dim_date, jobs)
make seed-history        # mô phỏng 12 tháng (2025), mỗi ngày: sinh dữ liệu nguồn -> chạy ETL  (~10-15 phút)
make test                # unit test PL/SQL thuần (61 assertion, không đụng dữ liệu thật)
make verify              # kiểm tra tích hợp (đối soát SRC<->DWH, SCD, point-in-time, DQ, idempotency)
make info                # in thông tin kết nối cho DBeaver
```

Tất cả target: `make help`. Làm lại từ đầu: `make reset` (xóa volume) hoặc `make reset-db` (nhanh, giữ container).

## Kết nối DBeaver
`make info` in: host `localhost`, port `1521`, **service name** `FREEPDB1`, user `SRC/STG/DWH/MART/ETL/DQ`
(mật khẩu chung `DW_PASSWORD` trong `.env`) và `SYSTEM`.

## Kiến trúc
```
SRC (OLTP) ──extract──▶ STG ──DQ pre──▶ DWH (dims SCD1/2 + facts) ──DQ post──▶ MART (MV/views)
                          ▲                      ▲
                 ETL (batch/step log, watermark, lock, scheduler)  ·  DQ (rules, results, rejects)
```

| Schema | Nội dung chính |
|--------|----------------|
| `SRC`  | 12 bảng OLTP, trigger audit, `pkg_data_gen` (sinh dữ liệu), `pkg_clock` |
| `STG`  | bản sao từng bảng nguồn + `dq_status`; view feed cho dimension; `pkg_stg_load` |
| `DWH`  | `DIM_*` (SCD1/2), `FACT_ORDER`, `FACT_SALES` (partitioned, append-only), snapshot; `pkg_scd`, `pkg_dim_load`, `pkg_fact_load` |
| `MART` | materialized views + views báo cáo; `pkg_mart` |
| `ETL`  | `pkg_etl_orchestrator`, `pkg_etl_ctl`, `pkg_etl_log`, `pkg_etl_replay`, `pkg_etl_jobs`, bảng control |
| `DQ`   | `pkg_dq`, `RULE`, `RESULT`, `REJECT_ROW`, view scorecard |

## Một số câu truy vấn để khám phá (chạy trong DBeaver)
```sql
-- ETL (user ETL)
SELECT * FROM v_etl_run_history ORDER BY batch_id DESC;
SELECT step_name, status, rows_in, rows_out, rows_rejected, message FROM step_log WHERE batch_id = :b ORDER BY step_id;
-- DQ (user DQ)
SELECT * FROM v_dq_latest WHERE status <> 'PASS';
SELECT * FROM v_dq_scorecard ORDER BY batch_id DESC, phase;
-- DWH (user DWH): lịch sử SCD2 của một khách hàng
SELECT customer_id, segment, city, effective_from, effective_to, is_current, version_no
  FROM dim_customer WHERE customer_id = 42 ORDER BY effective_from;
-- MART (user MART)
SELECT * FROM v_sales_by_segment_monthly ORDER BY year_month, segment;
SELECT * FROM v_top_products_monthly WHERE year_month = '2025-06' ORDER BY rnk;
```

## Quy ước
Code & comment tiếng Anh, docs tiếng Việt. Xem [docs/coding-standards.md](docs/coding-standards.md).
Migration đã áp dụng **không được sửa** (checksum) — thêm file mới; seeds `R*.sql` được chạy lại khi nội dung đổi.
