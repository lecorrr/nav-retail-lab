.DEFAULT_GOAL := help
.PHONY: help env settings up down load verify stock turnover sheet card best proposal compare slow \
	jobs backup maintain drill restore deadlocks sql lint test check reset app app-test count \
	release transfer bc-build bc-up bc-test bc-down prices tags price price-problems off-list \
	orders at-risk rush collect margin abc matrix aged oldest reconcile causes post-cost month \
	receipts late-receipts tills till-causes invoices exchange exchange-drill

-include .env
SQL_PASSWORDS := MSSQL_SA_PASSWORD NAV_REPORTS_PASSWORD NAV_PLANNER_PASSWORD NAV_OPERATOR_PASSWORD \
	NAV_COUNTER_PASSWORD NAV_SUPERVISOR_PASSWORD NAV_WEBSHOP_PASSWORD NAV_ACCOUNTANT_PASSWORD
PASSWORDS := $(SQL_PASSWORDS) BC_PASSWORD
export $(PASSWORDS)
export NAVLAB_PORT := $(or $(SQL_PORT),14330)
# Business Central's ports and network. A line in .env moves what something else on the computer has already, for
# example BC_WEBCLIENT_PORT=8088.
export BC_DEV_PORT := $(or $(BC_DEV_PORT),7049)
export BC_ODATA_PORT := $(or $(BC_ODATA_PORT),7048)
export BC_API_PORT := $(or $(BC_API_PORT),7052)
export BC_CLIENT_PORT := $(or $(BC_CLIENT_PORT),7085)
export BC_WEBCLIENT_PORT := $(or $(BC_WEBCLIENT_PORT),8080)
export BC_SUBNET := $(or $(BC_SUBNET),198.18.66.16/28)
export BC_API := http://127.0.0.1:$(BC_API_PORT)/BC/api
export BC_ODATA := http://127.0.0.1:$(BC_ODATA_PORT)/BC/ODataV4
# A global PYTHONPATH, such as the one a sourced ROS 2 setup sets, would put its packages and pytest
# plugins ahead of the virtual environment's.
unexport PYTHONPATH

LAB_DB := nav_lab
ADMIN_DB := nav_admin
TEST_DB := nav_lab_test
TEST_ADMIN_DB := nav_admin_test
SCALE ?= small
DATE ?= 2026-12-20
FROM ?= 2026-01-01
TO ?= 2026-12-20
ITEM ?= 100001
CUSTOMER ?= S001
QUANTITY ?= 1
ROLE ?= counter
COPY ?= $(LAB_DB)_copy
WEEKS ?= 26
DAYS ?= 180
MONTH ?= 2026-11
comma := ,

# Everyday commands use logins that can do their own work and nothing else. sa is left for setting up, restoring
# and comparing. db/setup/logins.sql has the rights.
LOGIN = sa
export SQLCMDPASSWORD = $(MSSQL_SA_PASSWORD)
REPORTS := stock turnover sheet card best margin abc matrix aged oldest reconcile causes \
	prices tags price price-problems off-list orders at-risk tills till-causes
$(REPORTS): LOGIN = nav_reports
$(REPORTS): SQLCMDPASSWORD = $(NAV_REPORTS_PASSWORD)
proposal release: LOGIN = nav_planner
proposal release: SQLCMDPASSWORD = $(NAV_PLANNER_PASSWORD)
verify slow jobs backup maintain drill deadlocks rush: LOGIN = nav_operator
verify slow jobs backup maintain drill deadlocks rush: SQLCMDPASSWORD = $(NAV_OPERATOR_PASSWORD)

COMPOSE := docker compose
# Passwords go through the environment (-e with a name alone), so that none appears on a command line.
# -I turns quoted identifiers on, which writing to a table with an indexed view needs. -b makes an SQL
# error fail the command, and -r1 sends messages to stderr, apart from the tables. sqlcmd keeps both to itself
# until a statement is done. The locale keeps Ukrainian names readable.
IN_SQL := $(COMPOSE) exec -T -e LC_ALL=C.UTF-8 -e SQLCMDPASSWORD $(SQL_PASSWORDS:%=-e %) sql
SQLCMD = $(IN_SQL) /opt/mssql-tools18/bin/sqlcmd -C -I -b -r1 -S localhost -U $(LOGIN)
run_job = $(SQLCMD) -d $(ADMIN_DB) -Q "EXEC dbo.RunJob @JobName = N'$(LAB_DB) $(1)'"
TABLE := -W -s "|"
AT_STORE = @LocationCode = $(if $(STORE),N'$(STORE)',NULL)
PERIOD = @FromDate = '$(FROM)', @ToDate = '$(TO)', $(AT_STORE)
BUYER = @CustomerNo = N'$(CUSTOMER)', @DiscountGroupCode = $(if $(CARD),N'$(CARD)',NULL)
IN_MONTH = DECLARE @First date = '$(MONTH)-01', @Last date = EOMONTH('$(MONTH)-01'); EXEC
GROUPED = $(if $(BY),$(comma) @By = '$(BY)')
EXCHANGE = $(strip $(if $(CLOSED),--closed-until=$(CLOSED)) $(if $(AGAIN),--again) $(if $(EVERYTHING),--everything))
CLASSES = @ToDate = '$(DATE)', @Weeks = $(WEEKS), $(AT_STORE), \
	@ItemCategoryCode = $(if $(CATEGORY),N'$(CATEGORY)',NULL)$(GROUPED)

# The lab's new prices begin on the Monday after its last day of trade.
prices tags price price-problems: DATE = 2026-12-21
off-list: FROM = 2026-12-01
# The last whole month, against the one before.
margin: FROM = 2026-11-01
margin: TO = 2026-11-30
reconcile causes: DATE = 2026-11-30

help:
	@echo "Setting up"
	@echo "  env             write .env with generated passwords, or add those that are missing"
	@echo "  up              start SQL Server, create or update the databases, the logins and the jobs"
	@echo "  load            build the company: make load SCALE=tiny, small or full"
	@echo "  reset           delete the database and create it empty"
	@echo "  down            stop SQL Server; the data stays"
	@echo "Stock and sales"
	@echo "  stock           stock on a day: make stock DATE=2026-11-30 STORE=S001"
	@echo "  turnover        stock turnover: make turnover FROM=2026-01-01 TO=2026-06-30"
	@echo "  sheet           what came, went and was left: make sheet FROM=2026-11-01 TO=2026-11-30 STORE=S001"
	@echo "  card            every movement of an item: make card ITEM=100001 STORE=S001"
	@echo "  best            what sold best in each store: make best FROM=2026-12-01 TO=2026-12-20"
	@echo "The month"
	@echo "  month           its reports as an Excel workbook and a web page: make month MONTH=2026-11 AGAINST=2026-10"
	@echo "  margin          what changed the margin: make margin FROM=2026-11-01 TO=2026-11-30 BY=category, store or item"
	@echo "  abc             every item with its letters: A to C by sales, X to Z by how evenly it sells"
	@echo "  matrix          what each of these classes sells, and what it has in stock"
	@echo "  aged            how long the stock has been in the company: make aged DATE=2026-11-30"
	@echo "  oldest          the goods older than that, and where they sell: make oldest DAYS=180 STORE=S001"
	@echo "  reconcile       the value of the stock against the general ledger: make reconcile DATE=2026-11-30"
	@echo "  causes          why they differ, by place and days"
	@echo "  post-cost       post the cost that waits to the general ledger"
	@echo "Accounts"
	@echo "  receipts        the tills of a month send their receipts: make receipts MONTH=2026-11"
	@echo "  tills           what the stores took in against the sales in the ledger"
	@echo "  till-causes     why they differ, day by day: make till-causes STORE=S002"
	@echo "  late-receipts   the tills send everything again, and what was missing with it"
	@echo "  invoices        the month's tax invoices, as files for M.E.Doc"
	@echo "  exchange        tell BAS what is new: make exchange, or make exchange CLOSED=2026-11-05"
	@echo "  exchange-drill  the same for a month, over a line that loses and repeats messages"
	@echo "Prices"
	@echo "  prices          what a customer pays for everything: make prices CUSTOMER=S001 DATE=2026-12-21 CARD=CLUB"
	@echo "  tags            the price tags to change before a store opens: make tags STORE=S001 DATE=2026-12-21"
	@echo "  price           why an item costs what it costs: make price ITEM=100001 CUSTOMER=WEB QUANTITY=3"
	@echo "  price-problems  price lines that are wrong, never taken or below cost"
	@echo "  off-list        sales at another price than the list says: make off-list FROM=2026-12-01 TO=2026-12-20"
	@echo "Web orders"
	@echo "  orders          what the stores have to put aside: make orders STORE=S001"
	@echo "  at-risk         orders whose goods are no longer there"
	@echo "  rush            200 customers want the last pieces of five items at the same moment"
	@echo "  collect         every customer comes for his order, and Navision's ledger gets the sales"
	@echo "Replenishment"
	@echo "  proposal        what the stores need as of a day: make proposal DATE=2026-12-20"
	@echo "  release         release the newest proposal, so that its goods count as on their way"
	@echo "Stocktaking"
	@echo "  app             build the app; needs the packages lazarus and tdsodbc"
	@echo "  count           count a store: make count, or make count ROLE=supervisor"
	@echo "Business Central"
	@echo "  bc-up           start it with the extension; downloads 3.5 GB the first time"
	@echo "  transfer        take the released proposals there, and bring the transfer orders back"
	@echo "  bc-down         stop it; what was in it is gone, the downloads stay"
	@echo "Looking after the server"
	@echo "  verify          list broken entries in the ledgers, and fail if there are any"
	@echo "  compare         old-style reports against the new ones: rows, time and reads"
	@echo "  slow            the statements that took the most time in the last seven days"
	@echo "  jobs            the scheduled jobs: last run, next run, errors"
	@echo "  backup          run the backup job now"
	@echo "  maintain        run the maintenance job now"
	@echo "  drill           restore a copy from the backups, check it and drop it"
	@echo "  restore         keep a copy of a moment: make restore AT='2026-12-20 14:02' (the server's time, UTC)"
	@echo "  deadlocks       who was in a deadlock in the last seven days, and over what"
	@echo "  sql             open sqlcmd in the database"
	@echo "Checking the code"
	@echo "  check           lint and test"
	@echo "  lint            format, lint and type checks"
	@echo "  test            the tests, in databases of their own"
	@echo "  app-test        the tests of the app; needs xvfb, openbox and xdotool as well"
	@echo "  bc-build        compile the extension"
	@echo "  bc-test         the tests of the extension, inside Business Central and from outside"

env:
	@umask 077; touch .env; test -z "$$(tail -c 1 .env)" || echo >> .env; \
	$(foreach name,$(PASSWORDS),grep -q '^$(name)=.' .env || \
		{ echo "$(name)=Lab-$$(openssl rand -hex 16)" >> .env; echo ".env: added $(name)"; };) \
	echo ".env has every password"

# An .env from an older version lacks the newer passwords.
settings:
	@$(foreach name,$(PASSWORDS),test -n "$($(name))" || { echo '.env has no $(name). Add it with: make env'; exit 1; };)

# Creates or updates a company's database and the admin database that looks after it:
# $(call deploy,company database,admin database)
define deploy
	$(COMPOSE) up --detach --wait sql
	$(SQLCMD) -v DatabaseName=$(2) -i /lab/setup/create_admin_database.sql
	LAB_DB=$(2) LAB_FOLDER=/admin $(COMPOSE) run --rm migrate
	$(SQLCMD) -v DatabaseName=$(1) -i /lab/setup/create_database.sql
	LAB_DB=$(1) $(COMPOSE) run --rm migrate
	$(SQLCMD) -v CompanyDatabase=$(1) AdminDatabase=$(2) -i /lab/setup/logins.sql
endef

# A company from an older version gets here what it lacks: a general ledger, and what a tax invoice says about goods.
up: settings
	$(call deploy,$(LAB_DB),$(ADMIN_DB))
	$(SQLCMD) -d $(LAB_DB) -Q "EXEC sim.PostCostOfThePast; EXEC sim.AddTaxData"
	$(SQLCMD) -d $(ADMIN_DB) -Q "EXEC dbo.CreateJobs @DatabaseName = N'$(LAB_DB)'"

down:
	$(COMPOSE) down

# The job for web orders fails while the ledgers have no totals. Running it afterwards gives the web shop its prices.
load:
	$(SQLCMD) -d $(LAB_DB) -Q "EXEC sim.LoadCompany @ScaleName = '$(SCALE)'"
	$(call run_job,web orders)

# A warning fails it too, here and in the pipeline, where nobody would read it.
verify:
	@output=$$($(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC ops.CheckLedgers @FailOnFinding = 1" 2>&1); status=$$?; \
	printf '%s\n' "$$output"; \
	if printf '%s' "$$output" | grep -qi warning; then echo "verify: a warning counts as a failure"; exit 1; fi; \
	exit $$status

stock:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.StockOnDate @OnDate = '$(DATE)', $(AT_STORE)"

turnover:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.StockTurnover $(PERIOD)"

sheet:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.StockSheet $(PERIOD)"

card:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.ItemCard @ItemNo = N'$(ITEM)', $(PERIOD)"

best:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.BestSellers $(PERIOD)"

margin:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.MarginChange $(PERIOD)$(GROUPED)"

abc:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.AbcXyz $(CLASSES)"

matrix:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.AbcXyzMatrix $(CLASSES)"

aged:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.AgedStock @OnDate = '$(DATE)'"

oldest:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.OldestStock @OnDate = '$(DATE)', @OlderThan = $(DAYS), $(AT_STORE)"

reconcile:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.StockAgainstLedger @OnDate = '$(DATE)'"

causes:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.LedgerDifferences @OnDate = '$(DATE)'"

post-cost:
	$(SQLCMD) -d $(LAB_DB) -Q "EXEC sim.PostInventoryCost"

# The workbook and the page, in reports/months. NOTE is a sentence for the foot of the page.
month: settings
	uv run python reports/month.py $(MONTH) $(if $(AGAINST),--against=$(AGAINST)) $(if $(NOTE),--note="$(NOTE)")

prices:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.PriceList @OnDate = '$(DATE)', $(BUYER)"

tags:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.PriceTags @LocationCode = N'$(or $(STORE),S001)', @OnDate = '$(DATE)'"

price:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.ExplainPrice @ItemNo = N'$(ITEM)', @OnDate = '$(DATE)', @Quantity = $(QUANTITY), $(BUYER)"

price-problems:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.PriceProblems @OnDate = '$(DATE)'"

off-list:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.SalesOffPriceList $(PERIOD)"

orders:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.OpenWebOrders $(AT_STORE)"

at-risk:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC rpt.WebOrdersAtRisk"

receipts:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "$(IN_MONTH) sim.CreateReceipts @First, @Last; EXEC sim.SendReceipts @First, @Last"

# The connection is back, and every till sends its files once more. What is here already changes nothing.
late-receipts:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "$(IN_MONTH) sim.SendReceipts @First, @Last, @LateToo = 1"

tills:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "$(IN_MONTH) rpt.TillsAgainstLedger @FromDate = @First, @ToDate = @Last, $(AT_STORE)"

till-causes:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "$(IN_MONTH) rpt.TillDifferences @FromDate = @First, @ToDate = @Last, $(AT_STORE)"

# XML files for M.E.Doc, in accounting/invoices.
invoices: settings
	uv run python accounting/invoices.py $(MONTH)

# With a stand-in for BAS. CLOSED is the last day that its accountants have closed. AGAIN=1 sends once more what BAS has
# refused, and EVERYTHING=1 all there is.
exchange: settings
	uv run python accounting/exchange.py --stand-in $(EXCHANGE)

exchange-drill: settings
	uv run python accounting/drill.py $(MONTH)

# The offers are up to date first, as they are every five minutes anyway.
rush: settings
	$(call run_job,web orders)
	uv run python webshop/rush.py $(if $(STORE),--place=$(STORE)) $(if $(KEEP),--keep)

collect:
	$(SQLCMD) -d $(LAB_DB) -Q "EXEC sim.CollectWebOrders $(AT_STORE)"
	$(call run_job,web orders)

proposal:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC repl.CreateProposal @AsOfDate = '$(DATE)'"

# The newest draft. Its goods count as promised from here on.
release:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC repl.ReleaseProposal"

compare:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC old.CompareReports @Report = $(if $(REPORT),N'$(REPORT)',NULL), @FailOnDifference = 1"

slow:
	$(SQLCMD) -d $(LAB_DB) $(TABLE) -Q "EXEC ops.SlowStatements"

jobs:
	$(SQLCMD) -d $(ADMIN_DB) $(TABLE) -Q "EXEC dbo.ListJobs @FailOnFailure = 1"

backup:
	$(call run_job,backup)

maintain:
	$(call run_job,maintenance)

drill:
	$(call run_job,restore drill)

restore:
	$(SQLCMD) -d $(ADMIN_DB) -Q "EXEC dbo.RestoreCopy @DatabaseName = N'$(LAB_DB)', @CopyName = N'$(COPY)', @StopAt = $(if $(AT),'$(AT)',NULL)"

deadlocks:
	$(SQLCMD) -d $(ADMIN_DB) $(TABLE) -Q "EXEC dbo.DeadlockReport"

sql:
	$(COMPOSE) exec -e LC_ALL=C.UTF-8 sql /opt/mssql-tools18/bin/sqlcmd -C -I -S localhost -U sa -d $(LAB_DB)

lint:
	uv run ruff format --check .
	uv run ruff check .
	uv run mypy
	uv run sqlfluff lint db/migrations db/programmable db/admin

test: settings
	$(call deploy,$(TEST_DB),$(TEST_ADMIN_DB))
	uv run pytest --ignore=tests/test_stocktaking_app.py --ignore-glob='tests/test_business_central*'

app:
	lazbuild --quiet --quiet stocktaking/stocktaking.lpi
	stocktaking/build/stocktaking --version

app-test: settings app
	lazbuild --quiet --quiet stocktaking/tests/stocktakingtests.lpi
	stocktaking/build/stocktakingtests --all --format=plain
	$(call deploy,$(TEST_DB),$(TEST_ADMIN_DB))
	uv run pytest tests/test_stocktaking_app.py

# ROLE is counter or supervisor. Each has a folder of its own, as if they sat at two computers, so both can count at
# once. The password goes through the environment, like the others.
count: export STOCKTAKING_PASSWORD = $(NAV_$(shell echo $(ROLE) | tr a-z A-Z)_PASSWORD)
count: settings
	stocktaking/build/stocktaking --host=127.0.0.1 --port=$(NAVLAB_PORT) --database=$(LAB_DB) --login=nav_$(ROLE) \
		--folder='$(HOME)/.config/nav-retail-lab/$(ROLE)'

bc-build:
	business-central/bc.sh build

bc-up: settings
	business-central/bc.sh up

bc-test: settings
	business-central/bc.sh test
	$(call deploy,$(TEST_DB),$(TEST_ADMIN_DB))
	uv run pytest tests/test_business_central*.py

bc-down: settings
	business-central/bc.sh down

transfer: settings
	uv run python business-central/tools/lab_transfer.py

check: lint test

reset: settings
	@printf 'This deletes the database $(LAB_DB) with everything in it. Type yes to go on: '; read answer; test "$$answer" = yes
	$(COMPOSE) up --detach --wait sql
	$(SQLCMD) -Q "IF DB_ID(N'$(LAB_DB)') IS NOT NULL BEGIN ALTER DATABASE $(LAB_DB) SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE $(LAB_DB); END"
	@$(MAKE) --no-print-directory up
