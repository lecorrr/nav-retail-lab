# The stock and the general ledger

The value of the goods is in the books twice. The value entries have it piece by piece, and the general ledger has it
in total, on the accounts for goods. The two should agree on every day. When they do not, `make reconcile` says by how
much, and `make causes` says why.

## How cost gets into the general ledger

A sale, a purchase or a transfer is posted with its cost, but only to the value entries. Navision keeps a list of those
that wait, and the batch job "Post Inventory Cost to G/L" takes them over. Two setup tables tell it the accounts:

| Table | Says | In the lab |
|---|---|---|
| `Inventory Posting Setup` | the account of the goods, by location and kind of goods | 281 in the warehouse, 282 in the stores, 287 on the road |
| `General Posting Setup` | the other side of the entry, by whom the goods came from or went to | 6319 purchases, 902 cost of sales, 947 shortages, 2899 transfers |

Navision can also post the cost at once, with every sale. Then every sale of every till has to wait for its turn in the
general ledger, so companies with many sales let the job do it.

`sim.PostInventoryCost` stands in for the batch job, and `make post-cost` starts it by hand.

## Why they differ

| Cause | What has happened | What to do |
|---|---|---|
| `not posted` | The job has not run for these days, or the setup has no account for the goods. It skips those without a word | Run the job. If the cost still waits, look at the setup |
| `other day` | The cost is in the general ledger on another day than the goods. Mostly the month was closed before the job ran, and its last days went into the next one | Run the job before the month is closed |
| `other account` | The setup or the item card was changed after the cost was posted. What was posted stays where it was | An entry from one account to the other |
| `posted directly` | Somebody posted to the account by hand, and no goods stand behind it | Take it back and post it through the item journal. Then switch off direct posting for the account |
| `broken` | The value entries say that their cost is posted and it is not, or an entry has another amount than the goods behind it | No user can do this. Look for a program that writes to the ledgers, or for a restore that went wrong |

An amount above zero is missing in the general ledger, one below zero is too much there. The causes always add up to the
whole difference, to the kopeck.

## An example

Each of the first four mistakes is in the simulated company. This is `small` at the end of November:

```
$ make reconcile
AccountNo|AccountName|StockValue|Balance|Difference|NotPosted|OtherDay|OtherAccount|PostedDirectly|Broken
---------|-----------|----------|-------|----------|---------|--------|------------|--------------|------
281|Товари на складі|16408991.03|17320488.83|-911497.80|.00|.00|-911497.80|.00|.00
282|Товари в торгівлі|14234793.59|7188659.91|7046133.68|.00|6125995.88|911497.80|8640.00|.00
287|Товари в дорозі|.00|6541935.22|-6541935.22|.00|-6541935.22|.00|.00|.00
```

The stores have goods for 14 million, and their account shows seven. It looks as if half of the goods were gone.
`make causes` tells the story behind it:

```
$ make causes
Cause|AccountNo|LocationCode|FirstDay|LastDay|Amount|OtherAccountNo|OtherDay|Reference
-----|---------|------------|--------|-------|------|--------------|--------|---------
other account|281|S003|2025-12-22|2026-01-18|-911497.80|282|NULL|NULL
other account|282|S003|2025-12-22|2026-01-18|911497.80|281|NULL|NULL
other day|282|S001|2026-11-30|2026-11-30|845815.55|NULL|2026-12-01|NULL
other day|282|S002|2026-11-30|2026-11-30|730559.05|NULL|2026-12-01|NULL
...
posted directly|282|S002|2026-11-30|2026-11-30|8640.00|NULL|NULL|АКТ-14, BUH02: Нестача за актом
other day|287|TRANSIT|2026-11-30|2026-11-30|-6541935.22|NULL|2026-12-01|NULL
```

- Store S003 was set up as a copy of the warehouse. Its first four weeks went to the account of the warehouse, and
  nobody has moved them since.
- On 30 November the vans arrived in the stores. The month was closed before the job had run for that day, so in the
  general ledger the goods of ten stores were still on the road.
- On the same day an accountant wrote off 8,640 for a shortage in S002, and the goods are still in the stock.

On 20 December, the last day of trade, that day's sales wait for the job. `make post-cost` posts them, and
`make reconcile DATE=2026-12-20` shows what is left: the account of S003 and the shortage.

## What Navision shows

Its newer versions and Business Central have a window for this, "Inventory - G/L Reconciliation". It compares the
totals, then tries one cause after another and names the first that fits. That does for a company with one kind of
mistake. Here every cause has its amount, its account, its place and its days, and an entry made by hand has its
document and who posted it.

## What is left out

Expected cost (goods that have come and are not invoiced yet), production, and dimensions other than the store. Entries
that belong to a closing date count for their day.

## How long it takes

Measured on GitHub's machines for the pipeline, with four cores:

| | `small` | `full` |
|---|---|---|
| `make reconcile` | 1.1 s | 55 s |
| `make causes` | 0.9 s | 44 s |

## How it is checked

- `make bc-test` takes 250 movements of every kind into a running Business Central, three times, with a blocked account
  and a store that has none. Microsoft's code for the batch job makes the same entries as `sim.PostInventoryCost`, down
  to their text, and leaves the same goods waiting. Its reconciliation finds the same balances and the same difference.
- A test lets everything happen to the books in any order: goods move, the job runs, the setup and the item cards
  change, somebody posts by hand. Every cause has to have the amount that a simple calculation next to it gives.
- `ops.CheckLedgers` looks every night for entries out of balance, for cost that is called posted and is not, and for
  cost that nobody will ever post.
