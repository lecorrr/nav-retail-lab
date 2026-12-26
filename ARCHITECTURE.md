# Architecture

Two SQL Server databases: `nav_lab` holds the company, and `nav_admin` looks after it. Around them are an app that
counts stores, an extension for Business Central, and programs that write tax invoices and talk to BAS.

## What must never happen

| | What prevents it |
|---|---|
| Something other than Navision's posting changes a ledger | No procedure outside `sim` writes to Navision's tables, and no login may |
| The same goods are promised twice | Everything that gives goods away asks one view, `stock.Promised`, under a lock |
| A customer pays another price than he was shown | An order carries the amount of each line, and is refused when the price is another by then |
| A store is sent the same goods twice | A released proposal counts as on its way. Its orders are created once, in one transaction, under a lock |
| A scan is lost, or counted twice | It is on the disk before the app shows it, and the app sends it until it gets an answer. The database keeps one scan for each id |
| The stock and the general ledger differ, and nobody can say why | `rpt.LedgerDifferences` divides the difference among five causes, and nothing is left over |
| A receipt does not come, and nobody notices | A till numbers its documents without a gap, and its Z report has to agree with them. A day that is not complete gets no tax invoice |
| A day is taxed twice | There is one invoice for a day. Its number follows from the day, and the tax service does not register a number twice for a day |
| BAS lacks a document, or has it twice | What BAS has not confirmed is in every message, and a document takes the place of the one before it |
| One figure of a report contradicts another | The month is read in one snapshot, however long it takes |
| A stock count hides that goods moved in the meantime | Every scan says up to which ledger entry the app knew. A count with later entries does not close |
| Damage to a ledger stays unnoticed | `ops.CheckLedgers` looks for it every night, and ends with an error when it finds any |
| A backup turns out to be useless on the day it is needed | Each is read back at once, and every week one is restored and has to prove itself |

A test stands behind each of them.

## The parts

In `nav_lab` everything of Navision's sits in `dbo`, everything of the lab's in schemas of its own, and a thin
layer between the two is the only place that knows the company's name.

```mermaid
flowchart LR
    sim["sim<br>simulated trade"] -->|item journal| dbo
    dbo[("dbo<br>Navision tables, keys, SIFT views")] --> nav["nav<br>company layer"]
    nav --> rpt["rpt<br>reports"]
    nav --> repl["repl<br>replenishment"]
    nav --> price["price<br>what something costs"]
    price --> rpt
    price --> web["web<br>web orders and offers"]
    nav --> stock["stock<br>what is promised"]
    repl <--> stock
    stock <--> web
    web <--> shop["the web shop"]
    nav --> cnt["cnt<br>stock counts"]
    rpt --> month["reports/<br>the month as a workbook and a page"]
    tills["the tills"] --> till["till<br>receipts"]
    till --> rpt
    till --> vat["vat<br>tax invoices"]
    nav --> vat
    vat --> bas["bas<br>what BAS has to know"]
    nav --> bas
    vat --> medoc["accounting/<br>files for M.E.Doc"]
    bas <--> books["accounting/<br>messages to BAS and back"]
    nav --> ops["ops<br>ledger checks"]
    nav --> old["old<br>the reports as they were"]
    cnt <--> app["stocktaking/<br>the app in the stores"]
    repl <--> tool["send_proposals.py"]
    tool <--> bc["Business Central<br>with the extension"]
    agent["SQL Server Agent"] --> admin["nav_admin<br>backups, restores, maintenance"]
    agent --> ops
    agent --> web
    admin --> files[("/backup")]
```

| Schema | What it holds | May read | May write |
|---|---|---|---|
| `dbo` | Navision's tables, in Navision's form | | |
| `nav` | A synonym per Navision table, views over the SIFT totals | `dbo` | nothing |
| `price` | The rule that says what something costs | `nav` | nothing |
| `stock` | What is promised of the goods in stock, and to whom | `nav`, `repl`, `web`, `util` | nothing |
| `rpt` | Reports, one procedure each | `nav`, `price`, `web`, `till`, `util` | nothing |
| `repl` | Replenishment proposals, from the calculation to the numbers of their orders | `nav`, `stock`, `util` | `repl` |
| `web` | Orders from the web shop, and the prices and the stock that it shows | `nav`, `price`, `stock`, `util` | `web` |
| `till` | Receipts and Z reports as the tills have sent them, and what is missing | `util` | `till` |
| `vat` | The daily tax invoices | `nav`, `till`, `util` | `vat` |
| `bas` | What BAS has to know, and how far each piece has got | `nav`, `till`, `vat` | `bas` |
| `cnt` | Stock counts: scans as they came in, recounts, and the result | `nav` | `cnt` |
| `ops` | Checks on the ledgers, where the time goes, and the marks that a restore drill leaves | `nav` | nothing |
| `old` | The reports as they used to be written, and the comparison with `rpt` | `nav`, `rpt`, `sim` | nothing |
| `sim` | Stands in for Navision's posting code, up to the general ledger, and for the tills. Fills the company with trade and prices, and brings the orders back from Business Central | `nav`, `repl`, `web`, `till`, `util` | `nav`, `sim`, and what has to be set up in `web`, `till`, `vat` and `bas` |
| `util` | A table of numbers, and the time in Kyiv | | |

| Login | May | Used by |
|---|---|---|
| `nav_reports` | run the reports | `make stock`, `make tags`, `make month` and so on |
| `nav_webshop` | see prices and what can be ordered; quote, place, look at and cancel orders | `make rush` |
| `nav_planner` | calculate, read, release and cancel proposals, and record their orders | `make proposal`, `make release`, `send_proposals.py` |
| `nav_counter` | record scans, and nothing that tells what the books say | `make count` |
| `nav_supervisor` | everything in a stock count | `make count ROLE=supervisor` |
| `nav_accountant` | make the tax invoices and read them, exchange messages with BAS | `make invoices`, `make exchange`, `make exchange-drill` |
| `nav_operator` | check the ledgers, see what is slow, start the jobs and see how they ended, read the deadlock report | `make verify`, `make slow`, `make jobs` and so on |
| `sa` | everything | setting up, loading, restoring, comparing, `make transfer`, `make post-cost`, `make receipts` |

None of the first seven can read a table or make a backup of their own. The program that sends the documents of the
tills would have the role `Till`, which can do that and nothing else. Here `make receipts` does it.

`tests/test_conventions.py` fails when a file outside the company layer names the company, or when
anything but `sim` writes to a Navision table.

## When something fails

| What | What happens | What to do |
|---|---|---|
| The network between a store and the server | Counting goes on, and the scans are sent later | Nothing |
| The app, or its computer | Every scan that was shown is in its file | Open the count again on that computer |
| Business Central, or the program that takes proposals there | The proposal stays released. Whatever had been done is found again | `make transfer` again |
| A line of a proposal: an item is blocked, a route is missing | No order is created, and the message names every such line | Correct them, then `make transfer` again |
| The connection of a store, or a till | Its documents come later, or twice. The tax invoices of these days wait | `make tills` names the store, `make till-causes` the numbers |
| A message to BAS or from it, or BAS itself | The next message has everything that BAS has not confirmed | `make exchange` again |
| BAS refuses a document | It is listed with the reason, and not sent again by itself | Do something about the reason, then `make exchange AGAIN=1` |
| The answer to a web order gets lost | It was placed or it was not | The shop sends it again. It is placed once, and the answer is the same |
| Goods that were promised are gone: sold at the till, or never found | The order stays open | `make at-risk` names it, and whose turn it was |
| The job that settles web orders | Goods that have gone out count as reserved as well, so less is offered than there is | `make jobs`, then [docs/administration.md](docs/administration.md) |
| The job that takes cost into the general ledger | The cost waits, and nothing is posted by half. `make reconcile` shows it as not posted | `make post-cost` |
| A calculation, half way | Nothing has changed | Run it again |
| A scheduled job | `make jobs` shows why and ends with an error. Nobody is told by mail | [docs/administration.md](docs/administration.md) |
| Somebody deletes the wrong thing, or the data is gone | At most 15 minutes are lost | [docs/administration.md](docs/administration.md) |
| The database is restored to an earlier moment | The next message to BAS says everything there is, and BAS drops the rest. The tax invoices that are made again have the numbers that they had | `make invoices` and `make exchange`, after the tills have sent their documents again |
| The database is restored to a moment in the middle of a count | The scans after that moment are gone, and the apps take them for stored | Cancel the count and start a new one |

## Decisions

**Navision's tables are read, never written.** On a real system the ledgers belong to the application: it numbers
entries, applies them to each other and keeps the general ledger in step. A procedure that wrote to them would skip all
of that. So the replenishment leaves a proposal in its own tables, and the transfer orders are created by code inside
Business Central. The differences of a stock count go into a file for Navision's journal. The price is a step more, and
a program that carries things over.

**A scan is written down once and never changed.** What was counted is the sum of the scans. A mistake is taken back by
a scan with a negative quantity, and a recount leaves the older ones out. So it can always be said who counted what and
when, and the same scans can be sent again without harm. The price is a sum over all scans for every list of
differences.

**The ledger's entry numbers tell the order of things, not clocks.** The clocks of twenty computers do not agree, and a
scan can arrive hours late. The number of the newest entry says exactly what the app could know. This relies on Navision
numbering its entries one posting after another.

**One function for prices.** The tag on the shelf, the page of the web shop and the order ask `price.BestPrice`, so they
cannot say different things. It is an inline function, so it becomes a part of the query that asks, for one item or for
a whole store. The rule is that of Navision's codeunit 7000, and a test asks both the same questions in a running
Business Central. The price is that whoever changes codeunit 7000, as companies do, has to change this function too.

**Reservations of our own, and not Navision's.** Navision can tie goods to a sales order, but a web order only becomes a
document there when the goods go out. So it is kept in `web`, and everything here that gives goods away asks
`stock.Promised`. The price is that Navision does not know: a till can sell what is reserved. Every store keeps one
piece of everything back for that reason, and a report names the orders whose goods are gone.

**Locks with a name, not on rows.** Stock is a sum over many rows, and none of them stands for "item 100001 in S001".
`sp_getapplock` locks exactly that. Orders for other goods never wait, and those for the same goods take turns. The
price is that everything which promises goods has to know the name of the lock.

**What a customer can put right is an answer, what a program did wrong is an error.** A line that is sold out or has
another price comes back as a row that says so. A place that does not exist or a number used twice is an error.

**The web shop keeps a copy of prices and stock.** Its pages need no answer from this server, and every five minutes it
asks for what is new. The price is that a page can be wrong for five minutes. The order is not, because it is checked
again.

**Tax invoices are made from the receipts, not from the ledger.** The tax service has the same receipts and compares.
The ledger may lack a sale that Navision did not take, and it has one price a day for an item in a store. The price is
that one till without a connection holds up the invoice of the whole chain.

**The number of a tax invoice follows from its day.** A counter would forget its last steps when the database is
restored, and the same day would be registered under two numbers. The tax service leaves the order of the numbers to the
company, and refuses only the same number for the same day. The price is that other invoices of the company have to stay
out of these numbers.

**Two programs that agree by numbers, and nothing between them.** BAS belongs to somebody else and is restored by
somebody else, so neither side can rely on what the other had yesterday. Each message says what its sender has taken,
and repeats what the other has not confirmed. A folder is enough to carry it. The price is that a document can go out
several times, and that a store's day has to look the same each time it is written.

**BAS gets a store's day, not its receipts.** The accountants book the sales by rate and by category, and the receipts
stay here. The price is that a question about one receipt cannot be answered in BAS.

**A difference is traced, not guessed.** Navision tries one cause after another and names the first that fits. Here
every posting is followed back to the goods behind it: when they moved, where, and the account that they belong to
today. So each cause has its amount, and the causes add up. The price is that every posting ever made is read, which
takes a minute for eleven million value entries.

**Goods get old in the company, not in a place.** The age of the stock goes back through every transfer to the purchase.
Otherwise the warehouse would make old goods new by sending them to a store. The price is a report that takes longer
than any other, and that relies on ledgers which are in order.

**The month is read in one snapshot.** `READ_COMMITTED_SNAPSHOT` gives every statement a moment of its own. A dozen
reports one after another would be of a dozen moments, and the sales of one sheet would not be those of the next. So the
program asks for snapshot isolation. The price is that `tempdb` keeps what is changed in the meantime.

**The workbook has formulas, and their results with them.** Totals follow the filters, and everybody can see where a
figure comes from. A preview in a mail or on a phone does not calculate, so the program writes the results as well. The
price is that everything is worked out twice. A test compares the two.

**The page is one file.** Its styles, its script and its figures are inside, and it forbids the browser to load
anything else or to run another script. So it can go by mail and be kept for years. The price is a quarter of a
megabyte, and that only the items that matter most are in it.

**The app calls procedures and nothing else.** Rights, locks and rules are in one place, and a test of a procedure
covers every app. The price is that app and procedures have to change together. One test calls each of them from
Pascal.

**The program between the databases keeps no notes.** It asks both sides what is there and does the next step. A program
with notes of its own would have to be right about them after every crash. The price is a few more requests.

**The extension keeps the proposal in tables of its own.** The planners see where an order came from, all lines can be
checked before the first order, and a number that comes twice is refused by the primary key.

**Business Central on Linux, from a community project.** Microsoft ships it for Windows only, and without a server to
run on, the extension would be untested. The price is 10 GB of disk, and a version that Microsoft replaces every month.
It is apart from the rest: the lab works without it.

**One place for the company name.** Navision puts the company in every table name
(`Lab Retail$Item`). Synonyms in `nav` hide it, so the procedures work for another company once
`V003__company_layer.sql` points at it, and they read better.

**SQL Server 2022, at compatibility level 140.** Level 140 is SQL Server 2017, the version Microsoft
[confirmed for Navision 2015 to 2018](https://www.microsoft.com/en-us/dynamics-365/blog/?p=16225).
Nothing in `nav_lab` uses syntax newer than that; `nav_admin` belongs to the server and needs 2022. The
container is pinned to an exact build; the comments in `compose.yaml` say why it is not the newest.

**One core per query by default.** Microsoft's [advice for
Navision](https://learn.microsoft.com/en-us/previous-versions/dynamicsnav-2018-developer/installation-considerations-for-microsoft-sql-server)
is a maximum degree of parallelism of 1, because its own queries are many and short. The reports and the replenishment
scan whole ledgers, so those statements ask for four with a hint.

**Row versions for reports.** With `READ_COMMITTED_SNAPSHOT` on, a report neither waits for posting
nor holds it up, and needs no `NOLOCK`, which can read entries twice or miss them.

**No indexes of our own on Navision's tables.** Navision creates and drops them from its own definitions, and every
further one is paid for by each posting. The reports get by with its keys and its running totals, and
[docs/tuning.md](docs/tuning.md) has what that brought.

**The old reports stay in the database.** They are the proof that the new ones give the same rows, on any company that
is loaded and not only in the tests. No role may run them.

**Migrations with Flyway.** Tables change through numbered files that are never edited once applied.
Procedures, functions and views are `CREATE OR ALTER` in files that Flyway runs again whenever they
change, so a procedure's history is its file's history.

**Integrity is checked, not enforced.** Navision keeps no foreign keys or check constraints in SQL,
and adding them would break its own posting and table changes. `ops.CheckLedgers` looks for the damage
instead. The lab's own tables have constraints for every rule.

**Administration in a database of its own.** `nav_admin` holds the procedures for backups, restores,
maintenance and jobs, and what they did. Restoring the company, or losing it, takes none of that along.
A server that holds nothing but the backup files can still restore them.

**Backups by age, not by the clock.** SQL Server Agent does not make up for what it missed, and a lab is off
at night. So one job runs every 15 minutes and takes whichever backup is due. On a server that never sleeps,
`@Kind` and a schedule of its own put the full backup into the quiet hours.

**A restore reads the files, not `msdb`.** `msdb` knows every backup and is the usual source for a restore
script. It is also on the server that was lost. `dbo.RestoreCopy` reads the headers of the files and follows
the log sequence numbers from one to the next.

**Pages by how full they are, not by fragmentation.** The old rule, reorganize from 5% and rebuild from 30%,
is about the order of pages, which an SSD does not care for. Half-empty pages take up memory, and that is
scarce here. For many databases Ola Hallengren's scripts would be the better choice; for one, a hundred lines
that can be read in a sitting are.

## Error numbers

| Range | From |
|---|---|
| 51001 to 51099 | `repl` |
| 52001 to 52099 | `rpt` |
| 53001 to 53099 | `sim` |
| 54001 to 54099 | `ops` |
| 55001 to 55099 | `nav_admin` |
| 56001 to 56099 | `old` |
| 57001 to 57099 | `cnt` |
| 58001 to 58099 | `web` |
| 59001 to 59099 | `till` |
| 60001 to 60099 | `vat` |
| 61001 to 61099 | `bas` |
