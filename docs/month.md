# The month

`make month` makes two files from the reports on a month: an Excel workbook for whoever works with the figures, and a
web page for whoever only reads them. Both are in Ukrainian and say the same.

```bash
make month MONTH=2026-11
make month MONTH=2026-11 AGAINST=2025-11
```

![The page about November](images/month.png)

- The files go to `reports/months`. The page is a single file that needs nothing from outside, so it can go by mail.
- Without `AGAINST` the month is compared with the one before. While a month is not over, its first days are compared
  with as many days of the other one.
- All figures are from one moment. What is posted while the reports run is in none of them.
- In the workbook every total is a formula that follows the filters. The page has the items that matter most, and the
  workbook has them all.

Each part is also a command of its own.

| Command | What it shows |
|---|---|
| `make margin` | What changed the margin, by category. `BY=store` and `BY=item` show it the other ways |
| `make abc`, `make matrix` | Every item with its letters, and the nine classes together |
| `make aged`, `make oldest` | How long the stock has been in the company, and what has been there for too long |
| `make reconcile`, `make causes` | The value of the stock against the general ledger. [general-ledger.md](general-ledger.md) is about that |

## What changed the margin

The margin is what the goods were sold for without VAT, less what they cost. `rpt.MarginChange` compares two periods for
every item in every store, and divides the change among five causes:

| | |
|---|---|
| Price | the pieces sold now, times what a piece brings in more than before |
| Cost | the same pieces, times what a piece costs less than before |
| Quantity | the pieces sold more or fewer, times the margin that a piece had before |
| New goods | the margin of what the chain did not sell before |
| Gone goods | the margin that was lost with what it no longer sells |

Together they are the whole change. In `small`, November brought 210,000 hryvnias less than October, with almost the
same sales:

```
$ make margin
Code|Name|...|MarginPercentBefore|...|MarginPercentNow|Change|PriceEffect|CostEffect|QuantityEffect|NewGoods|GoneGoods
DIAPERS|Підгузки|...|6.9|...|1.0|-226343.28|-191458.19|-44561.30|10190.65|.00|-514.44
SHOES|Взуття|...|37.2|...|39.5|-186209.61|46975.96|-6128.43|-222535.21|1166.72|-5688.65
...
TOYS|Іграшки|...|35.7|...|35.5|455878.71|20643.27|-49703.66|485618.24|4086.58|-4765.72
```

More toys were sold, as every November, and fewer shoes. Nobody has to explain that. Diapers sold as well as before and
brought in almost nothing: promotions with up to 30% off took 191,000, and the goods had become dearer as well. That is
something to talk about with whoever plans the promotions.

## ABC and XYZ

ABC says how much an item brings in: A are the items that make the first 80% of the sales, B the next 15%, C the rest.
N sold nothing. XYZ says how evenly an item sells: how far its weeks are from what was to be expected, on average, in
percent of a usual week. X stays within 25%, Y within 50%, Z is above.

Two things make the difference to a simple calculation:

- **The season is taken out.** Every toy sells twice as much in December, and that surprises nobody. So a week is
  compared with what the other items of the category did in it. School goods have their season in August: against an
  average week the usual one varies by 74%, and against its season by 32%. In `small`, 119 items are X this way, and
  only 75 without it.
- **Weeks without goods do not count.** An empty shelf says nothing about what customers want.

| | X, even | Y | Z, by chance |
|---|---|---|---|
| **A**, most of the sales | Order automatically, and never run out | Keep a reserve for the weeks above | Look at every order |
| **B** | Order automatically | Keep a small reserve | Order what customers ask for |
| **C**, the rest | Order rarely, and much at once | Keep in the larger stores | Ask whether it is worth its shelf |

![The nine classes](images/classes.png)

At the end of November, 64 items in AX make 58% of the sales and hold 54% of the money in stock. The 265 items in CZ
make 3% of the sales and hold 6%. On the page a click on a class shows its items.

`make abc BY=margin` sorts by margin instead of sales. `WEEKS=52`, `STORE=S001` and `CATEGORY=TOYS` choose what to look
at.

## How long the goods have been there

Navision has a report on the age of the stock. It takes the day on which the goods came to the place where they are, so
what went from the warehouse to a store is new again. `rpt.StockByArrival` goes back from the store to the van, from the
van to the warehouse and from there to the day of the purchase. In each place the goods that came first are the first to
go.

`make oldest` lists what has been in the company for more than 180 days, those with the most money in them first. It
says when a piece was last sold there, and which other store sells most of them. A pushchair that has stood in S003
since May belongs in S005, which sells one from time to time.

## How long it takes

Measured on GitHub's machines for the pipeline, with four cores:

| | `small` | `full` |
|---|---|---|
| `make month` | 9 s | 5 min |
| `make margin` | 0.1 s | 5 s |
| `make abc` | 0.7 s | 17 s |
| `make aged` | 2.5 s | 1 min 5 s |

## How it is checked

- The effects are compared with a calculation by hand on random sales, and the three views have the same totals to the
  kopeck.
- The age is compared with a simulation in which every piece has a label with the day of its purchase, on random
  purchases, transfers, sales and returns.
- The stock in the age report, in the classes and against the general ledger is that of the value entries.
- A test posts a sale while the month is being read. No figure has it.
- Every formula of the workbook is worked out again by a test, and has to give what the program has written beside it.
- Names that look like formulas or like HTML stay text.

## What is left out

Navision corrects the cost of a sale when the vendor's invoice comes later, and dates the correction like the sale. So
the margin of an old month can change, and a file that was made before does not know it. Goods sent back to a vendor
count as the oldest pieces in the place that they leave.
