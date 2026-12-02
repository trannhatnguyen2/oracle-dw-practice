SHELL := /bin/bash
.DEFAULT_GOAL := help
S := scripts

help: ## Show targets
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  %-16s %s\n",$$1,$$2}'

up: ## Start Oracle container and wait until healthy
	docker compose up -d
	@. $(S)/lib.sh; wait_for_db

down: ## Stop container (data kept)
	docker compose down

reset: ## DESTROY everything (volume) and rebuild from scratch
	docker compose down -v
	$(MAKE) up
	$(MAKE) build

reset-db: ## Drop + recreate the 6 schemas (fast reset, keeps container)
	@$(S)/reset_db.sh
	$(MAKE) build

info: ## Print DBeaver connection info
	@$(S)/info.sh

migrate: ## Apply versioned migrations
	@$(S)/migrate.sh versioned

packages: ## Compile PL/SQL packages
	@$(S)/build_packages.sh

seeds: ## Apply repeatable seeds (DQ rules, SCD config, dim_date...)
	@$(S)/migrate.sh repeatable

build: migrate packages seeds ## migrate + packages + seeds

sqlplus: ## Interactive sqlplus as ETL (U=SRC|STG|DWH|MART|ETL|DQ)
	@. $(S)/lib.sh; docker exec -it $$ORACLE_CONTAINER sqlplus $${U:-ETL}/$$DW_PASSWORD@//localhost:1521/$$ORACLE_PDB

seed-history: ## Simulate + load 12 months day by day (FROM/TO optional)
	@$(S)/run_plsql.sh ETL "BEGIN pkg_etl_replay.run_history(p_from => DATE '$${FROM:-2025-01-01}', p_to => DATE '$${TO:-2025-12-31}'); END;"

etl: ## Run one incremental ETL batch now (as_of = SYSDATE)
	@$(S)/run_plsql.sh ETL "BEGIN pkg_etl_orchestrator.run; END;"

dirty: ## Inject dirty rows into SRC for today's business date (demo DQ)
	@$(S)/run_plsql.sh SRC "BEGIN pkg_data_gen.inject_dirty_data(TRUNC(SYSDATE), 0.05); END;"

job-enable: ## Enable the daily DBMS_SCHEDULER job
	@$(S)/run_plsql.sh ETL "BEGIN pkg_etl_jobs.enable_jobs; END;"

job-disable: ## Disable the daily DBMS_SCHEDULER job
	@$(S)/run_plsql.sh ETL "BEGIN pkg_etl_jobs.disable_jobs; END;"

verify: ## Integration checks on the loaded warehouse
	@$(S)/verify.sh

test: ## Pure PL/SQL unit tests (utils, ctl/log, scd, dq, generator)
	@$(S)/run_tests.sh

logs: ## Container logs
	docker compose logs -f oracle
