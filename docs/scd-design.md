# SCD design (`DWH.PKG_SCD`)

Metadata trong `ETL.SCD_CONFIG` (dim, view nguồn, business key, cột SCD1, cột SCD2). Mỗi lần load gồm 3 câu lệnh sinh động:

1. **SCD1 MERGE** — cập nhật cột SCD1 trên *mọi version* của BK khi `row_hash_scd1` khác.
2. **SCD2 expire MERGE** — nếu `row_hash_scd2` khác: `is_current='N'`, `effective_to = new_from - 1s`.
3. **INSERT** — version đầu (BK mới, `effective_from=1900-01-01`) hoặc version mới (`effective_from = max(updated_at nguồn, from_cũ+1s)`).

Hash: `STANDARD_HASH(NVL(TO_CHAR(col),'~') || '|' ..., 'SHA256')`; cột DATE format cố định để không phụ thuộc NLS.

Tính chất: idempotent (chạy lại không ghi gì), nhiều thay đổi trong 1 batch chỉ giữ trạng thái cuối (hạn chế của nguồn chỉ có current-state),
dim không có cột SCD2 = Type 1 thuần. Bất biến được DB và rule DQ bảo vệ: 1 current/BK (unique index), không gap/overlap, `version_no` liên tục.

Point-in-time lookup trong fact: `order_ts BETWEEN effective_from AND effective_to`.
