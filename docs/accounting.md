# The accounts of the stores

What the stores sell does not end in Navision. The tax service gets every receipt. M.E.Doc gets a tax invoice for every
day. BAS, where the accountants keep the books, gets the sales and the goods that came in. This part takes what the
tills have issued, compares it with the sales in Navision, makes the tax invoices and keeps BAS up to date.

```mermaid
flowchart LR
    tills["the tills"] -->|"receipts, Z reports"| till["till<br>what the stores sold"]
    till --> vat["vat<br>tax invoices"]
    till --> rpt["rpt<br>tills against the ledger"]
    nav["nav<br>Navision's ledger"] --> rpt
    vat -->|"XML files"| medoc["M.E.Doc"]
    vat --> bas["bas<br>what BAS has to know"]
    nav --> bas
    bas <-->|"numbered messages"| books["BAS"]
```

November, from start to end:

```bash
make receipts
make tills
make till-causes
make invoices
make exchange
make late-receipts
make invoices exchange
make exchange-drill
```

The tills are simulated: `make receipts` turns the sales in the ledger into 17,000 receipts, and a few things go wrong
on the way. One store has no connection for a day, another one has the prices of last week. `make late-receipts` is the
moment when every store is connected again.

## Receipts

A till sends its documents in the form in which the tax service gets them, `check01.xsd` for receipts and `zrep01.xsd`
for the Z report at the end of a shift. `till.TakeDocuments` stores them.

- A till numbers everything it issues without a gap. So a number that is missing is a document that has not come, and
  nobody has to guess whether a day is complete.
- A package may come twice, late or in any order. Each document is stored once.
- When a number comes again and says something else, nothing of the package is stored. One of the two documents is not
  what the till has issued, and somebody has to look at it.
- The Z report has to agree with the receipts of its shift.

`make tills` compares the stores with the ledger, and `make till-causes` lists what differs, by day:

```
$ make till-causes
Day|LocationCode|Cause|Items|Quantity|Amount|Note
---|------------|-----|-----|--------|------|----
2026-11-06|S001|not posted|1|-2.000|-281.67|100003 Іграшки 100003
2026-11-12|S003|no receipt|48|73.000|32769.73|till 1: documents are missing from number 6324 on
2026-11-16|S002|other price|13|.000|-723.11|
2026-11-18|S002|no receipt|4|4.000|2296.68|till 1: documents are missing from number 6103 on
```

| Cause | What has happened | What to do |
|---|---|---|
| `no receipt` | Navision has the sale, and there is no receipt for it. Either the receipt has not come, or the sale was posted twice | The note names the numbers that are missing. Have the store send that day again. If nothing is missing, look for the second posting |
| `not posted` | The goods are on a receipt, and Navision has not taken them. By its books there were none, or the item is blocked | Correct the stock or the item, and post the sale |
| `other price` | The pieces agree and the money does not. A till had an old price list, or somebody gave a discount by hand | Send the till its prices. `make price` shows what the item had to cost on that day |

An amount above zero is missing on the receipts, one below zero in the ledger. The three causes always add up to the
whole difference. The ledger has amounts without VAT and one entry a day for an item in a store, so the receipts are
brought to that first. What is left is a real difference and never rounding.

Whoever pays in cash pays a sum rounded to 50 kopecks, because smaller coins are going out of use. The receipt has both
sums. The VAT belongs to the one before the rounding, and BAS gets the difference as an amount of its own.

## Tax invoices

Every sale with VAT needs a tax invoice. For people who buy in a store a company may make one a day for all of them.
`make invoices` makes these for a month, one for the whole chain, and writes each as an XML file that M.E.Doc imports:
form J1201016, reason 11.

- **A day waits until all its documents are here.** The tax service has the same receipts, and an invoice that was
  registered too early can only be put right with another document. The list says what a day waits for.
- **An invoice is made once.** What is in it stays, and writing the file again gives the same bytes. If a receipt comes
  for a day that has its invoice, from a till that nobody had entered, the command says so and fails.
- **Its number follows from its day:** 11300 for 30 November. A database that was restored gives it the same number once
  more, and the tax service does not register a number twice for a day. So a day cannot be taxed twice. Other invoices
  of the company need other numbers.
- **Goods free of VAT get an invoice of their own**, with the code of the benefit and the article of the law.
- **What cannot be described waits too:** an item without a tariff code or a country of origin, an imported one whose
  code has fewer than ten digits, or a sale without VAT that nobody has given a reason for.
- **Every file is checked against the tax service's schema** before it is written.

### To the kopeck

Prices in a store contain the VAT, and the form wants every line without it. Rounding each line would make the lines of
a day add up to something else than the day. So the base of a line is the difference of two running totals, each of them
rounded. Every line is right to the kopeck, and all of them together are what the day's takings are without VAT.

One sum in six cannot be had at all. With 20% nothing makes 10.05: a base of 8.37 makes 10.04, and 8.38 makes 10.06.
Such an invoice is a kopeck off. The VAT on the Z reports can differ by a little more, since a till rounds it on every
receipt.

### Until when

While martial law is in force, an invoice for the days 1 to 15 has to be registered by the 5th of the next month, and
one for the rest of the month by the 18th. `make invoices` prints the day.

## The exchange with BAS

BAS gets a message with what is new:

| Element | What it is |
|---|---|
| `Store`, `Vendor` | What the documents refer to |
| `GoodsReceived` | A delivery from a vendor, at cost, by store and category |
| `RetailSales` | What a store sold in a day: cash, card and rounding, the sales and the VAT by rate, the sales and the cost by category, and goods of earlier days that came back |

The sales of a day go out once its tax invoice is made. Its VAT is divided among the stores to the kopeck, so BAS has
the same VAT as the tax service.

### How the two stay in step

A message can get lost, and either side can be restored from a backup. So both number their messages, the way the
programs of the BAS family do it among themselves, and each says in every message what it has from the other:

```xml
<Message From="NAV" To="BAS" No="7" TakenNo="6" ConfirmedNo="5" Everything="false">
```

This is the seventh message from Navision. It has taken the sixth of BAS, and it knows that BAS has taken its fifth.
Whatever BAS has not confirmed is in every message until it does, so it does not matter which of them arrive.

| What goes wrong | What happens |
|---|---|
| A message gets lost | The next one has its documents too |
| It comes twice, or after a later one | Its number is not above the last one taken, so it changes nothing |
| A document changes after BAS has it: the vendor's invoice corrects a cost | It is sent again and takes the place of the first one |
| BAS refuses a document, because the month is closed there | It is listed with the reason, and stays out of the messages until somebody says `make exchange AGAIN=1` |
| BAS is restored from a backup | It says that it has taken fewer messages than it once confirmed. What was in the later ones is sent again |
| `nav_lab` is restored from a backup | It notices by itself, and sends everything under numbers that were never used before. What is not in this message, BAS deletes |
| Something that neither side can see: a document was changed in BAS by hand, or the whole machine went back to a snapshot | `make exchange EVERYTHING=1` sends all there is once more |

`make exchange` does this with a stand-in for BAS, a small database in `accounting/exchange`. `CLOSED=2026-11-05` closes
its books up to that day. At the end the two sides are compared, and the command fails when a document differs.

`make exchange-drill` sends a month day by day over a line that loses a third of the messages, brings some twice and
some days later. Half way BAS is restored from a copy that is four days old:

```
30 days, 60 messages in both directions:
21 lost, 14 came twice, 25 came late
BAS was restored once, from a copy 4 days old.
Rounds until both had said everything, once the line was good again: 1
...
Sales with VAT 25,136,105.95
0 documents differ between Navision and BAS.
```

## What has not met the real thing

There is no till, no M.E.Doc and no BAS here. The files are checked against the tax service's schemas, and that is as
far as it goes: no M.E.Doc has imported one, and nobody has registered one.

The messages for BAS have a form of their own, [exchange.xsd](../accounting/schemas/exchange.xsd). BAS needs a program
on its side that reads them, makes a goods receipt or a report on retail sales of each document, and answers by the
rules above. `accounting/stand_in.py` is that program without the bookkeeping, in a hundred lines.

## What is left out

- **Goods that come back on a later day.** They belong to an adjustment of the first day's invoice, form J1201216. BAS
  is told what came back and when it was sold, and nobody makes the adjustment.
- **Goods sold for less than they cost.** VAT is due on the purchase price at least, and the rest goes on an invoice
  with reason 15. The simulated chain would need it for its diapers.
- **Companies that buy in a store and want an invoice of their own.** Their sales would have to stay out of the invoice
  for the day.
- **Signing and registering.** That is M.E.Doc's part.

## How long it takes

November, measured on GitHub's machines for the pipeline, with four cores:

| | `small` | `full` |
|---|---|---|
| Receipts | 17,000 | 188,000 |
| `make receipts` | 24 s | 6 min |
| `make tills` | 1.0 s | 14 s |
| `make invoices` | 1.5 s | 17 s |
| `make exchange`, for the first time | 0.8 s | 11 s |
| `make exchange`, with nothing new | 0.2 s | 0.6 s |
| `make exchange-drill` | 0.9 s | 2.1 s |

Most of the time goes into reading the XML of the receipts. `till.TakeDocuments` takes 20 ms for a day of a till in
`small`, and 150 ms in `full`, where a till has four times as many customers.

## How it is checked

- The tests have a till that issues whatever they want, in the tax service's form. What it says, what the ledger says
  and what the database makes of both is compared with a calculation next to it, on random sales.
- The simulated tills' files are checked against the tax service's schemas as well.
- An invoice has to give the takings of its day for random sales with every rate, to the kopeck where that is possible.
- A test lets everything happen to the exchange in any order: documents change, messages get lost, come twice or come
  late, BAS refuses, and either side goes back to an older copy. Once the line is good again, both have to have the same
  documents.
- The pipeline does the month above with the `small` company, deletes the database, restores it from the backups and
  runs `make exchange` again.

## Where the rules come from

As of December 2026:

- One invoice a day for people who buy in a store: article 201.4 of the
  [Tax Code](https://zakon.rada.gov.ua/laws/show/2755-17), and item 14 of the
  [order on filling in tax invoices](https://zakon.rada.gov.ua/laws/show/z0137-16) (Ministry of Finance, No. 1307).
  [How it is done in practice](https://7eminar.ua/news/25502-podatkova-nakladna-u-rozdribnii-torgivli).
- When to register: item 89 of subsection 2 of section XX of the Tax Code.
- The numbers: a company may give them in any order, but not the same one twice for a day.
  [M.E.Doc explains it](https://medoc.ua/blog/poslidovnist-numeraci-pn-ta-dubljuvannja-nomeriv-podatkovih-nakladnih-shho-varto-pamjatati).
- Cash without small coins: [the National Bank's rule](https://minfin.com.ua/ua/2026/12/23/188541307/), and
  [why the VAT is that before the rounding](https://avs.ua/answers/base/chy-potribno-zaokruhlyuvaty-podatkovi-nakladni).
- The files: [accounting/schemas](../accounting/schemas/README.md) says where the schemas come from.
