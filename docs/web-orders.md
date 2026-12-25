# Web orders

The web shop sells what the stores and the warehouse have. When a customer orders, the goods are reserved for him, and
nobody else gets them any more: no other order, and no store. This page says how that works, what happens when many
customers want the same thing, and what to do when something goes wrong.

## Try it

`make rush` is a web shop reduced to its orders. 200 customers want the last pieces of five items, 20 at a time:

```
$ make rush
item          there  wanted  promised  left
100001            3      65         3     0
100011            5      45         5     0
100012            2      70         2     0
100016            9      81         9     0
100017            8      72         8     0

200 customers:
   19 got their order
   27 were a moment too late: the goods went while they were ordering
  154 found too few left when they looked

quote: 9 ms for half of them, 75 ms at most
order: 126 ms for half of them, 307 ms at most

Every piece was promised once or is still there.
```

Afterwards it cancels its orders. `make rush KEEP=1` leaves them open, and `make orders` shows what each store has to
put aside. `make collect` lets every customer come for his order, and `make verify` finds the ledgers in order.

## The way of an order

The shop has the login `nav_webshop`. It can run seven procedures and sees no table.

```mermaid
sequenceDiagram
    participant Shop as Web shop
    participant SQL as SQL Server
    participant Nav as Navision
    Shop->>SQL: web.ListPrices, web.ListStock: what is new?
    Shop->>SQL: web.QuoteOrder: what does it cost, and is it there?
    Shop->>SQL: web.PlaceOrder
    SQL-->>Shop: reserved until a day, or what is wrong with each line
    Nav->>Nav: posts the sale, with the number of the order
    SQL->>Nav: web.SettleOrders: which goods have gone out?
```

An order is JSON. `amount` is what the customer was shown for the line, and `discountGroup` belongs to his card:

```json
{"orderNo": "W-104501", "customerNo": "WEB", "discountGroup": "CLUB", "locationCode": "S001",
 "lines": [{"itemNo": "100001", "quantity": 2, "amount": 2525.10}]}
```

Nothing here says who the customer is. Name, telephone number and address stay with the shop.

**All of it or nothing.** An order is placed when every line is `ok`. Otherwise nothing is reserved, and each line says
why: `not enough` with the number of pieces that are left, `price` with the price of today, `not for sale`, `quantity`,
`repeated` or `unknown item`.

**Sent twice, placed once.** When the answer is lost, the shop sends the same order again and gets the same answer. The
same number with other goods is an error.

| Status | Means |
|---|---|
| `Open` | The goods are reserved until the end of `LastDay`, in Kyiv. Three days in a store, seven in the warehouse |
| `Done` | Everything has gone out. The ledger has sales with the number of the order as External Document No. |
| `Cancelled` | By the shop, with a reason |
| `Expired` | Nobody came. The goods are free from midnight on, whether a job has run or not |

## What can be promised

What is in stock, less what belongs to somebody, less what the place keeps back. A view, `stock.Promised`, has all that
belongs to somebody:

- transfer orders that have not been shipped,
- released proposals whose transfer orders do not exist yet,
- open web orders.

Everything that gives goods away asks this view, and does it under a lock. A web order locks each of its items at that
place, in the order of their numbers, so no two orders can each hold what the other waits for. Releasing a proposal
waits for the orders that are under way and holds up new ones for a moment. If web orders have taken some of its goods
since it was calculated, it is refused and has to be calculated again.

A store's need grows with what it has promised to web orders, so `make proposal` sends more.

**A store keeps one piece back.** Navision hears of the day's sales when the tills post them, and until then the last
piece may be in somebody's basket. `web.ServingLocation` has this number for every place, how many days an order is
kept, and a switch for a store that takes no orders for a while. The warehouse keeps nothing back.

## Prices and stock on the pages

The shop has a copy of its own, so its pages do not depend on this server. Every five minutes a job works out the
prices of the web shop and what each place can promise, and writes down what has changed. Each change gets a higher
version. The shop asks for everything after the last version that it knows. A change that is still being written holds
the list up at that point, so none is ever left out.

What is on a page can be five minutes old. The order is checked against the prices and the stock of its own moment.

## When something goes wrong

| What happens | What to do |
|---|---|
| The shop gets no answer | Send the same order again |
| A till sells what is reserved, or a stock count finds less | `make at-risk` names the orders. Who ordered first keeps his goods. Call the others |
| The number is missing or wrong on the sale | The order stays open and then expires. Until then its goods count twice, as sold and as reserved, so less is offered than there is |
| The job does not run | Prices and stock on the pages grow old. Orders are still right, and nothing is promised twice. `make jobs` says why |
| The database is restored to an earlier moment | The orders after that moment are gone. The shop sends them again, and some of the goods may be sold by then |

## How fast it is

Measured on GitHub's machines for the pipeline, with four cores. The shop's connections run on the same machine. Each
company had a machine of its own, so small differences between the two mean nothing.

| | `small`, 600 items in 11 places | `full`, 6,000 items in 41 places |
|---|---|---|
| Quoting an order of one line | 2 ms | 2 ms |
| Placing an order of one line | 4 ms | 4 ms |
| Placing an order of 20 lines | 9 ms | 7 ms |
| Placing an order of 100 lines | 36 ms | 22 ms |
| Orders of two lines from 20 connections at once | 290 a second | 377 a second |
| Working out prices and stock for the pages | 0.1 s | 1 s |

Two things came out of measuring with 20 connections:

- **A temporary table for each order.** An order used to keep its checked lines in one. Every table that is created or
  dropped is written into the catalog of `tempdb`, and the orders waited for two pages of it, 35 seconds altogether for
  1,200 orders. Now the lines stay in a variable, as JSON. That left 5 seconds, and a fifth more orders got through.
- **A foreign key that read all orders.** To check that the order of a new line exists, SQL Server looks it up. When it
  expects many lines, it reads all orders instead, and has to wait for each one that is just being placed. Two that
  waited for each other ended in a deadlock. `OPTION (LOOP JOIN)` makes it look up the one. A test places an order of a
  hundred lines while another order is not finished.

## What a real company would have

| Here | In a real company |
|---|---|
| `make rush` calls the procedures itself | The back end of the web shop does, over a VPN |
| `sim.CollectWebOrders` posts the sales | Navision does, from a till or a sales order. Somebody has to enter the number of the order |
| Nobody pays | An order that is not paid within minutes is cancelled by the shop |
| Navision does not know what is reserved. Its own reservations tie goods to its own documents | The same, unless the shop's orders become sales orders in Navision |

## How it is checked

Every rule has a test of its own. Eight connections send the same order at once, 16 customers want the last ten pieces,
and orders for the same goods come with their lines in opposite order. Random orders, sales, deliveries and
cancellations are kept in a dictionary as well, and after every step both have to agree. `make rush` runs in the
pipeline too, and fails when a single piece is promised twice or lost.
