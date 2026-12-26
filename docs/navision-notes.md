# Navision in SQL Server

What the T-SQL in this repository has to know about the way Navision (later Dynamics NAV, today
Business Central) keeps its data.

Field names, types, lengths and keys are those of Microsoft's base application, version 15, the first
written in AL. NAV 2018 has the same tables, some of them with shorter text fields. Table names are in
the form used up to NAV 2018, without the application's id at the end. The current version of the base
application is public in [microsoft/BCApps](https://github.com/microsoft/BCApps).

## Tables and fields

- Every company has its own set of tables: `[<company>$<table>]`, for example
  `[Lab Retail$Item Ledger Entry]`.
- Dots, slashes, percent signs and other characters SQL Server would mind become underscores.
  "No." is `[No_]`, "Country/Region Code" is `[Country_Region Code]`.
- The first column is always `[timestamp]`, a `rowversion`. Navision compares it to see whether
  someone else changed the record.
- There are no NULLs. Text is `''`, numbers are `0`, and an empty date is `1753-01-01`, the earliest a
  `datetime` can hold. `WHERE [Last Invoice Date] IS NULL` finds nothing.

| Navision type | SQL Server type | Mind |
|---|---|---|
| Code, Text | `nvarchar(n)` | Code is always upper case, and the database is case-sensitive |
| Decimal | `decimal(38, 20)` | see below |
| Option | `int` | the meaning is only in Navision: entry type 0 is a purchase, 1 a sale, 4 a transfer |
| Boolean | `tinyint` | |
| Date | `datetime` at midnight | a closing date is the same day at 23:59:59 |

**Dates.** Because of closing dates, `[Posting Date] <= '2025-12-31'` misses the entries that close
the year. Use the start of the next day: `[Posting Date] < '2026-01-01'`.

**Decimals.** Multiplying two `decimal(38, 20)` columns gives `decimal(38, 6)`: SQL Server gives up
decimals to keep room for whole digits. Cast to what the value means (`decimal(19, 2)` for money,
`decimal(19, 5)` for quantities) before multiplying or dividing.

## Keys

Keys are numbered from 0, the primary key: the constraint is `[<company>$<table>$0]`, the other indexes
are `[$1]`, `[$2]` and so on. Each secondary index ends with the primary key's fields, which makes it
unique. Navision creates and drops them from its table definitions, so an index of your own needs a name
that cannot be mistaken for one of these.

## SIFT

A key can carry running totals (SumIndexFields). Navision keeps them as an indexed view,
`[<company>$<table>$VSIFT$<key number>]`, with the sums in `[SUM$<field>]` and the row count in `[$Cnt]`.

- SQL Server updates the view with every entry, so totals are always right and every one of them makes
  posting slower.
- Only Enterprise and Developer editions use an indexed view on their own. On Standard a query has to
  name the view and add `WITH (NOEXPAND)`.
- A key that ends in the posting date has a total for every day, so its view can be nearly as long as the
  ledger itself. Sums over the whole chain gain little from it.

## The two ledgers used here

`Item Ledger Entry` has the quantities: one entry for each movement of an item at a location. A receipt
stays open, with a remaining quantity, until sales and shipments have used it up.

`Value Entry` has the money. An item ledger entry can have several: the invoice may come after the goods,
and costs are corrected later. Stock value is therefore always a sum over value entries.

A transfer writes four item ledger entries: out of the warehouse and into the in-transit location when it
ships, out of transit and into the store when it arrives.

Neither has foreign keys. An item can be gone while its entries remain, so reports join it with an outer
join.

## Bar codes

`Item Cross Reference` keeps them as rows of type 3, with the code in `[Cross-Reference No_]`. An item can have several,
and nothing keeps two items from having the same one. Business Central calls the table `Item Reference` today.

Codes that begin with 20 to 29 are free for use inside a company. The lab's begin with 20, so that none belongs to a
real product.

## Prices and discounts

`Sales Price` and `Sales Line Discount` have a line for each price and each discount. The primary key says what makes
two lines different: the item, for whom, the starting date, the currency, the variant, the unit and the minimum
quantity. The ending date is not in it, and a blank one means that the line has no end.

| Field | Values |
|---|---|
| `[Sales Type]` | 0 a customer, 1 a group of customers, 2 everybody, 3 a campaign. `[Sales Code]` says which |
| `[Type]` of a discount | 0 an item, 1 an item discount group. `[Code]` says which |
| `[Allow Line Disc_]` | whether a price takes a discount. The same field on the customer counts only where no price line does |

A customer has two groups, one for prices and one for discounts. A company with stores has a customer for each of them,
so that every store can have prices of its own. What the lines mean together is not in the tables but in codeunit 7000,
and [prices.md](prices.md) explains it.

Prices of a chain are with VAT, and the ledger has amounts without it. `VAT Posting Setup` has the rate for a pair of
groups, one from the customer and one from the item.

## The general ledger

`G_L Entry` has an amount for an account and a day, above zero in debit and below in credit. The entries of a document
add up to zero on every day. `G_L Account` has the accounts. Their balances are not stored: Navision takes them from the
SIFT totals of the entries.

The cost of goods gets there in a second step.

- `[Cost Posted to G_L]` of a value entry says how much of its cost has been taken over. As long as it is not the whole
  cost, `Post Value Entry to G_L` has a row for the entry.
- The posting groups say on which accounts. `Inventory Posting Setup` has the account of the goods for a location and
  the inventory posting group of the item. `General Posting Setup` has the other side for a pair of groups: whom the
  goods came from or went to, and what kind of goods they are.
- `G_L - Item Ledger Relation` connects the two ledgers. One entry in the general ledger can stand for thousands of
  value entries, and each value entry is behind two of them, one on either side.

[general-ledger.md](general-ledger.md) says what can go wrong on the way.

## Counting stock

What was counted reaches the ledger through the physical inventory journal. Its lines have the quantity by the books and
the quantity found, and posting writes the difference: entry type 2 when there is more than the books say, and 3 when
there is less. `cnt.ListJournalLines` gives a closed count in this form.

## What the tax service asks for

A tax invoice needs two fields that the goods have anyway: `[Tariff No_]` of the item, its code in the customs tariff,
and `[Country_Region of Origin Code]`, which says whether it is imported. `Company Information` has one record with a
blank key. In it, `[Registration No_]` is the company's number in the state register, and `[VAT Registration No_]` the
one that it has as a payer of VAT.

`[VAT Prod_ Posting Group]` says which rate the goods have. The rate on the receipt is what counts, because the customer
has paid it.
