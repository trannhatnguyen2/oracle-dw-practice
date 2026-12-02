# Coding standards

- Table/column `UPPER_SNAKE` (số ít); prefix `DIM_`, `FACT_`, `STG_`, `V_` (view), `MV_`, `PKG_`.
- Biến: `l_` local, `g_` package-global, `gc_` constant, `p_` parameter; type `t_`; exception `e_`.
- Không `SELECT *` trong code ETL (ngoại lệ có chủ đích: `pkg_stg_load` copy cấu trúc STG = SRC + 3 cột metadata).
- Không `WHEN OTHERS THEN NULL`; luôn log (`pkg_etl_log.error`) rồi `RAISE`.
- Commit ở ranh giới phase (orchestrator); package con không tự commit (trừ khi cần như direct-path).
- Bind variable cho giá trị; dynamic SQL chỉ ghép **identifier** từ metadata tin cậy.
- Migration: `NNN_SCHEMA_desc.sql` (chạy 1 lần, checksum) hoặc `RNNN_SCHEMA_desc.sql` (chạy lại khi đổi). Không sửa migration đã áp dụng.
- Package: spec/body tách file `.pks/.pkb`, thứ tự compile trong `db/packages/build_order.txt`.
- Mọi bảng DWH/ETL có audit column; có `COMMENT ON` cho bảng chính.
- Bẫy đã gặp: `DBMS_RANDOM.VALUE` trong WHERE không có cột tham chiếu chỉ tính 1 lần/câu lệnh → dùng `ORA_HASH(pk, n, salt)`.
