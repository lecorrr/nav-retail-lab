# nav-retail-lab

[![CI](https://github.com/lecorrr/nav-retail-lab/actions/workflows/ci.yml/badge.svg)](https://github.com/lecorrr/nav-retail-lab/actions/workflows/ci.yml)
[![Business Central](https://github.com/lecorrr/nav-retail-lab/actions/workflows/business-central.yml/badge.svg)](https://github.com/lecorrr/nav-retail-lab/actions/workflows/business-central.yml)

A chain of 40 children's stores on a Navision-style SQL Server database, and what a company like that needs around its
ERP. T-SQL says what to send to which store, what everything costs, what changed the margin and whether the books
agree, and it keeps goods for web orders. People count a store with an app, an extension creates the transfer orders in
Business Central, and receipts become tax invoices for M.E.Doc and entries for BAS. A month ends with an Excel workbook
and [a web page](https://lecorrr.github.io/nav-retail-lab/).

[Українською](README.uk.md)

The company is made up, and no Navision server stands in front of its tables. What the code meets is what it
would meet in the real thing: tables with the company in their name, no NULLs, dates that begin in 1753,
option numbers, running totals in indexed views and no foreign keys. Names, types and keys are those of
Microsoft's base application. [docs/navision-notes.md](docs/navision-notes.md) explains them. The extension runs in a
real Business Central, which has a demo company of its own beside the lab's database.

## What is in it

**Replenishment**, `repl.CreateProposal`. For every store and item it works out the demand, takes off
what is in stock and on the road, rounds up to whole packs, and shares out what the warehouse has.

- Days without stock are left out of the average. A store that sold 28 in the two weeks an item was on
  the shelf, and then stood empty for six, sells 2 a day and not 0.5.
- When there is too little for everyone, each pack goes to the store that would run out first. Serving
  the stores in order would fill the first ones and leave the last ones empty.
- Two calculations never run at once, a second one for the same day replaces the draft before it, and
  one that fails changes nothing.

**Transfer orders**, `business-central/`. A planner releases the proposal, and an extension in AL creates a transfer
order for each store.

- `make transfer` can be stopped anywhere and started again, and nothing is ordered twice.
- Every line is checked before the first order is written. A planner sees all problems at once.
- Released goods count as on their way, so the next proposal does not ask for them again.

[docs/business-central.md](docs/business-central.md) shows it, and says what a real company would have instead.

**Prices**, `price.BestPrice`. What something costs for a customer, a day and a quantity, by the rule of Navision's
codeunit 7000: the largest discount, and the price that is lowest after it.

- Price lists, the tags to change before a store opens, and web orders all ask this one function.
- `make price` shows every line of an item and what became of it. It answers the call that the new price does not work:
  most often the old one was never given an end.
- A test asks a running Business Central the same 1,350 questions. Its own code gives the same answer to every one.

[docs/prices.md](docs/prices.md) explains the rule, and what is left out.

**Web orders**, `web.PlaceOrder`. The goods are reserved for the customer when he orders, in a store or in the
warehouse.

- Nothing is promised twice, neither to two customers who want the last piece at the same moment nor to a customer and a
  store. `make rush` tries it with 200 customers.
- A shop that got no answer sends the order again, and it is placed once.
- A customer pays what he was shown, or he is asked again.

[docs/web-orders.md](docs/web-orders.md) has the way of an order, and what to do when something goes wrong.

**Stock counts**, `stocktaking/`. With this app, written in Object Pascal (Lazarus), several people count a store at
once, each with a bar code scanner. Its windows are in Ukrainian.

![The counting window](docs/images/counting.png)

- Counting goes on when the connection is lost. Every scan is on the disk before the app shows it, and it is stored
  once, however often it is sent.
- Goods may move while people count. Every scan says up to which ledger entry the app knew, and an item that moved
  later has to be counted again.
- A supervisor sees the differences in pieces and in money, and closes the count. The result is a file for Navision's
  physical inventory journal.

[docs/stocktaking.md](docs/stocktaking.md) says how a count goes, and what happens when something goes wrong.

**The month**, `make month`. The reports on a month as an Excel workbook and as a web page, both in Ukrainian and from
the same figures. CI publishes November: [the page](https://lecorrr.github.io/nav-retail-lab/) and
[the workbook](https://lecorrr.github.io/nav-retail-lab/2026-11.xlsx).

[![The page about November](docs/images/month.png)](https://lecorrr.github.io/nav-retail-lab/)

- A change in margin is divided among price, cost, quantity, new goods and gone goods. The parts add up to the kopeck,
  for the chain and for every store and item.
- Every item has two letters: ABC for what it brings in, XYZ for how evenly it sells. The season is taken out first.
  Otherwise every toy would be unsteady because of December.
- Goods keep their age when the warehouse sends them to a store. In Navision's own report they are new again.
- All figures are from one moment, however long the reports run.

[docs/month.md](docs/month.md) explains how to read it.

**Stock against the general ledger**, `rpt.StockAgainstLedger`. When the value of the stock and its accounts differ,
this says why, and how much each cause makes: not posted yet, posted on another day, on another account, or by hand.

- `make reconcile` and `make causes` find the four mistakes that the simulated company has made.
- Microsoft's code in a running Business Central gets the same movements. It makes the same entries and finds the same
  difference.

[docs/general-ledger.md](docs/general-ledger.md) says what each cause means, and what to do about it.

**The accounts of the stores**, `accounting/`. The tills send every receipt in the tax service's own format. From them
come a comparison with the ledger, a tax invoice for every day, and what the accountants' program has to know.

- A till numbers its documents without a gap, so a receipt that has not come is noticed. Its day gets no tax invoice
  before everything is there.
- Every line of a tax invoice is rounded, and together they are still the day's takings without VAT, to the kopeck. Its
  file is checked against the tax service's schema.
- Messages to BAS may get lost, come twice or come late, and either database may be restored from a backup. In the end
  both have the same documents. `make exchange-drill` tries it with a month.

No till, M.E.Doc or BAS stands behind it: the receipts are made from the ledger, and a stand-in answers for BAS.
[docs/accounting.md](docs/accounting.md) explains the rules, and says what is left out.

**Reports.** `rpt.StockOnDate` shows stock and its cost at the end of any day. `rpt.StockTurnover` gives
turns, days of stock and margin per category, from the average of every day and not of the two ends.
`rpt.StockSheet` has what came, went and was left in a period, `rpt.ItemCard` every movement of an item with the
stock after it, and `rpt.BestSellers` what sold best in each store.

**Old reports, rewritten.** Every report has a namesake that does the job the old way: with a cursor, a loop over the
days or a function for every row. They were written for this lab. `make compare` runs both on the same data, checks
that every row is the same, and shows time and reads before and after. On the company called `small` below:

| Report | Time before | after | Pages read before | after |
|---|---|---|---|---|
| Stock on a date | 3.6 s | 0.16 s | 549,000 | 20,000 |
| Turnover, 12 weeks | 8.5 s | 0.15 s | 991,000 | 12,000 |
| Stock sheet, 12 weeks | 4.1 s | 0.33 s | 1,950,000 | 21,000 |
| Card of one item in one store | 1.8 s | 0.005 s | 1,420,000 | 2,100 |
| Best sellers, 12 weeks | 1.0 s | 0.06 s | 118,000 | 19,000 |

On `full` the turnover went from 8.5 minutes to 5.5 seconds. [docs/tuning.md](docs/tuning.md) says what was wrong with
each, what helped and what did not.

**Ledger checks**, `ops.CheckLedgers`. Without constraints a ledger can break in silence. This finds
negative stock, open quantities that do not add up, entries without value and value without an entry,
value without stock, transfers that lose goods, entries of items that no longer exist, and cost that never
got into the general ledger or got there with another amount. `ops.SlowStatements` next to it says where the
time goes, from Query Store.

**Administration**, in a database of its own, `nav_admin`, run by SQL Server Agent.

- Every 15 minutes the backup that is due: full, differential or log. Each one is read back.
- Every week a restore drill: a copy is restored to a moment chosen on the spot, has to prove that it is that
  moment, passes `DBCC CHECKDB` and the ledger checks, and is dropped.
- Every night statistics that are behind and indexes with half-empty pages.
- Every deadlock is recorded, and a report names both sides and what they fought over.
- Reports, proposals, web orders and jobs run under logins that can do that and nothing else.

[docs/administration.md](docs/administration.md) says what to do when something goes wrong.

**A company to try it on.** `sim.LoadCompany` posts purchases, transfers and sales week by week, with
seasons, promotions, late vendors and empty shelves. The same seed gives the same company.

| Scale | Stores | Items per store | Weeks | Entries in each ledger |
|---|---|---|---|---|
| `tiny` | 3 | 40 | 12 | about 5,000 |
| `small` | 10 | 300 | 52 | about 450,000 |
| `full` | 40 | 1,000 | 104 | about 11 million |

Loading `small` takes about two minutes and 1.6 GB of disk, and `full` about half an hour and 18 GB.

## Run it

You need Docker with the Compose plugin 2.30 or newer, make and [uv](https://docs.astral.sh/uv/). SQL Server
keeps to 2 GB of memory, is stopped if it ever takes more than 2.5, and listens on 127.0.0.1:14330 only.

```bash
make env
make up
make load SCALE=small
make verify
make turnover
make month
make reconcile
make receipts
make invoices
make exchange-drill
make tags
make rush
make proposal
make compare
make backup
make drill
make jobs
```

`make month` writes its two files to `reports/months`. `make` alone lists every command. SQL Server does not start with
the computer: after a reboot, `make up` brings it back with its data. To connect with another client: user `sa`, the
password is in `.env`, and the server's certificate is self-signed. SQL Server runs as the free Developer edition,
which is not for production, and starting the container accepts Microsoft's licence terms for it.

The app and the extension come on top, and the rest works without them. The app takes `sudo apt install lazarus tdsodbc`
on Ubuntu 26.04:

```bash
make app
make count ROLE=supervisor
```

Business Central takes about 10 GB of disk and 3.5 GB of memory, and two minutes to start once it is downloaded:

```bash
make bc-up
make release
make transfer
make bc-down
```

## Checks

`make check` runs sqlfluff, ruff and strict mypy, then the tests against a real SQL Server. `make app-test` tests the
app, and `make bc-test` the extension inside Business Central. CI runs all three, the last one when something that it
depends on has changed. It also loads the `small` company, checks its ledgers, makes the files of a month and its tax
invoices, sends 200 customers after the last pieces of five items, compares the old reports with the new ones and runs
the scheduled jobs. At the end it deletes the volume with the data and brings the company back from the backup files
alone. The files of the month can be downloaded from every run.

Every rule of the replenishment has a test of its own, and a property test looks for a chain that would make the
warehouse give away more than it has. Another does the same for web orders, and many connections order the same goods
at once. The reports are compared with ledgers worked out by hand, and with the old ones on random ledgers. Books in
which anything may go wrong, in any order, have to be explained to the kopeck. The exchange with BAS has to end well
whatever happens to its messages. Every formula of the workbook is worked out again. Backups are restored to moments
before and after each other, deadlocks are provoked, and every login tries what it must not do. The app is worked by
keyboard while its connection is cut and its process killed, and the program that takes proposals to Business Central
is stopped after each of its calls.

## Layout

```
db/setup/         creates the databases and the logins
db/migrations/    tables, applied once and in order
db/programmable/  procedures, functions and views, applied again when they change
db/admin/         the same two for nav_admin: backups, restores, maintenance, jobs, deadlocks
stocktaking/      the app for counting a store, in Object Pascal, with its unit tests
reports/          the month as an Excel workbook and a web page, in Python
accounting/       tax invoices for M.E.Doc and the exchange with BAS, in Python, with the tax service's schemas
webshop/          a web shop reduced to its orders, for make rush
business-central/ the extension in AL, its tests, and the program that takes proposals there
tests/            pytest, with a small Navision company to fill by hand
docs/             guides: the month, the general ledger, the accounts, prices, web orders, counting,
                  Business Central, administration, tuning, Navision's tables
```

[ARCHITECTURE.md](ARCHITECTURE.md) has the schemas, who may write where, and the decisions behind them.

## Versions

| Version | Part |
|---|---|
| 0.1 | Navision tables, the simulated chain, replenishment, first reports, ledger checks |
| 0.2 | Administration: backups and a point-in-time restore drill, maintenance jobs, deadlocks, logins |
| 0.3 | Old-style procedures rewritten: same results proven, time and reads measured before and after |
| 0.4 | A stocktaking app in Object Pascal (Lazarus) and an AL extension that turns a released proposal into transfer orders |
| 0.5 | Prices and discounts, reservation for web orders |
| 0.6 | ABC and XYZ, margin, aged stock, stock value against the general ledger; Excel and a web page |
| 0.7 | Accounting: exchange with BAS, tax invoices for M.E.Doc, store receipts |

## License

MIT, but for the tax service's schemas in [accounting/schemas](accounting/schemas/README.md). Navision, Dynamics,
Business Central and SQL Server are Microsoft's trademarks; this project has no connection with Microsoft.
