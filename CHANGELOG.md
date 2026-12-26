# Changelog

## 0.7.0 (2026-12-26)

- The stores' tills send their receipts and Z reports in the tax service's format, and `till.TakeDocuments` stores each
  document once, however often it comes. The numbers of a till have no gaps, so it is always known what is missing.
  `make receipts` makes a month of them, and `make tills` and `make till-causes` compare them with the sales in the
  ledger. `docs/accounting.md` explains this and the rest.
- `make invoices` makes a tax invoice from the receipts of every day, as an XML file for M.E.Doc that is checked against
  the tax service's schema. A day whose receipts are not all there waits, and the list says what for.
- `make exchange` tells BAS what came from vendors and what every store sold on every day. Messages may get lost, come
  twice or come late, and either database may be restored from a backup. A stand-in answers for BAS, and
  `make exchange-drill` sends a month over a bad line.
- CI publishes the page and the workbook about November [on GitHub Pages](https://lecorrr.github.io/nav-retail-lab/).
  `NOTE` puts a sentence at the foot of the page.
- `make bc-up` first looks whether its ports are free. When one is not, it says which line to add to `.env`.
- One more login, `nav_accountant`. `make env` adds its password to an `.env` from an older version.
- A company that is loaded already gets what a tax invoice needs with `make up`: tariff codes, countries of origin, and
  the company's own numbers.

## 0.6.0 (2026-12-25)

- `make month` turns the reports on a month into an Excel workbook and a web page, both in Ukrainian and from the same
  figures. `docs/month.md` explains them. The reports are commands of their own as well:
  - `make margin` divides a change in margin among price, cost, quantity, new goods and gone goods.
  - `make abc` gives every item its letters, by what it brings in and by how evenly it sells apart from its season.
    `make matrix` shows the nine classes together.
  - `make aged` says how long the stock has been in the company, however often it was moved, and `make oldest` lists
    what has been there for too long.
- The simulated company has a general ledger, and `make post-cost` takes the cost of the goods there, as Navision's
  batch job does. `make reconcile` compares the value of the stock with it, and `make causes` says what makes them
  differ. `docs/general-ledger.md` has the rest.
- `make verify` finds entries out of balance, and cost that is called posted and is not, or that nobody will ever post.
- `make bc-test` compares the entries and the reconciliation with those of Business Central's own code.
- `nav_lab` allows snapshot isolation. The month is read in one, so that all its figures are from the same moment.
- A company that is loaded already gets its general ledger with `make up`, week by week. That takes half a minute for
  `small` and six minutes for `full`. After an interruption the next `make up` goes on from there.

## 0.5.0 (2026-12-25)

- `price.BestPrice` says what something costs for a customer, a day and a quantity, by the rule of Navision's codeunit
  7000. `make prices` prints a price list, `make tags` the price tags to change before a store opens, and `make price`
  explains a price line by line. `make price-problems` finds lines that are never taken and prices below cost, and
  `make off-list` sales at another price than the list says.
- `web.PlaceOrder` reserves goods for a web order, in a store or in the warehouse. `make rush` sends 200 customers after
  the last pieces of five items. `make orders` shows what the stores have to put aside, and `make at-risk` the orders
  whose goods are gone. `docs/web-orders.md` has the rest.
- The web shop gets prices and stock through `web.ListPrices` and `web.ListStock`, always only what has changed. A new
  job, `nav_lab web orders`, brings them up to date every five minutes.
- Proposals count what is promised to web orders, in the stores and in the warehouse. A proposal is no longer released
  when web orders have taken some of its goods since it was calculated.
- The simulated company has customers and price lists. A company that is loaded already gets them with `make up`, except
  that its old sales still name `RETAIL` as their source and not the customer of the store.
- `make bc-test` compares the prices with those of Business Central's own code.
- One more login, `nav_webshop`. `make env` adds its password to an `.env` from an older version.
- `make` lists the commands by what they are for.

## 0.4.0 (2026-12-24)

- `stocktaking/`: an app in Object Pascal with which several people count a store at once. Scans wait in a file while
  the connection is gone, and each is stored once. A supervisor sees the differences in pieces and in money. `make app`
  builds it and `make count` starts it. `docs/stocktaking.md` says how a count goes.
- The schema `cnt` behind it notices goods that move while people count, and turns a closed count into lines for
  Navision's physical inventory journal.
- `make release` releases a proposal. Its goods count as on their way from then on.
- `business-central/`: an extension in AL that turns a released proposal into transfer orders, one for each store.
  `make bc-up` starts a Business Central for it, and `make transfer` takes the proposals there and brings the orders
  back. `docs/business-central.md` has the details.
- Items have bar codes. A company that is loaded already gets them with `make up`.
- Two more logins, `nav_counter` and `nav_supervisor`. `make env` adds the new passwords to an `.env` from an older
  version.
- The lab's network has a small range of its own, because Docker runs out of the large ones it gives away. The first
  `make up` replaces the old network and the container with SQL Server. The data stays.
- `ARCHITECTURE.md` begins with what must never happen, and says what to do when a part fails.

## 0.3.0 (2026-12-24)

- The reports have old-style namesakes in the schema `old`, with cursors, loops and a function for every row.
  `make compare` runs both on the company that is loaded, compares every row, and shows time and reads.
- `docs/tuning.md`: what was wrong with each, what helped, what did not, and where the two differ on purpose.
- Three new reports: `rpt.StockSheet` (`make sheet`), `rpt.ItemCard` (`make card`) and `rpt.BestSellers`
  (`make best`).
- `ops.SlowStatements` (`make slow`): the statements that took the most time, from Query Store.
- `rpt.StockTurnover` is four times faster. It adds up by item before it looks up the categories, and can use several
  cores that way.
- `dbo.RestoreCopy` stops at the moment even when the log backup before it reaches a little further. Until now such a
  copy could hold what was committed a fraction of a second later. The restore drill noticed it, once in a while.

## 0.2.0 (2026-12-23)

- `nav_admin`, a database for looking after the server: backups that are due by their age, a restore to any
  moment, a weekly restore drill, nightly maintenance and a report on deadlocks. SQL Server Agent runs it in
  four jobs, and `make jobs` shows how they ended.
- `docs/administration.md`: what to do when something was deleted, when the data is gone and when the whole
  computer is.
- Logins for reports, proposals and the operator, each with its own work and nothing else. `make env` adds
  their passwords to an `.env` from an older version.
- The company's database keeps its log until it is backed up.
- SQL Server keeps to 2 GB of memory instead of 4, and its container is stopped if it goes beyond 2.5. The
  setting is now `SQL_MEMORY_LIMIT_MB`, for the whole container. The old `SQL_MEMORY_MB` in an `.env` has no
  effect any more.
- `ops.CheckLedgers` finds value entries without a ledger entry for the same goods. The reports counted them
  and no check saw them.
- `make verify` fails on a warning, and with it the pipeline.
- Needs Docker Compose 2.30 or newer.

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
