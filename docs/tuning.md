# Old reports, rewritten

Five reports exist twice. Those in `rpt` are the ones to use. Their namesakes in `old` do the same job the way it
used to be done: with loops, cursors, a function for every row and `NOLOCK`. They were written for this lab, in the
manner of those that gather in a Navision database over the years.

The new ones return the same rows for a fraction of the work. This page has the figures, what was wrong with each,
and the few cases where the two differ on purpose.

## Before and after

`small`, 450,000 entries in each ledger:

| Report | Time before | after | Reads before | after |
|---|---|---|---|---|
| `StockOnDate` | 3.6 s | 0.16 s | 549,000 | 20,000 |
| `StockTurnover`, 12 weeks | 8.5 s | 0.15 s | 991,000 | 12,000 |
| `StockSheet`, 12 weeks | 4.1 s | 0.33 s | 1,950,000 | 21,000 |
| `ItemCard`, one item in one store | 1.8 s | 0.005 s | 1,420,000 | 2,100 |
| `BestSellers`, 12 weeks | 1.0 s | 0.06 s | 118,000 | 19,000 |

`full`, 11 million entries:

| Report | Time before | after | Reads before | after |
|---|---|---|---|---|
| `StockOnDate` | 6.4 min | 5.7 s | 29,600,000 | 510,000 |
| `StockTurnover`, 12 weeks | 8.5 min | 5.5 s | 23,700,000 | 278,000 |
| `StockSheet`, 12 weeks | 7.1 min | 7.5 s | 48,200,000 | 414,000 |
| `ItemCard`, one item in one store | 7.4 s | 0.01 s | 1,710,000 | 5,100 |
| `BestSellers`, 12 weeks | 2.4 min | 5.3 s | 11,100,000 | 361,000 |

`make compare` measures it again on the company that is loaded. It runs both versions of each report with the same
arguments, compares every row, and fails if one differs. It prints the result at the end, after half a minute for
`small` and 25 minutes for `full`.

- Time and reads come from `sys.dm_exec_procedure_stats`. `SET STATISTICS IO` leaves out what functions read: for
  `old.StockOnDate` it shows 1,326 reads, and the server counted 541,000.
- A read is one page of 8 KB, taken from memory. It is the better measure: the time depends on the machine, and the
  reads hardly do. These times are from machines with 4 cores.
- Catching the rows to compare them adds about two reads for each row, to the old and the new alike.

## What was wrong

### StockOnDate: a function for every row

`old.StockQuantity` returns the stock of one item in one location. It takes 0.13 ms and 14 reads, and the report calls
it 17,625 times: once for each of 600 items in 12 locations, and three times more for each of the 3,475 that are in
stock. One of the three is hidden. `NULLIF(f(x), 0)` is short for a `CASE` that calls `f` twice. `old.StockCost` adds
another 10,675 calls.

The plan shows none of this. Its estimated cost is 0.07, and that of the new report 11.4, so by the plan alone the old
one would win.

`rpt.StockOnDate` goes through the totals once and adds up everything by location and item.

### StockTurnover: a loop over the days

The average stock of a period is the average of every evening. The old report works out one evening after the other and
adds up all entries so far each time, 85 times for 12 weeks. A longer period costs more, and so does every year of
history.

The new one reads them once. An amount posted on a day is there that evening and every evening after it, so it counts
as often as there are days left. That takes no loop and no calendar.

One step was left in the new report itself. It looked up the category of every row and then added up. Now it adds up by
item and looks up 600 items. SQL Server could not split the first version over several cores and can split this one:
0.17 s instead of 0.66, for the same CPU time.

### StockSheet: a query for every figure

A cursor walks through 4,134 pairs of location and item, and seven queries fetch seven figures for each. That makes
28,938 queries, and none of them is slow.

The new one puts every entry into its column with `CASE` and adds up all columns in one pass.

The cursor itself is not the problem. `LOCAL FAST_FORWARD`, the usual advice, changed nothing here.

### ItemCard: a balance from the beginning

The old card finds the balance after each movement by adding up all movements before it. For that, SQL Server builds an
index of the whole `small` ledger in `tempdb`, uses it for a card of 382 lines, and throws it away. The plan calls it an
`Index Spool`.

There is a second fault. The card takes the item number as an `int`, and in the ledger it is text. SQL Server converts
the ledger's side of the comparison, so it has to read every entry to find those of one item. One change at a time, for
the busiest item in one store of `small`:

| Change | Time | Reads |
|---|---|---|
| None | 1.84 s | 1,419,000 |
| The right type alone | 1.75 s | 1,405,000 |
| `SUM() OVER` for the balance alone | 0.06 s | 15,000 |
| Both | 0.002 s | 1,300 |

Whoever fixed the type first would have seen no difference and might have put it back.

### BestSellers: a place found by counting

The place of an item is one more than the number of items that sold better. The old report counts them, and goes through
all goods sold for each of the goods sold: 2,909 times 2,909 in `small`. `full` has 13 times as many goods and took 140
times as long.

They are in a table variable. SQL Server expects one row there, and sees no reason to look for a better way.
`OPTION (RECOMPILE)` makes it look at the real number, and alone brings 1.0 s down to 0.26. The new report sorts once,
with `RANK() OVER`, and needs 0.06.

## Would a newer SQL Server have done it?

`nav_lab` runs at compatibility level 140, which is SQL Server 2017. From level 150 on, SQL Server
[turns some functions into joins and counts the rows of table variables](https://learn.microsoft.com/en-us/sql/relational-databases/performance/intelligent-query-processing-details)
by itself. At level 160, on `small`:

- `old.BestSellers` took 0.26 s instead of 1.0, the same as with the hint.
- `old.StockOnDate` got slower: 6.1 s instead of 3.6. Its functions became joins, and those read seven times as much.
- The loop, the cursor and the card took as long as before.

## Standard edition

The lab runs on Developer edition, which can do all that Enterprise can. That flatters the old reports: they name the
ledgers, and SQL Server takes the SIFT totals instead wherever it can. On Standard edition
[it does not](https://learn.microsoft.com/en-us/sql/sql-server/editions-and-components-of-sql-server-2022). With the
totals out of reach `old.StockOnDate` took 8.3 s instead of 3.6, `old.StockTurnover` 18 s instead of 8.7, and
`old.StockSheet` 5.5 s instead of 4.1. That was measured with `CONCAT_NULL_YIELDS_NULL` switched off, which has the same
effect on indexed views.

The new reports ask for the totals by name, through `nav.[Value Entry Totals]` and its `NOEXPAND`, and get them on
every edition. Only the card needs single entries and reads the ledger itself.

## Where the two differ

Four things that the old reports get wrong were not carried over. `tests/test_old_reports.py` has a test for each.

- **Closing dates.** Navision posts the closing of a year at 23:59:59. `[Posting Date] <= @ToDate` stops at midnight
  and leaves those entries out.
- **What is not committed.** `NOLOCK` counts the entries of a posting that is still going on and may yet be rolled
  back. The new reports see the last committed state, and do not wait for the posting either, because the database
  keeps row versions.
- **Deleted items.** `old.StockOnDate` and `old.StockTurnover` start from the item table or join it, and lose the goods
  of an item that is gone.
- **Item numbers with letters.** A single `A-100` in the ledger breaks the old card for every item, because all numbers
  are converted before they are compared.

## What was left alone

No index was added. The ledgers have the keys and totals that Navision gave them, and those were enough. Each further
one would be paid for by every posting, and one that Navision does not know of may be lost when it rebuilds a table.

## Finding the next one

`make slow` lists the statements that took the most time in the last seven days, from Query Store. After a comparison on
`small`, shortened:

```
Module|Runs|TotalSeconds|AverageMs|AverageReads|Plans|Statement
old.StockTurnover|85|6.739|79.29|11517|1|INSERT INTO @DayValue (Day, CategoryCode, StockValue) SELECT ...
old.StockOnDate|1|3.265|3264.73|552960|1|SELECT l.[Code] AS LocationCode, l.[Name] AS LocationName, ...
old.StockQuantity|17625|1.773|.10|14|1|SELECT @Quantity = SUM([Quantity]) FROM nav.[Item Ledger Entry] ...
old.ItemCard|1|1.478|1478.24|1421933|1|SELECT e.[Location Code] AS LocationCode, ...
```

Read `Runs` before `AverageMs`. Nobody who looks for slow queries would stop at a function that takes a tenth of a
millisecond. It is on the list because of its 17,625 runs. The time of a report includes that of the functions it calls.

To rewrite another report the same way, put the old one into `old` under the same name, add it to the lists in
`old.CompareReports` and `tests/test_old_reports.py`, and change the new one until both agree that only the figures for
time and reads are different.
