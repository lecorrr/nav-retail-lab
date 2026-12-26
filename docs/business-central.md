# Transfer orders in Business Central

`repl.CreateProposal` works out what each store needs. The goods only move when there are transfer orders, and those
belong to the ERP. The extension in `business-central/app/`, written in AL, takes a proposal that a planner has released
and creates them: one order for each store, with a line for each item.

![A proposal after its orders were created](images/proposal.png)

## Try it

```bash
make bc-up
make proposal
make release
make transfer
```

`make bc-up` starts Business Central and installs the extension. The first time it downloads about 3.5 GB, and it needs
about 10 GB of disk and 3.5 GB of free memory. It is not part of `make up`, and `make check` leaves it alone. When it
is ready, it prints the address, <http://localhost:8080>. The user is `LAB`, and the password is `BC_PASSWORD` in
`.env`. Press Alt+Q there and look for "Replenishment Proposals".

`make transfer` ends with a line such as `Proposal 1: 10 transfer orders, TO005311 to TO005320`. That takes 3 to 12
seconds for the ten stores of `small`, and about a minute for the 4,662 lines and forty stores of `full`, on GitHub's
machines for the pipeline. The next `make proposal` counts these goods as on their way. `make bc-down` stops Business
Central and forgets what it had in its database. The downloads stay in `business-central/.cache/`.

If another program has one of the ports, `make bc-up` says so before it does anything, and prints the line that moves
the port, for example `BC_WEBCLIENT_PORT=8081`. Put it into `.env`.

## The way of a proposal

```mermaid
sequenceDiagram
    actor Planner
    participant SQL as SQL Server
    participant Tool as send_proposals.py
    participant BC as Business Central
    Planner->>SQL: calculate and release
    Tool->>SQL: what has been released?
    Tool->>BC: the proposal and its lines
    Tool->>BC: create the orders
    BC-->>Tool: the order of each line
    Tool->>SQL: record the orders
```

**Nothing is ordered twice.** Every step looks first at what is there. The program can be stopped anywhere and started
again: the tests stop it after each of its calls and then let a second one finish. Business Central takes a proposal
number once, and a second request for the same orders waits for the first and gets the same ones back.

**All or nothing.** Before the first order is written, every line is checked: the item, its variant, the two locations
and the route between them. A planner gets all problems in one message, and no order.

**Nothing is asked for twice.** From the release on, `repl.CreateProposal` counts the goods as promised by the warehouse
and on their way to the store. Once the orders exist, they take over.

**Who may do what.** The program's user needs the permission set `Repl. Send`. It can hand in proposals and ask for the
orders, and cannot change a proposal or delete one. `Repl. Plan` is for the planners who work with the pages.

## What a real company would have

| Here | In a real company |
|---|---|
| Business Central has a demo company in a database of its own. `make transfer` first gives it the stores, routes and items (`business-central/lab/`), and afterwards copies the orders to the lab's tables | One database for all of it, and `send_proposals.py` as it is |
| The demo company has none of these goods in stock, so its orders can be looked at and not posted | Shipping and receiving, as with any other transfer order |
| The user signs in with a name and a password | Business Central online takes only OAuth, and `business_central.py` would have to fetch a token |
| The demo licence takes dates from November to February only. A proposal as of another day is refused | Any date |

Business Central is made for Windows. The project
[aldevtools/MsDyn365Bc.On.Linux](https://github.com/aldevtools/MsDyn365Bc.On.Linux) runs it on Linux. It is good for
trying and testing, and Microsoft does not support it. `business-central/bc.sh` uses one fixed commit of it, and the
newest build of version 28.5 from Microsoft's sandboxes at the time of the download. It runs with the demo licence that
comes with it, and starting it accepts Microsoft's licence terms. Its scripts put the password on
command lines, so it is one that protects nothing else.

After `make reset`, or after a restore of the lab's database, proposal numbers start over, and Business Central may have
another proposal under the same number. `make transfer` says so and orders nothing. `make bc-down` and `make bc-up` give
it an empty start.

## Checks

`make bc-build` compiles with Microsoft's analyzers for code, extensions and pages. A warning is an error.

`make bc-test` runs the tests in `business-central/test/` inside Business Central: the orders and their lines, what is
refused, and who may do what. Then it sends proposals from outside, stops the program after every call, asks four times
at once, and tries to change and delete what it should not. At the end it compares two things with what Business
Central's own code does: the prices, as [prices.md](prices.md) says, and the way of the cost into the general ledger, as
[general-ledger.md](general-ledger.md) does. All of it takes about a minute and a half.
