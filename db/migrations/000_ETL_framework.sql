-- ETL control framework: versioning, config, batch/step logging, watermarks, SCD metadata
CREATE TABLE schema_version (
  file_name   VARCHAR2(200) CONSTRAINT pk_schema_version PRIMARY KEY,
  checksum    VARCHAR2(64)  NOT NULL,
  applied_at  DATE          DEFAULT SYSDATE NOT NULL,
  applied_by  VARCHAR2(30)  DEFAULT USER
);

CREATE TABLE config (
  config_key    VARCHAR2(60)  CONSTRAINT pk_config PRIMARY KEY,
  config_value  VARCHAR2(400) NOT NULL,
  description   VARCHAR2(400)
);

CREATE SEQUENCE seq_batch_id START WITH 1 NOCACHE;

CREATE TABLE batch_run (
  batch_id       NUMBER        CONSTRAINT pk_batch_run PRIMARY KEY,
  business_date  DATE          NOT NULL,
  as_of_ts       DATE          NOT NULL,
  run_mode       VARCHAR2(12)  NOT NULL CONSTRAINT ck_batch_mode CHECK (run_mode IN ('INCREMENTAL','FULL')),
  status         VARCHAR2(12)  NOT NULL CONSTRAINT ck_batch_status CHECK (status IN ('RUNNING','SUCCESS','FAILED','DQ_FAILED')),
  start_ts       TIMESTAMP     DEFAULT SYSTIMESTAMP NOT NULL,
  end_ts         TIMESTAMP,
  error_message  VARCHAR2(4000),
  triggered_by   VARCHAR2(60)  DEFAULT USER
);

CREATE TABLE step_log (
  step_id        NUMBER GENERATED ALWAYS AS IDENTITY CONSTRAINT pk_step_log PRIMARY KEY,
  batch_id       NUMBER        NOT NULL CONSTRAINT fk_step_batch REFERENCES batch_run (batch_id),
  step_name      VARCHAR2(100) NOT NULL,
  status         VARCHAR2(10)  NOT NULL CONSTRAINT ck_step_status CHECK (status IN ('RUNNING','SUCCESS','FAILED','SKIPPED')),
  start_ts       TIMESTAMP     DEFAULT SYSTIMESTAMP NOT NULL,
  end_ts         TIMESTAMP,
  rows_in        NUMBER,
  rows_out       NUMBER,
  rows_rejected  NUMBER,
  message        VARCHAR2(4000)
);
CREATE INDEX ix_step_log_batch ON step_log (batch_id, step_name);

CREATE TABLE event_log (
  log_id       NUMBER GENERATED ALWAYS AS IDENTITY CONSTRAINT pk_event_log PRIMARY KEY,
  batch_id     NUMBER,
  log_ts       TIMESTAMP     DEFAULT SYSTIMESTAMP NOT NULL,
  log_level    VARCHAR2(5)   NOT NULL,
  source       VARCHAR2(100),
  message      VARCHAR2(4000),
  error_stack  VARCHAR2(4000)
);
CREATE INDEX ix_event_log_batch ON event_log (batch_id);

CREATE TABLE watermark (
  table_name     VARCHAR2(60) CONSTRAINT pk_watermark PRIMARY KEY,
  last_value     DATE         NOT NULL,
  last_batch_id  NUMBER,
  updated_at     DATE         DEFAULT SYSDATE
);

-- metadata that drives the generic SCD loader (pkg_scd)
CREATE TABLE scd_config (
  dim_name      VARCHAR2(60)  CONSTRAINT pk_scd_config PRIMARY KEY,
  source_view   VARCHAR2(120) NOT NULL,
  bk_column     VARCHAR2(60)  NOT NULL,
  scd1_columns  VARCHAR2(1000),
  scd2_columns  VARCHAR2(1000),
  load_order    NUMBER        NOT NULL
);

COMMENT ON TABLE schema_version IS 'Applied migration scripts with checksum';
COMMENT ON TABLE batch_run      IS 'One row per ETL batch';
COMMENT ON TABLE step_log       IS 'One row per ETL step inside a batch (rows in/out/rejected)';
COMMENT ON TABLE event_log      IS 'Free-form ETL log messages (DEBUG/INFO/WARN/ERROR)';
COMMENT ON TABLE watermark      IS 'Incremental extraction high-water mark per source table';
COMMENT ON TABLE scd_config     IS 'Metadata for generic SCD1/SCD2 dimension loading';

CREATE OR REPLACE VIEW v_etl_run_history AS
SELECT b.batch_id, b.business_date, b.run_mode, b.status, b.start_ts, b.end_ts,
       ROUND((CAST(b.end_ts AS DATE) - CAST(b.start_ts AS DATE)) * 86400) AS duration_sec,
       (SELECT COUNT(*) FROM step_log s WHERE s.batch_id = b.batch_id AND s.status = 'FAILED') AS failed_steps,
       b.error_message
  FROM batch_run b;

INSERT INTO config (config_key, config_value, description) VALUES ('MAX_REJECT_PCT', '5', 'Abort batch when rejected % of a fact feed exceeds this');
COMMIT;
