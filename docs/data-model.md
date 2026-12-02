# Mô hình dữ liệu

## SRC (OLTP, 12 bảng)
`REGION, PRODUCT_CATEGORY(2 cấp), SUPPLIER, STORE, EMPLOYEE, PROMOTION, CUSTOMER, PRODUCT, ORDERS, ORDER_ITEM, PAYMENT, SHIPMENT`.
Cố ý "legacy": không CHECK constraint, `ORDERS.promo_id` và `ORDER_ITEM.product_id` không có FK → có thể sinh dữ liệu bẩn.
Trạng thái đơn: `PAID → SHIPPED → DELIVERED`, hoặc `CANCELLED` (trước khi giao) / `RETURNED` (sau khi giao).

## DWH (star)
| Bảng | Loại | Ghi chú |
|------|------|---------|
| `DIM_CUSTOMER` | SCD2 + SCD1 | SCD2: segment, status, address, city/state/country · SCD1: tên, email, phone, birth_date, gender |
| `DIM_PRODUCT` | SCD2 + SCD1 | SCD2: category, parent category, list_price, supplier · SCD1: sku, tên, mô tả, cost, status |
| `DIM_EMPLOYEE` | SCD2 + SCD1 | SCD2: title, store_id, manager_id · SCD1: tên, hire_date |
| `DIM_STORE`, `DIM_PROMOTION` | SCD1 | 1 dòng / BK |
| `DIM_DATE` | Type 0 | 2024-2030, ISO week, weekend/holiday |
| `DIM_PAYMENT_METHOD`, `DIM_ORDER_STATUS` | Type 0 | seed tĩnh |
| `FACT_ORDER` | accumulating | 1 dòng/đơn, các `*_date_key` của lifecycle |
| `FACT_SALES` | transaction ledger | grain order line × `transaction_type` (SALE/CANCEL/RETURN); partition interval ~theo tháng; bitmap index |
| `FACT_DAILY_SALES_SNAPSHOT` | periodic snapshot | ngày × store × category |

Cột kỹ thuật dim: `row_hash_scd1/2`, `effective_from/to`, `is_current`, `version_no`, `etl_batch_id_insert/update`.
Mỗi dim có dòng unknown `key = -1`.

## MART
`MV_SALES_DAILY`, `MV_SALES_MONTHLY_CATEGORY`, `MV_CUSTOMER_COHORT`, views `V_SALES_BY_SEGMENT_MONTHLY` (segment **tại thời điểm bán**),
`V_TOP_PRODUCTS_MONTHLY`, `V_ORDER_FULFILLMENT`.
