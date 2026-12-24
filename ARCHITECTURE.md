# Architecture

Two SQL Server databases: `nav_lab` holds the company, and `nav_admin` looks after it.

In `nav_lab` everything of Navision's sits in `dbo`, everything of the lab's in schemas of its own, and a thin
layer between the two is the only place that knows the company's name.

```mermaid
flowchart LR
    sim["sim<br>simulated trade"] -->|item journal| dbo
    dbo[("dbo<br>Navision tables, keys, SIFT views")] --> nav["nav<br>company layer"]
    nav --> rpt["rpt<br>reports"]
    nav --> repl["repl<br>replenishment"]
    nav --> ops["ops<br>ledger checks"]
    nav --> old["old<br>the reports as they were"]
    agent["SQL Server Agent"] --> admin["nav_admin<br>backups, restores, maintenance"]
    agent --> ops
    admin --> files[("/backup")]
```

| Schema | What it holds | May read | May write |
|---|---|---|---|
| `dbo` | Navision's tables, in Navision's form | | |
| `nav` | A synonym per Navision table, a view over the SIFT totals | `dbo` | nothing |
| `rpt` | Reports, one procedure each | `nav` | nothing |
| `repl` | Replenishment proposals and the procedure that makes them | `nav`, `util` | `repl` |
| `ops` | Checks on the ledgers, where the time goes, and the marks that a restore drill leaves | `nav` | nothing |
| `old` | The reports as they used to be written, and the comparison with `rpt` | `nav`, `rpt`, `sim` | nothing |
| `sim` | Stands in for Navision's posting code and fills the company with trade | `nav`, `util` | `nav`, `sim` |
| `util` | A table of numbers | | |

| Login | May | Used by |
|---|---|---|
| `nav_reports` | run the reports | `make stock`, `make turnover`, `make card` and so on |
| `nav_planner` | calculate and read proposals | `make proposal` |
| `nav_operator` | check the ledgers, see what is slow, start the jobs and see how they ended, read the deadlock report | `make verify`, `make slow`, `make jobs` and so on |
| `sa` | everything | setting up, loading, restoring, comparing |

None of the first three can read a table or make a backup of their own.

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
Nothing in `nav_lab` uses syntax newer than that; `nav_admin` belongs to the server and needs 2022. The
container is pinned to an exact build; the comments in `compose.yaml` say why it is not the newest.

**One core per query by default.** Microsoft's
[advice for Navision](https://learn.microsoft.com/en-us/previous-versions/dynamicsnav-2018-developer/installation-considerations-for-microsoft-sql-server)
is a maximum degree of parallelism of 1, because its own queries are many and short. The reports and
the replenishment scan whole ledgers, so those statements ask for four with a hint.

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
