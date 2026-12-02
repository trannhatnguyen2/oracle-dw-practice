CREATE OR REPLACE PACKAGE BODY pkg_data_gen AS

  g_salt NUMBER := 1;   -- see comment at set_clock

  TYPE t_num  IS TABLE OF NUMBER       INDEX BY PLS_INTEGER;
  TYPE t_date IS TABLE OF DATE         INDEX BY PLS_INTEGER;
  TYPE t_vc   IS TABLE OF VARCHAR2(60) INDEX BY PLS_INTEGER;

  gc_first CONSTANT SYS.ODCIVARCHAR2LIST := SYS.ODCIVARCHAR2LIST(
    'James','Mary','Robert','Patricia','John','Jennifer','Michael','Linda','David','Elizabeth','William','Barbara',
    'Minh','Lan','Hung','Mai','Tuan','Hoa','Anh','Linh','Yuki','Kenji','Sofia','Lucas','Emma','Noah','Olivia','Liam',
    'Chloe','Hugo');
  gc_last CONSTANT SYS.ODCIVARCHAR2LIST := SYS.ODCIVARCHAR2LIST(
    'Smith','Johnson','Williams','Brown','Jones','Garcia','Miller','Davis','Nguyen','Tran','Le','Pham','Tanaka','Sato',
    'Muller','Schmidt','Martin','Bernard','Wilson','Taylor','Anderson','Thomas','Moore','Jackson','Lee','Walker');
  gc_street CONSTANT SYS.ODCIVARCHAR2LIST := SYS.ODCIVARCHAR2LIST(
    'Main St','Oak Ave','Maple Dr','Park Blvd','Lake Rd','Hill St','River Rd','Sunset Ave','Cedar Ln','Elm St');
  gc_adj CONSTANT SYS.ODCIVARCHAR2LIST := SYS.ODCIVARCHAR2LIST(
    'Classic','Smart','Ultra','Eco','Pro','Compact','Deluxe','Portable','Premium','Essential','Advanced','Basic');
  gc_noun CONSTANT SYS.ODCIVARCHAR2LIST := SYS.ODCIVARCHAR2LIST(
    'Speaker','Headphones','Monitor','Keyboard','Blender','Lamp','Kettle','Backpack','Jacket','Sneakers','Yoga Mat',
    'Dumbbell Set','Novel','Cookbook','Notebook','Watch','Camera','Router','Chair','Desk');
  gc_carrier CONSTANT SYS.ODCIVARCHAR2LIST := SYS.ODCIVARCHAR2LIST('DHL','UPS','FedEx','VNPost');

  FUNCTION rnd(p_lo NUMBER, p_hi NUMBER) RETURN PLS_INTEGER IS
  BEGIN RETURN TRUNC(DBMS_RANDOM.VALUE(p_lo, p_hi + 1)); END rnd;

  FUNCTION pick(p_list SYS.ODCIVARCHAR2LIST) RETURN VARCHAR2 IS
  BEGIN RETURN p_list(rnd(1, p_list.COUNT)); END pick;

  ---------------------------------------------------------------------------
  -- Per-row pseudo random numbers in SQL: DBMS_RANDOM.VALUE in a WHERE clause without column reference is evaluated
  -- ONCE per statement (all rows or none), so row sampling uses ORA_HASH(<pk>, 999999, g_salt) instead.
  -- g_salt changes for every statement and every day, keeping runs reproducible.
  PROCEDURE set_clock(p_ts DATE) IS
  BEGIN
    g_salt := g_salt + 1;
    pkg_clock.set_now(p_ts);
  END set_clock;

  FUNCTION orders_target_for_day(p_date DATE) RETURN NUMBER IS
    l_base   NUMBER;
    l_factor NUMBER;
  BEGIN
    -- monthly volume is deterministic per month: 5.200 .. 9.500 (+300 in Nov/Dec) => 5.000-10.000 band
    SELECT 5200 + ORA_HASH(TO_CHAR(p_date, 'YYYYMM'), 4300, 7) INTO l_base FROM dual;
    IF TO_CHAR(p_date, 'MM') IN ('11','12') THEN l_base := l_base + 300; END IF;
    l_factor := CASE WHEN TO_CHAR(p_date, 'DY', 'NLS_DATE_LANGUAGE=ENGLISH') IN ('SAT','SUN') THEN 1.25 ELSE 0.92 END;
    RETURN ROUND(l_base / EXTRACT(DAY FROM LAST_DAY(p_date)) * l_factor);
  END orders_target_for_day;

  ---------------------------------------------------------------------------
  PROCEDURE create_customers(p_n PLS_INTEGER) IS
    TYPE t_rows IS TABLE OF customer%ROWTYPE INDEX BY PLS_INTEGER;
    l_rows    t_rows;
    l_start   NUMBER;
    l_regions NUMBER;
    l_r       NUMBER;
  BEGIN
    SELECT NVL(MAX(customer_id), 0) INTO l_start FROM customer;
    SELECT COUNT(*) INTO l_regions FROM region;
    FOR i IN 1 .. p_n LOOP
      l_rows(i).customer_id  := l_start + i;
      l_rows(i).first_name   := pick(gc_first);
      l_rows(i).last_name    := pick(gc_last);
      l_rows(i).email        := LOWER(l_rows(i).first_name || '.' || l_rows(i).last_name || (l_start + i) || '@example.com');
      l_rows(i).phone        := '+1-555-' || LPAD(rnd(0, 9999999), 7, '0');
      l_rows(i).birth_date   := DATE '1950-01-01' + rnd(0, 20000);
      l_rows(i).gender       := CASE WHEN DBMS_RANDOM.VALUE < 0.5 THEN 'M' ELSE 'F' END;
      l_r := DBMS_RANDOM.VALUE;
      l_rows(i).segment      := CASE WHEN l_r < 0.70 THEN 'RETAIL' WHEN l_r < 0.90 THEN 'CORP' ELSE 'VIP' END;
      l_rows(i).status       := CASE WHEN DBMS_RANDOM.VALUE < 0.97 THEN 'ACTIVE' ELSE 'INACTIVE' END;
      l_rows(i).region_id    := rnd(1, l_regions);
      l_rows(i).address_line := rnd(1, 9999) || ' ' || pick(gc_street);
      l_rows(i).postal_code  := LPAD(rnd(0, 99999), 5, '0');
      l_rows(i).is_deleted   := 0;
    END LOOP;
    FORALL i IN 1 .. p_n INSERT INTO customer VALUES l_rows(i);
  END create_customers;

  PROCEDURE create_products(p_n PLS_INTEGER) IS
    TYPE t_rows IS TABLE OF product%ROWTYPE INDEX BY PLS_INTEGER;
    l_rows      t_rows;
    l_start     NUMBER;
    l_cat_lo    NUMBER;
    l_cat_hi    NUMBER;
    l_suppliers NUMBER;
    l_noun      VARCHAR2(60);
  BEGIN
    SELECT NVL(MAX(product_id), 0) INTO l_start FROM product;
    SELECT MIN(category_id), MAX(category_id) INTO l_cat_lo, l_cat_hi FROM product_category WHERE parent_category_id IS NOT NULL;
    SELECT COUNT(*) INTO l_suppliers FROM supplier;
    FOR i IN 1 .. p_n LOOP
      l_noun := pick(gc_noun);
      l_rows(i).product_id   := l_start + i;
      l_rows(i).sku          := 'SKU-' || LPAD(l_start + i, 6, '0');
      l_rows(i).product_name := pick(gc_adj) || ' ' || l_noun || ' ' || rnd(100, 999);
      l_rows(i).description  := 'High quality ' || LOWER(l_noun) || ' for everyday use';
      l_rows(i).category_id  := rnd(l_cat_lo, l_cat_hi);
      l_rows(i).supplier_id  := rnd(1, l_suppliers);
      l_rows(i).list_price   := ROUND(5 + 495 * POWER(DBMS_RANDOM.VALUE, 2), 2);
      l_rows(i).cost         := ROUND(l_rows(i).list_price * DBMS_RANDOM.VALUE(0.40, 0.75), 2);
      l_rows(i).status       := 'ACTIVE';
      l_rows(i).is_deleted   := 0;
    END LOOP;
    FORALL i IN 1 .. p_n INSERT INTO product VALUES l_rows(i);
  END create_products;

  ---------------------------------------------------------------------------
  PROCEDURE init_master(p_seed NUMBER DEFAULT 42, p_start_date DATE DEFAULT DATE '2025-01-01',
                        p_customers PLS_INTEGER DEFAULT 1000, p_products PLS_INTEGER DEFAULT 400) IS
    l_cnt NUMBER;
    l_pid NUMBER;
    l_name VARCHAR2(120); l_title VARCHAR2(60); l_mgr NUMBER; l_hire DATE; l_store NUMBER;
    l_regions CONSTANT SYS.ODCIVARCHAR2LIST := SYS.ODCIVARCHAR2LIST(
      'United States|New York|New York','United States|California|Los Angeles','United States|Illinois|Chicago',
      'United States|Texas|Houston','United States|Washington|Seattle','United States|Florida|Miami',
      'Vietnam|Ho Chi Minh|Ho Chi Minh City','Vietnam|Hanoi|Hanoi','Vietnam|Da Nang|Da Nang',
      'United Kingdom|England|London','United Kingdom|England|Manchester','Germany|Berlin|Berlin','Germany|Bavaria|Munich',
      'France|Ile-de-France|Paris','Japan|Tokyo|Tokyo','Japan|Osaka|Osaka','Australia|NSW|Sydney','Australia|Victoria|Melbourne',
      'Canada|Ontario|Toronto','Singapore|Singapore|Singapore');
    l_cats CONSTANT SYS.ODCIVARCHAR2LIST := SYS.ODCIVARCHAR2LIST(
      'Electronics|Audio','Electronics|Computers','Electronics|Cameras','Home & Kitchen|Appliances','Home & Kitchen|Furniture',
      'Home & Kitchen|Lighting','Fashion|Jackets','Fashion|Footwear','Fashion|Bags','Sports & Outdoors|Fitness',
      'Sports & Outdoors|Cycling','Sports & Outdoors|Camping','Books & Media|Fiction','Books & Media|Cooking','Books & Media|Stationery');
    l_parents CONSTANT SYS.ODCIVARCHAR2LIST := SYS.ODCIVARCHAR2LIST(
      'Electronics','Home & Kitchen','Fashion','Sports & Outdoors','Books & Media');
    l_suppliers CONSTANT SYS.ODCIVARCHAR2LIST := SYS.ODCIVARCHAR2LIST(
      'Acme Trading','Globex Supply','Initech Wholesale','Umbrella Imports','Hooli Distribution','Stark Industries',
      'Wayne Enterprises','Wonka Goods','Soylent Corp','Vandelay Imports','Cyberdyne Parts','Tyrell Devices',
      'Oscorp Materials','Massive Dynamic','Pied Piper Logistics');
  BEGIN
    SELECT COUNT(*) INTO l_cnt FROM region;
    IF l_cnt > 0 THEN
      RAISE_APPLICATION_ERROR(-20100, 'SRC already initialised - run make reset-db first');
    END IF;
    DBMS_RANDOM.SEED(p_seed);
    set_clock(p_start_date);

    FOR i IN 1 .. l_regions.COUNT LOOP
      INSERT INTO region (country, state_name, city)
      VALUES (REGEXP_SUBSTR(l_regions(i), '[^|]+', 1, 1), REGEXP_SUBSTR(l_regions(i), '[^|]+', 1, 2), REGEXP_SUBSTR(l_regions(i), '[^|]+', 1, 3));
    END LOOP;

    FOR i IN 1 .. l_parents.COUNT LOOP
      INSERT INTO product_category (category_name) VALUES (l_parents(i));
    END LOOP;
    FOR i IN 1 .. l_cats.COUNT LOOP
      SELECT category_id INTO l_pid FROM product_category
       WHERE category_name = REGEXP_SUBSTR(l_cats(i), '[^|]+', 1, 1) AND parent_category_id IS NULL;
      INSERT INTO product_category (category_name, parent_category_id)
      VALUES (REGEXP_SUBSTR(l_cats(i), '[^|]+', 1, 2), l_pid);
    END LOOP;

    FOR i IN 1 .. l_suppliers.COUNT LOOP
      INSERT INTO supplier (supplier_name, country) VALUES (l_suppliers(i), CASE MOD(i, 3) WHEN 0 THEN 'Vietnam' WHEN 1 THEN 'United States' ELSE 'Japan' END);
    END LOOP;

    INSERT INTO store (store_name, channel, region_id) VALUES ('Online Store', 'ONLINE', 1);
    FOR i IN 1 .. 6 LOOP
      INSERT INTO store (store_name, channel, region_id) VALUES ('Retail Store ' || i, 'RETAIL', i);
    END LOOP;
    FOR i IN 1 .. 3 LOOP
      INSERT INTO store (store_name, channel, region_id) VALUES ('Partner Store ' || i, 'PARTNER', 6 + i);
    END LOOP;

    FOR i IN 1 .. 50 LOOP
      l_name  := pick(gc_first) || ' ' || pick(gc_last);
      l_title := CASE WHEN i <= 5 THEN 'Store Manager' WHEN DBMS_RANDOM.VALUE < 0.7 THEN 'Sales Associate' ELSE 'Senior Sales Associate' END;
      l_mgr   := CASE WHEN i <= 5 THEN NULL ELSE rnd(1, 5) END;
      l_hire  := DATE '2018-01-01' + rnd(0, 2500);
      l_store := rnd(1, 10);
      INSERT INTO employee (employee_name, title, manager_id, hire_date, store_id)
      VALUES (l_name, l_title, l_mgr, l_hire, l_store);
    END LOOP;

    FOR i IN 0 .. 11 LOOP
      INSERT INTO promotion (promo_name, discount_pct, start_date, end_date)
      VALUES ('Promo ' || TO_CHAR(p_start_date + i * 30 + 5, 'YYYY-MM-DD'),
              CASE MOD(i, 6) WHEN 0 THEN 5 WHEN 1 THEN 10 WHEN 2 THEN 15 WHEN 3 THEN 20 WHEN 4 THEN 25 ELSE 30 END,
              p_start_date + i * 30 + 5, p_start_date + i * 30 + 18);
    END LOOP;

    create_customers(p_customers);
    create_products(p_products);
    COMMIT;
    pkg_clock.reset;
  END init_master;

  ---------------------------------------------------------------------------
  PROCEDURE touch_clock(p_date DATE) IS
  BEGIN set_clock(p_date + DBMS_RANDOM.VALUE(0.05, 0.95)); END touch_clock;

  PROCEDURE master_changes(p_date DATE) IS
    l_regions NUMBER; l_cat_lo NUMBER; l_cat_hi NUMBER; l_suppliers NUMBER;
  BEGIN
    SELECT COUNT(*) INTO l_regions FROM region;
    SELECT MIN(category_id), MAX(category_id) INTO l_cat_lo, l_cat_hi FROM product_category WHERE parent_category_id IS NOT NULL;
    SELECT COUNT(*) INTO l_suppliers FROM supplier;

    -- customers: SCD2 attributes (segment, status, address) and SCD1 attributes (phone, email)
    touch_clock(p_date);
    UPDATE customer SET segment = CASE segment WHEN 'RETAIL' THEN 'VIP' WHEN 'CORP' THEN 'VIP' ELSE 'RETAIL' END
     WHERE is_deleted = 0 AND ORA_HASH(customer_id, 999999, g_salt) < (0.0008) * 1000000;
    touch_clock(p_date);
    UPDATE customer SET region_id = TRUNC(DBMS_RANDOM.VALUE(1, l_regions + 1)),
                        address_line = TRUNC(DBMS_RANDOM.VALUE(1, 9999)) || ' ' || 'Moved St',
                        postal_code = LPAD(TRUNC(DBMS_RANDOM.VALUE(0, 99999)), 5, '0')
     WHERE is_deleted = 0 AND ORA_HASH(customer_id, 999999, g_salt) < (0.0008) * 1000000;
    touch_clock(p_date);
    UPDATE customer SET status = CASE status WHEN 'ACTIVE' THEN 'INACTIVE' ELSE 'ACTIVE' END
     WHERE is_deleted = 0 AND ORA_HASH(customer_id, 999999, g_salt) < (0.0003) * 1000000;
    touch_clock(p_date);
    UPDATE customer SET phone = '+1-555-' || LPAD(TRUNC(DBMS_RANDOM.VALUE(0, 9999999)), 7, '0'),
                        email = LOWER(first_name || '.' || last_name || customer_id || '@mail.example.com')
     WHERE is_deleted = 0 AND ORA_HASH(customer_id, 999999, g_salt) < (0.0008) * 1000000;
    touch_clock(p_date);
    UPDATE customer SET is_deleted = 1 WHERE is_deleted = 0 AND ORA_HASH(customer_id, 999999, g_salt) < (0.0001) * 1000000;

    -- products: price/category/supplier (SCD2) and name/description/status (SCD1)
    touch_clock(p_date);
    UPDATE product SET list_price = ROUND(list_price * DBMS_RANDOM.VALUE(0.85, 1.15), 2)
     WHERE status = 'ACTIVE' AND ORA_HASH(product_id, 999999, g_salt) < (0.006) * 1000000;
    touch_clock(p_date);
    UPDATE product SET category_id = TRUNC(DBMS_RANDOM.VALUE(l_cat_lo, l_cat_hi + 1))
     WHERE status = 'ACTIVE' AND ORA_HASH(product_id, 999999, g_salt) < (0.0008) * 1000000;
    touch_clock(p_date);
    UPDATE product SET supplier_id = TRUNC(DBMS_RANDOM.VALUE(1, l_suppliers + 1))
     WHERE status = 'ACTIVE' AND ORA_HASH(product_id, 999999, g_salt) < (0.0006) * 1000000;
    touch_clock(p_date);
    UPDATE product SET description = SUBSTR('Revised: ' || description, 1, 400)
     WHERE description NOT LIKE 'Revised:%' AND ORA_HASH(product_id, 999999, g_salt) < (0.002) * 1000000;
    touch_clock(p_date);
    UPDATE product SET status = 'DISCONTINUED' WHERE status = 'ACTIVE' AND ORA_HASH(product_id, 999999, g_salt) < (0.0005) * 1000000;

    -- employees: title/store (SCD2), name correction (SCD1)
    touch_clock(p_date);
    UPDATE employee SET store_id = TRUNC(DBMS_RANDOM.VALUE(1, 11)),
                        title = CASE WHEN title = 'Sales Associate' THEN 'Senior Sales Associate' ELSE title END
     WHERE manager_id IS NOT NULL AND ORA_HASH(employee_id, 999999, g_salt) < (0.01) * 1000000;
    touch_clock(p_date);
    UPDATE employee SET employee_name = REGEXP_REPLACE(employee_name, '^(\S+) ', '\1 ' || CHR(65 + MOD(employee_id, 26)) || '. ')
     WHERE employee_name NOT LIKE '% _. %' AND ORA_HASH(employee_id, 999999, g_salt) < (0.01) * 1000000;

    -- store: rename on the 15th (SCD1)
    IF TO_CHAR(p_date, 'DD') = '15' THEN
      touch_clock(p_date);
      UPDATE store SET store_name = store_name || ' (Renovated)'
       WHERE store_id = MOD(TO_NUMBER(TO_CHAR(p_date, 'MM')), 9) + 2 AND store_name NOT LIKE '%(Renovated)%';
    END IF;
  END master_changes;

  ---------------------------------------------------------------------------
  PROCEDURE gen_orders(p_date DATE) IS
    l_n          PLS_INTEGER;
    l_max_cust   NUMBER;
    l_prod_ids   t_num;
    l_prod_price t_num;
    l_promo_id   NUMBER;
    l_promo_pct  NUMBER := 0;
    h_cust t_num; h_emp t_num; h_store t_num; h_promo t_num; h_total t_num; h_ship t_num; h_id t_num;
    h_ts   t_date;
    i_oidx t_num; i_oid t_num; i_prod t_num; i_qty t_num; i_price t_num; i_disc t_num;
    p_method t_vc;
    l_cnt PLS_INTEGER := 0;
    l_items PLS_INTEGER; l_idx PLS_INTEGER; l_qty NUMBER; l_price NUMBER; l_disc NUMBER; l_r NUMBER;
  BEGIN
    l_n := ROUND(orders_target_for_day(p_date) * DBMS_RANDOM.VALUE(0.9, 1.1));
    SELECT MAX(customer_id) INTO l_max_cust FROM customer;
    SELECT product_id, list_price BULK COLLECT INTO l_prod_ids, l_prod_price
      FROM product WHERE status = 'ACTIVE' AND is_deleted = 0 AND list_price > 0 ORDER BY product_id;
    BEGIN
      SELECT promo_id, discount_pct INTO l_promo_id, l_promo_pct FROM promotion
       WHERE p_date BETWEEN start_date AND end_date ORDER BY promo_id FETCH FIRST 1 ROW ONLY;
    EXCEPTION WHEN NO_DATA_FOUND THEN l_promo_id := NULL; l_promo_pct := 0;
    END;

    FOR i IN 1 .. l_n LOOP
      h_cust(i)  := rnd(1, l_max_cust);
      h_emp(i)   := rnd(1, 50);
      h_store(i) := CASE WHEN DBMS_RANDOM.VALUE < 0.4 THEN 1 ELSE rnd(2, 10) END;
      h_promo(i) := CASE WHEN l_promo_id IS NOT NULL AND DBMS_RANDOM.VALUE < 0.3 THEN l_promo_id ELSE NULL END;
      h_ts(i)    := p_date + (6 + 17 * DBMS_RANDOM.VALUE) / 24;
      h_ship(i)  := CASE WHEN h_store(i) = 1 THEN ROUND(DBMS_RANDOM.VALUE(3, 12), 2) ELSE 0 END;
      h_total(i) := 0;
      l_items := 1 + TRUNC(POWER(DBMS_RANDOM.VALUE, 1.5) * 4);
      FOR k IN 1 .. l_items LOOP
        l_cnt   := l_cnt + 1;
        l_idx   := TRUNC(l_prod_ids.COUNT * POWER(DBMS_RANDOM.VALUE, 2)) + 1;
        l_qty   := 1 + TRUNC(POWER(DBMS_RANDOM.VALUE, 2) * 3);
        l_price := l_prod_price(l_idx);
        l_disc  := CASE WHEN h_promo(i) IS NOT NULL THEN ROUND(l_price * l_qty * l_promo_pct / 100, 2) ELSE 0 END;
        i_oidx(l_cnt) := i; i_prod(l_cnt) := l_prod_ids(l_idx); i_qty(l_cnt) := l_qty;
        i_price(l_cnt) := l_price; i_disc(l_cnt) := l_disc;
        h_total(i) := h_total(i) + l_price * l_qty - l_disc;
      END LOOP;
      l_r := DBMS_RANDOM.VALUE;
      p_method(i) := CASE WHEN l_r < 0.55 THEN 'CARD' WHEN l_r < 0.75 THEN 'WALLET' WHEN l_r < 0.85 THEN 'BANK' ELSE 'CASH' END;
    END LOOP;

    FORALL i IN 1 .. l_n
      INSERT INTO orders (customer_id, employee_id, store_id, promo_id, order_ts, status, currency, order_total, shipping_fee)
      VALUES (h_cust(i), h_emp(i), h_store(i), h_promo(i), h_ts(i), 'PAID', 'USD', h_total(i), h_ship(i))
      RETURNING order_id BULK COLLECT INTO h_id;

    FOR j IN 1 .. l_cnt LOOP i_oid(j) := h_id(i_oidx(j)); END LOOP;
    FORALL j IN 1 .. l_cnt
      INSERT INTO order_item (order_id, product_id, quantity, unit_price, discount_amt)
      VALUES (i_oid(j), i_prod(j), i_qty(j), i_price(j), i_disc(j));

    FORALL i IN 1 .. l_n
      INSERT INTO payment (order_id, method, amount, paid_ts, status)
      VALUES (h_id(i), p_method(i), h_total(i) + h_ship(i), h_ts(i) + DBMS_RANDOM.VALUE(1, 20) / 1440, 'PAID');
  END gen_orders;

  ---------------------------------------------------------------------------
  PROCEDURE lifecycle(p_date DATE) IS
    l_ids t_num;
    l_car t_vc;
    l_ts  t_date;
  BEGIN
    -- 1) cancel ~2% of yesterday's paid orders (before they ship)
    set_clock(p_date + 2 / 24);
    UPDATE orders SET status = 'CANCELLED'
     WHERE status = 'PAID' AND TRUNC(order_ts) = p_date - 1 AND ORA_HASH(order_id, 999999, g_salt) < (0.02) * 1000000
    RETURNING order_id BULK COLLECT INTO l_ids;
    FORALL i IN 1 .. l_ids.COUNT UPDATE payment SET status = 'REFUNDED' WHERE order_id = l_ids(i);

    -- 2) ship every remaining paid order older than today
    set_clock(p_date + 3 / 24);
    UPDATE orders SET status = 'SHIPPED' WHERE status = 'PAID' AND TRUNC(order_ts) <= p_date - 1
    RETURNING order_id BULK COLLECT INTO l_ids;
    FOR i IN 1 .. l_ids.COUNT LOOP
      l_car(i) := pick(gc_carrier);
      l_ts(i)  := p_date + (8 + 8 * DBMS_RANDOM.VALUE) / 24;
    END LOOP;
    FORALL i IN 1 .. l_ids.COUNT
      INSERT INTO shipment (order_id, carrier, shipped_ts, status) VALUES (l_ids(i), l_car(i), l_ts(i), 'SHIPPED');

    -- 3) deliver shipments shipped >= 3 days ago
    set_clock(p_date + 4 / 24);
    UPDATE shipment SET status = 'DELIVERED', delivered_ts = p_date + (8 + 10 * DBMS_RANDOM.VALUE) / 24
     WHERE status = 'SHIPPED' AND TRUNC(shipped_ts) <= p_date - 3
    RETURNING order_id BULK COLLECT INTO l_ids;
    FORALL i IN 1 .. l_ids.COUNT UPDATE orders SET status = 'DELIVERED' WHERE order_id = l_ids(i);

    -- 4) ~3% of orders delivered 5 days ago are returned
    set_clock(p_date + 5 / 24);
    UPDATE orders SET status = 'RETURNED'
     WHERE status = 'DELIVERED' AND TRUNC(updated_at) = p_date - 5 AND ORA_HASH(order_id, 999999, g_salt) < (0.03) * 1000000
    RETURNING order_id BULK COLLECT INTO l_ids;
    FORALL i IN 1 .. l_ids.COUNT UPDATE payment SET status = 'REFUNDED' WHERE order_id = l_ids(i);
  END lifecycle;

  ---------------------------------------------------------------------------
  PROCEDURE simulate_day(p_date DATE, p_seed NUMBER DEFAULT 42) IS
    l_day DATE := TRUNC(p_date);
  BEGIN
    DBMS_RANDOM.SEED(TO_NUMBER(TO_CHAR(l_day, 'YYYYMMDD')) + p_seed);
    g_salt := TO_NUMBER(TO_CHAR(l_day, 'YYYYMMDD')) * 10 + p_seed;
    set_clock(l_day + 1 / 24);
    create_customers(rnd(8, 15));
    IF TO_CHAR(l_day, 'DD') = '01' THEN create_products(8); END IF;
    master_changes(l_day);
    lifecycle(l_day);
    set_clock(l_day + 12 / 24);
    gen_orders(l_day);
    COMMIT;
    pkg_clock.reset;
  EXCEPTION
    WHEN OTHERS THEN pkg_clock.reset; ROLLBACK; RAISE;
  END simulate_day;

  ---------------------------------------------------------------------------
  PROCEDURE inject_dirty_data(p_date DATE, p_ratio NUMBER DEFAULT 0.002) IS
    l_day DATE := TRUNC(p_date);
  BEGIN
    set_clock(l_day + 0.95);
    -- order lines: zero qty / negative price / orphan product / absurd qty / discount > gross
    UPDATE order_item
       SET quantity     = CASE MOD(order_item_id, 5) WHEN 0 THEN 0 WHEN 3 THEN 1500 ELSE quantity END,
           unit_price   = CASE MOD(order_item_id, 5) WHEN 1 THEN -ABS(unit_price) ELSE unit_price END,
           product_id   = CASE MOD(order_item_id, 5) WHEN 2 THEN 900000 + order_item_id ELSE product_id END,
           discount_amt = CASE MOD(order_item_id, 5) WHEN 4 THEN quantity * unit_price * 2 ELSE discount_amt END
     WHERE TRUNC(created_at) = l_day AND ORA_HASH(order_item_id, 999999, g_salt) < (p_ratio) * 1000000;
    -- orders: timestamp in the future
    UPDATE orders SET order_ts = order_ts + 400
     WHERE TRUNC(created_at) = l_day AND ORA_HASH(order_id, 999999, g_salt) < (p_ratio / 2) * 1000000;
    -- customers created that day: null email / malformed email / duplicate email
    UPDATE customer
       SET email = CASE MOD(customer_id, 3) WHEN 0 THEN NULL WHEN 1 THEN 'not-an-email' ELSE (SELECT email FROM customer WHERE customer_id = 1) END
     WHERE TRUNC(created_at) = l_day AND ORA_HASH(customer_id, 999999, g_salt) < (p_ratio * 10) * 1000000 AND customer_id > 1;
    COMMIT;
    pkg_clock.reset;
  EXCEPTION
    WHEN OTHERS THEN pkg_clock.reset; ROLLBACK; RAISE;
  END inject_dirty_data;

END pkg_data_gen;
/
