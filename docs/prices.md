# Prices and discounts

What something costs depends on who buys it, when, and how many. `price.BestPrice` says it, for one item or for
everything in a store at once. Price lists, price tags and web orders all ask this one function.

## The rule

Navision has a line for every price and for every discount. A line says for which item it is, for whom (everybody, a
group of customers or one of them), from which day to which, and from how many pieces on. Several can be valid at once.
Codeunit 7000 then takes the best for the customer, and `price.BestPrice` does the same:

1. Of the discounts, the largest. Two are never added up.
2. Of the prices, the one that is lowest after this discount. A price line can say that it takes none.
3. Without any price line, the price on the item card.

The discount is taken from the amount of the whole line and rounded once. Three pieces can cost a kopeck more or less
than three times one.

Two things surprise people. The lowest price wins, not the newest one and not the one made for this customer. And a line
for a variant of the item goes before the lines for all of them, even when it is dearer.

## Look at prices

| Command | What it shows |
|---|---|
| `make prices CUSTOMER=S001` | What everything costs in a store. Each store is a customer with its own code, and the web shop is `WEB` |
| `make tags STORE=S001` | The price tags to change before the store opens |
| `make price ITEM=100001` | Every line of an item, and what became of it |
| `make price-problems` | Lines that are wrong, lines that are never taken, and prices below cost |
| `make off-list` | Goods that were sold at another price than the list says, by store and day |

`CARD=CLUB` adds the discount of the club card, and `QUANTITY=3` asks for three pieces. The last day of trade in the lab
is Sunday, 20 December 2026, and new prices begin on the Monday. The commands take that day unless `DATE` says
otherwise.

## "The new price does not work"

In the company called `small`, item 100177 should cost 499 from Monday on. A store calls: the till still takes 10% off
479.

```
$ make price ITEM=100177 CARD=CLUB
Kind|ForWhom|FirstDay|LastDay|FromQty|Value|Verdict
----|-------|--------|-------|-------|-----|-------
to pay||NULL|2026-12-27|1.00|431.10|the whole line
price|everybody|2025-12-22|NULL|.00|479.00|taken
price|everybody|2026-12-21|NULL|.00|499.00|not the lowest
price|item card|NULL|NULL|.00|479.00|there is a price line
discount %|everybody|2026-12-21|2026-12-27|.00|10.00|taken
discount %|group CLUB, items in CLUB|NULL|NULL|.00|5.00|not the largest
discount %|everybody|2026-09-28|2026-10-04|.00|10.00|over
...
```

The new line is valid, but the old one was never given an end, and the lowest price wins. In Navision the old line has
to end on Sunday. `make price-problems` finds every line of this kind, before anybody calls.

## What is left out

Navision can also have prices for a campaign, in another currency, for another unit than the one the item is kept in,
and without VAT. This chain has none of them, and `price.BestPrice` skips such lines instead of guessing. So it does
with a price of zero, which counts in Navision or not, depending on the order of the lines. `make price-problems` lists
all of them.

Business Central has newer price lists beside these tables. Nothing here reads them.

## How long it takes

Measured on GitHub's machines for the pipeline, with four cores:

| | `small` | `full` |
|---|---|---|
| Price list of a store | 0.06 s for 297 items | 0.16 s for 990 |
| Price tags to change in a store | 0.1 s | 0.5 s |
| What is wrong with the price lines | 0.3 s for 2,700 lines | 1.4 s for 51,000 |
| A month of sales against the price list | 1 s | 21 s |

## How it is checked

- Every rule has a test, and random price lists are compared with a copy of Navision's loop.
- `make bc-test` puts random price lists into a running Business Central and asks both sides the same 1,350 questions.
  Codeunit 7000 and the sales line answer there. Price, discount and amount have to be equal every time.
- In the simulated company every sale of the past agrees with the price list of its day. `make off-list` finds nothing.
