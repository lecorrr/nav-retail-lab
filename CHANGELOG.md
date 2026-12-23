# Changelog

## 0.1.2 (2026-12-23)

- After a restart, `make up`, `make test` and `make reset` wait until every database is open. They could
  start too early and fail, because SQL Server answers before it has opened its databases.

## 0.1.1 (2026-12-23)

- `ops.CheckLedgers` no longer prints a warning about NULLs that are not there. SQL Server gives it when
  the check for negative stock runs in parallel.
- README: what CI runs beyond `make check`, and how to start again after a reboot.

## 0.1.0 (2026-12-22)

- Navision's item, location, stockkeeping unit, transfer and ledger tables for one company, with its
  keys, SIFT views and naming.
- A simulated chain of up to 40 stores and a warehouse: purchases, transfers and sales posted week by
  week, repeatable from a seed.
- `repl.CreateProposal`: what each store needs, with days out of stock left out of the average, and
  scarce goods shared pack by pack.
- `rpt.StockOnDate` and `rpt.StockTurnover`.
- `ops.CheckLedgers`: six kinds of damage a ledger without constraints can have.
- SQL Server 2022 in Docker, Flyway migrations, tests against the real server in CI.
