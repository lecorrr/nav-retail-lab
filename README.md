# nav-retail-lab

[![CI](https://github.com/lecorrr/nav-retail-lab/actions/workflows/ci.yml/badge.svg)](https://github.com/lecorrr/nav-retail-lab/actions/workflows/ci.yml)

A chain of 40 children's stores on a Navision-style SQL Server database, and the T-SQL a company like
that needs around its ERP: what to send to which store, how fast the stock turns, and whether the
ledgers are sound.

[Українською](README.uk.md)

There is no Navision server or client here, and the company is made up. What the code meets is what it
would meet in the real thing: tables with the company in their name, no NULLs, dates that begin in 1753,
option numbers, running totals in indexed views and no foreign keys. Names, types and keys are those of
Microsoft's base application. [docs/navision-notes.md](docs/navision-notes.md) explains them.

## What is in it

**Replenishment**, `repl.CreateProposal`. For every store and item it works out the demand, takes off
what is in stock and on the road, rounds up to whole packs, and shares out what the warehouse has.

- Days without stock are left out of the average. A store that sold 28 in the two weeks an item was on
  the shelf, and then stood empty for six, sells 2 a day and not 0.5.
- When there is too little for everyone, each pack goes to the store that would run out first. Serving
  the stores in order would fill the first ones and leave the last ones empty.
- Two calculations never run at once, a second one for the same day replaces the draft before it, and
  one that fails changes nothing.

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
value without stock, transfers that lose goods, and entries of items that no longer exist.
`ops.SlowStatements` next to it says where the time goes, from Query Store.

**Administration**, in a database of its own, `nav_admin`, run by SQL Server Agent.

- Every 15 minutes the backup that is due: full, differential or log. Each one is read back.
- Every week a restore drill: a copy is restored to a moment chosen on the spot, has to prove that it is that
  moment, passes `DBCC CHECKDB` and the ledger checks, and is dropped.
- Every night statistics that are behind and indexes with half-empty pages.
- Every deadlock is recorded, and a report names both sides and what they fought over.
- Reports, proposals and jobs run under logins that can do that and nothing else.

[docs/administration.md](docs/administration.md) says what to do when something goes wrong.

**A company to try it on.** `sim.LoadCompany` posts purchases, transfers and sales week by week, with
seasons, promotions, late vendors and empty shelves. The same seed gives the same company.

| Scale | Stores | Items per store | Weeks | Entries in each ledger |
|---|---|---|---|---|
| `tiny` | 3 | 40 | 12 | about 5,000 |
| `small` | 10 | 300 | 52 | about 450,000 |
| `full` | 40 | 1,000 | 104 | about 11 million |

Loading `small` takes about two minutes and 1.3 GB of disk, and `full` about half an hour and 15 GB.

## Run it

You need Docker with the Compose plugin 2.30 or newer, make and [uv](https://docs.astral.sh/uv/). SQL Server
keeps to 2 GB of memory, is stopped if it ever takes more than 2.5, and listens on 127.0.0.1:14330 only.

```bash
make env
make up
make load SCALE=small
make verify
make turnover
make proposal
make compare
make backup
make drill
make jobs
```

`make` alone lists every command. SQL Server does not start with the computer: after a reboot, `make up`
brings it back with its data. To connect with another client: user `sa`, the password is in `.env`, and
the server's certificate is self-signed. SQL Server runs as the free Developer edition, which is not for
production, and starting the container accepts Microsoft's licence terms for it.

## Checks

`make check` runs sqlfluff, ruff and strict mypy, then the tests against a real SQL Server. CI does the
same, then loads the `small` company, checks its ledgers, compares the old reports with the new ones and runs the
scheduled jobs. At the end it deletes the volume with the data and brings the company back from the backup files alone.

Every rule of the replenishment has a test of its own, and a property test looks for a chain that would make
the warehouse give away more than it has. The reports are compared with ledgers worked out by hand, and with the
old ones on random ledgers. Backups are restored to moments before and after each other, deadlocks are provoked, and
every login tries what it must not do.

## Layout

```
db/setup/         creates the databases and the logins
db/migrations/    tables, applied once and in order
db/programmable/  procedures, functions and views, applied again when they change
db/admin/         the same two for nav_admin: backups, restores, maintenance, jobs, deadlocks
tests/            pytest, with a small Navision company to fill by hand
docs/             how Navision keeps its data, how the reports got faster, and how to look after the server
```

[ARCHITECTURE.md](ARCHITECTURE.md) has the schemas, who may write where, and the decisions behind them.

## Roadmap

| Version | Part |
|---|---|
| 0.1 | Navision tables, the simulated chain, replenishment, first reports, ledger checks |
| 0.2 | Administration: backups and a point-in-time restore drill, maintenance jobs, deadlocks, logins |
| 0.3 | Old-style procedures rewritten: same results proven, time and reads measured before and after |
| 0.4 | A stocktaking app in Object Pascal (Lazarus) and an AL extension that turns a proposal into transfer orders |
| 0.5 | Prices and discounts, reservation for web orders, releasing a proposal |
| 0.6 | ABC and XYZ, margin, aged stock, stock value against the general ledger; Excel and a web page |
| 0.7 | Accounting: exchange with BAS, tax invoices for M.E.Doc, store receipts |

## License

MIT. Navision, Dynamics and SQL Server are Microsoft's trademarks; this project has no connection with
Microsoft.
