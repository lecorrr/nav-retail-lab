# Architecture

One SQL Server database. Everything of Navision's sits in `dbo`, everything of the lab's in schemas
of its own, and a thin layer between the two is the only place that knows the company's name.

```mermaid
flowchart LR
    sim["sim<br>simulated trade"] -->|item journal| dbo
    dbo[("dbo<br>Navision tables, keys, SIFT views")] --> nav["nav<br>company layer"]
    nav --> rpt["rpt<br>reports"]
    nav --> repl["repl<br>replenishment"]
    nav --> ops["ops<br>ledger checks"]
```

| Schema | What it holds | May read | May write |
|---|---|---|---|
| `dbo` | Navision's tables, in Navision's form | | |
| `nav` | A synonym per Navision table, a view over the SIFT totals | `dbo` | nothing |
| `rpt` | Reports, one procedure each | `nav` | nothing |
| `repl` | Replenishment proposals and the procedure that makes them | `nav`, `util` | `repl` |
| `ops` | Checks on the ledgers | `nav` | nothing |
| `sim` | Stands in for Navision's posting code and fills the company with trade | `nav`, `util` | `nav`, `sim` |
| `util` | A table of numbers | | |

`tests/test_conventions.py` fails when a file outside the company layer names the company, or when
anything but `sim` writes to a Navision table.

## Decisions

**Navision's tables are read, never written.** On a real system the ledgers belong to the
application: it numbers entries, applies them to each other and keeps the general ledger in step.
A procedure that wrote to them would skip all of that. So the replenishment leaves a proposal in its
own tables, and creating the transfer orders is left to code inside Navision.

**One place for the company name.** Navision puts the company in every table name
(`Lab Retail$Item`). Synonyms in `nav` hide it, so the procedures work for another company once
`V003__company_layer.sql` points at it, and they read better.

**SQL Server 2022, at compatibility level 140.** Level 140 is SQL Server 2017, the version Microsoft
[confirmed for Navision 2015 to 2018](https://www.microsoft.com/en-us/dynamics-365/blog/?p=16225).
Nothing here uses syntax newer than that. The container is pinned to an exact build; the comments in
`compose.yaml` say why it is not the newest.

**One core per query by default.** Microsoft's
[advice for Navision](https://learn.microsoft.com/en-us/previous-versions/dynamicsnav-2018-developer/installation-considerations-for-microsoft-sql-server)
is a maximum degree of parallelism of 1, because its own queries are many and short. The reports and
the replenishment scan whole ledgers, so those statements ask for four with a hint.

**Row versions for reports.** With `READ_COMMITTED_SNAPSHOT` on, a report neither waits for posting
nor holds it up, and needs no `NOLOCK`, which can read entries twice or miss them.

**Migrations with Flyway.** Tables change through numbered files that are never edited once applied.
Procedures, functions and views are `CREATE OR ALTER` in files that Flyway runs again whenever they
change, so a procedure's history is its file's history.

**Integrity is checked, not enforced.** Navision keeps no foreign keys or check constraints in SQL,
and adding them would break its own posting and table changes. `ops.CheckLedgers` looks for the damage
instead. The lab's own tables have constraints for every rule.

## Error numbers

| Range | From |
|---|---|
| 51001 to 51099 | `repl` |
| 52001 to 52099 | `rpt` |
| 53001 to 53099 | `sim` |
| 54001 to 54099 | `ops` |
