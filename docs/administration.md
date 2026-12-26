# Looking after the server

What runs by itself, and what to do when something goes wrong. The procedures are in a database of their own,
`nav_admin`, so losing the company does not take them along. All times are the server's, which is UTC.

## What runs by itself

| Job | When | What it does |
|---|---|---|
| `nav_lab backup` | every 15 minutes | Takes the backup that is due: a full one when the last is a week old, a differential after a day, otherwise the log. Reads it back, then deletes what no restore to the last 14 days needs |
| `nav_lab web orders` | every 5 minutes | Ends the web orders whose goods have gone out or whose last day is over, and brings the prices and the stock that the web shop shows up to date |
| `nav_lab maintenance` | daily at 02:00 | Updates statistics where 1% of the rows have changed, then packs indexes whose pages are less than 75% full |
| `nav_lab ledger check` | daily at 03:00 | `ops.CheckLedgers` |
| `nav_lab restore drill` | Sundays at 04:05 | Restores a copy to a moment chosen on the spot, proves that it is that moment, runs `DBCC CHECKDB` and the ledger check on it, and drops it |

`make jobs` shows the last and the next run of each, and what a failed one had to say. `make backup`,
`make maintain` and `make drill` run one at once.

- SQL Server Agent does not make up for what it missed while the server was off. For backups that does not
  matter, because they go by the age of the last one. Run the others by hand.
- While `make load` runs, the backup job fails. A load keeps no log, so there is nothing to back up. The first
  backup after it is a full one. The job for web orders fails as well, because a load switches the totals of the ledger
  off. `make load` runs it once at the end.
- At most 15 minutes of work can be lost.

## Something was deleted or changed by mistake

1. Stop whatever is still changing it, and back up the log:

   ```bash
   make backup
   ```

2. Restore a copy from just before it happened. The original is not touched:

   ```bash
   make restore AT='2026-12-20 14:02:30'
   ```

3. Compare, and copy back what is missing. `make sql` opens the database. This brings back value entries that are
   gone, with all their columns:

   ```sql
   DECLARE @Columns nvarchar(max) =
       (
           SELECT STRING_AGG(QUOTENAME(name), N', ')
           FROM sys.columns
           WHERE object_id = OBJECT_ID(N'dbo.[Lab Retail$Value Entry]') AND name <> N'timestamp'
       );
   DECLARE @Sql nvarchar(max) = CONCAT(
       N'INSERT INTO nav.[Value Entry] (', @Columns, N') SELECT ', @Columns,
       N' FROM nav_lab_copy.nav.[Value Entry] AS c',
       N' WHERE NOT EXISTS (SELECT 1 FROM nav.[Value Entry] AS e WHERE e.[Entry No_] = c.[Entry No_]);'
   );
   EXEC sys.sp_executesql @Sql;
   GO
   ```

4. `make verify`. When it finds nothing, drop the copy with `DROP DATABASE nav_lab_copy;`.

## The data is gone

The backups are in a volume of their own, so they outlive the one with the data. A restore reads them from the
files and needs nothing that was on the server.

1. Start with an empty server:

   ```bash
   make up
   ```

2. Restore the last moment before the loss. If the backups do not reach that far, the error names the last moment
   that is covered. Do not leave `AT` out: the newest backup may be one of the empty database by now.

   ```bash
   make restore AT='2026-12-20 14:02:30'
   ```

3. Let the copy take the place of the empty database. In `make sql`:

   ```sql
   USE master;
   GO
   DROP DATABASE nav_lab;
   ALTER DATABASE nav_lab_copy MODIFY NAME = nav_lab;
   GO
   ```

4. Tie the logins to their users again, and check:

   ```bash
   make up
   ```
   ```bash
   make verify
   ```

What has come in since that moment comes in once more. The tills send their documents again (`make late-receipts`), and
`make invoices` gives the tax invoices the numbers that they had. `make exchange` notices the restore by itself and
tells BAS everything again.

## The whole computer is gone

That takes a copy of the backups somewhere else, which nothing here makes by itself. The folder must not exist yet:

```bash
docker compose cp sql:/backup ~/nav-backups
```

On the new computer, `make env`, `make up`, and put them back:

```bash
docker compose cp ~/nav-backups/nav_lab sql:/backup/
```
```bash
docker compose exec --user root sql chown -R mssql /backup
```

From there it goes on as above, with `make restore`.

## A deadlock

Two sessions each hold what the other needs, and SQL Server ends one of them with error 1205. `make deadlocks`
shows both. This one is from the tests, shortened:

```
DeadlockNo|HappenedAt|Outcome|LockMode|ObjectName|Statement
1|2026-12-23 15:40:57.764|lost|U|nav_lab_test.dbo.Lab Retail$Item Ledger Entry$VSIFT$5|INSERT INTO nav.[Item Ledger Entry] ... VALUES (103, N'1001', ...
1|2026-12-23 15:40:57.764|won|U|nav_lab_test.dbo.Lab Retail$Item Ledger Entry$VSIFT$5|INSERT INTO nav.[Item Ledger Entry] ... VALUES (3, N'1002', ...
```

Each inserted entries of its own, and still they met: in the SIFT view, where both add to the running totals of
the same two items. One posted item 1001 first and then 1002, the other the opposite way.

The cure is one order for everybody. Navision's own posting locks the end of the ledger first, so a second posting
waits at the door and not half way through. Code of your own that posts several items should sort them.

## Memory

The container may use 2.5 GB, everything included, and is stopped if it goes beyond. It has no swap. SQL Server
sees the limit and keeps to 80% of it by itself, which is 2 GB.

This is the most it used in version 0.2, with everything the lab did from loading the company to the restore drill.
Since then loading also makes the general ledger, which takes longer and not more memory.

| Limit | `small`, 4 threads | `small`, 24 threads | `full`, 4 threads | `full`, 24 threads |
|---|---|---|---|---|
| 1 GB | loading fails | SQL Server does not start | | |
| 1.25 GB | | loading fails | | |
| 1.5 GB | 1,100 MB | 1,184 MB | | |
| 2 GB | 1,412 MB | 1,489 MB | 1,946 MB | 1,574 MB |
| **2.5 GB** | 1,815 MB | 1,950 MB | | 2,058 MB |
| 5 GB | 2,148 MB | 2,468 MB | 4,026 MB | |

For `small` alone 2 GB is enough: it loaded in about 90 seconds on 24 threads with 2, 2.5 and 5 GB alike. `full` is
why the limit is higher. On 4 threads it left only 100 MB of the 2 GB free. On 24 threads it took 34 minutes to load
instead of 25, though that was on two different machines.

For another limit, put it into `.env` and run `make up`:

```
SQL_MEMORY_LIMIT_MB=2048
```

## Disk

| | `small` | `full` |
|---|---|---|
| The database | 1.6 GB | 18 GB |
| A full backup | 96 MB | 2.3 GB |
| The log backups of two weeks without a pause | 40 MB | the same, and more when there is trade |

Three full backups are kept, and a fourth while a new one is written. The restore drill needs room for a second copy
of the database while it runs, and 1 GB to spare. Without that it does not start, and `make jobs` says why.

## What is not covered

- **A copy off this computer.** See above. The volume with the backups is apart from the data, but on the same disk.
- **Encryption.** The backups are as readable as the database. That is fine for a company that is made up.
- **Someone to tell.** A failed job shows in `make jobs`, and nobody is called.
