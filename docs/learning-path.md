# Learning path (bài tập theo phase)

1. **Foundation**: đọc `docker-compose.yml`, `scripts/migrate.sh`; thêm 1 migration mới tạo bảng và quan sát `schema_version`.
2. **Source/generator**: đọc `pkg_data_gen`; thử `ORA_HASH` vs `DBMS_RANDOM` trong WHERE (xem coding-standards).
3. **ETL framework**: đọc `pkg_etl_log` (autonomous tx); cố ý raise lỗi trong 1 phase rồi `resume`.
4. **Staging**: so sánh `INSERT /*+ APPEND */` với insert thường (đo thời gian, ORA-12838).
5. **DQ**: thêm 1 rule mới (vd. email không thuộc domain `example.com`) bằng 1 `MERGE`; xem tác động trên scorecard.
6. **SCD**: đọc SQL sinh động của `pkg_scd` (in `l_sql`); thêm 1 cột SCD2 vào `DIM_CUSTOMER` (migration + `SCD_CONFIG` + view).
7. **Facts**: viết query tính doanh thu ròng theo tháng bằng `fact_sales` (SUM gồm dòng âm) và so với `mv_sales_daily`.
8. **Mart/tuning**: `EXPLAIN PLAN` cho `v_top_products_monthly`; thử partition pruning theo `date_key`.
9. **Orchestration**: `make job-enable`, `EXEC pkg_etl_jobs.run_now`, theo dõi `USER_SCHEDULER_JOB_RUN_DETAILS`.
