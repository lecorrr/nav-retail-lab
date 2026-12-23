.DEFAULT_GOAL := help
.PHONY: help env up down load verify stock turnover proposal sql lint test check reset

-include .env
export MSSQL_SA_PASSWORD
export NAVLAB_PORT := $(or $(SQL_PORT),14330)
# A global PYTHONPATH, such as the one a sourced ROS 2 setup sets, would put its packages and pytest
# plugins ahead of the virtual environment's.
unexport PYTHONPATH

LAB_DB := nav_lab
TEST_DB := nav_lab_test
SCALE ?= small
DATE ?= 2026-12-20
FROM ?= 2026-01-01
TO ?= 2026-12-20

COMPOSE := docker compose
# -I turns quoted identifiers on, which writing to a table with an indexed view needs. -b makes an SQL
# error fail the command, and -r1 sends messages to stderr, so progress shows as it happens. The locale
# keeps Ukrainian names readable.
SQLCMD := $(COMPOSE) exec -T -e LC_ALL=C.UTF-8 sql /opt/mssql-tools18/bin/sqlcmd -C -I -b -r1 -S localhost -U sa
TABLE := -W -s "|"

help:
	@echo "env       write .env with a generated password"
	@echo "up        start SQL Server, create the database and apply the migrations"
	@echo "load      build the company: make load SCALE=tiny, small or full"
	@echo "verify    list broken entries in the ledgers, and fail if there are any"
	@echo "stock     stock on a day: make stock DATE=2026-11-30 STORE=S001"
	@echo "turnover  stock turnover: make turnover FROM=2026-01-01 TO=2026-06-30"
	@echo "proposal  what the stores need as of a day: make proposal DATE=2026-12-20"
	@echo "sql       open sqlcmd in the database"
	@echo "check     lint and test"
	@echo "lint      format, lint and type checks"
	@echo "test      the tests, in a database of their own"
	@echo "reset     delete the database and create it empty"
	@echo "down      stop SQL Server; the data stays"

env:
	@test ! -e .env || { echo ".env is there already"; exit 1; }
	@umask 077; printf 'MSSQL_SA_PASSWORD=Lab-%s\nSQL_PORT=14330\nSQL_MEMORY_MB=4096\n' "$$(openssl rand -hex 16)" > .env
	@echo "wrote .env"

# Creates or updates one database: $(call deploy,name)
define deploy
	$(COMPOSE) up --detach --wait sql
	$(SQLCMD) -v DatabaseName=$(1) -i /lab/setup/create_database.sql
	LAB_DB=$(1) $(COMPOSE) run --rm migrate
endef

up:
	$(call deploy,$(LAB_DB))

down:
	$(COMPOSE) down

load:
	$(SQLCMD) -d $(LAB_DB) -Q "EXEC sim.LoadCompany @ScaleName = '$(SCALE)'"

verify:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC ops.CheckLedgers @FailOnFinding = 1"

stock:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.StockOnDate @OnDate = '$(DATE)', @LocationCode = $(if $(STORE),N'$(STORE)',NULL)"

turnover:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.StockTurnover @FromDate = '$(FROM)', @ToDate = '$(TO)', @LocationCode = $(if $(STORE),N'$(STORE)',NULL)"

proposal:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC repl.CreateProposal @AsOfDate = '$(DATE)'"

sql:
	$(COMPOSE) exec -e LC_ALL=C.UTF-8 sql /opt/mssql-tools18/bin/sqlcmd -C -I -S localhost -U sa -d $(LAB_DB)

lint:
	uv run ruff format --check .
	uv run ruff check .
	uv run mypy
	uv run sqlfluff lint db/migrations db/programmable

test:
	$(call deploy,$(TEST_DB))
	uv run pytest

check: lint test

reset:
	@printf 'This deletes the database $(LAB_DB) with everything in it. Type yes to go on: '; read answer; test "$$answer" = yes
	$(COMPOSE) up --detach --wait sql
	$(SQLCMD) -Q "IF DB_ID(N'$(LAB_DB)') IS NOT NULL BEGIN ALTER DATABASE $(LAB_DB) SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE $(LAB_DB); END"
	$(call deploy,$(LAB_DB))
