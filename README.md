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

**Ledger checks**, `ops.CheckLedgers`. Without constraints a ledger can break in silence. This finds
negative stock, open quantities that do not add up, entries without value, value without stock,
transfers that lose goods, and entries of items that no longer exist.

**A company to try it on.** `sim.LoadCompany` posts purchases, transfers and sales week by week, with
seasons, promotions, late vendors and empty shelves. The same seed gives the same company.

| Scale | Stores | Items per store | Weeks | Entries in each ledger |
|---|---|---|---|---|
| `tiny` | 3 | 40 | 12 | about 5,000 |
| `small` | 10 | 300 | 52 | about 450,000 |
| `full` | 40 | 1,000 | 104 | about 11 million and 15 GB, estimated |

## Run it

You need Docker with the Compose plugin, make and [uv](https://docs.astral.sh/uv/). SQL Server takes up
to 4 GB of memory and listens on 127.0.0.1:14330 only.

```bash
make env
make up
make load SCALE=small
make verify
make turnover
make proposal
```

`make` alone lists every command. SQL Server does not start with the computer: after a reboot, `make up`
brings it back with its data. To connect with another client: user `sa`, the password is in `.env`, and
the server's certificate is self-signed. SQL Server runs as the free Developer edition, which is not for
production, and starting the container accepts Microsoft's licence terms for it.

## Checks

`make check` runs sqlfluff, ruff and strict mypy, then the tests against a real SQL Server. CI does the
same, then loads the `small` company and checks its ledgers. Every rule of the replenishment has a test of
its own, and a property test looks for a chain that would make the warehouse give away more than it has.
The reports are compared with ledgers worked out by hand.

## Layout

```
db/setup/         creates the database: collation, compatibility level, Query Store
db/migrations/    tables, applied once and in order
db/programmable/  procedures, functions and views, applied again when they change
tests/            pytest, with a small Navision company to fill by hand
docs/             how Navision keeps its data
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
