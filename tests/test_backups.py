"""dbo.BackupDatabase, dbo.RestoreCopy and the restore drill, with real backup files."""

from __future__ import annotations

import datetime as dt
import re
from concurrent.futures import ThreadPoolExecutor

import pymssql
import pytest
from conftest import ADMIN_DB, COMPANY_DB, Company, Database

JUNE_1 = dt.date(2026, 6, 1)
COPY = f"{COMPANY_DB}_copy"


def backup(admin: Database, kind: str | None = None, database: str = COMPANY_DB, **settings: int) -> None:
    options = "".join(f", @{name} = {value:d}" for name, value in settings.items())
    admin.run(f"EXEC dbo.BackupDatabase @DatabaseName = '{database}', @Kind = %s{options}", kind)


def files(admin: Database, database: str = COMPANY_DB) -> list[str]:
    """The backups on disk, oldest first."""
    rows = admin.rows(
        "SELECT full_filesystem_path AS name FROM sys.dm_os_enumerate_filesystem(%s, '*_*') ORDER BY name",
        f"/backup/{database}",
    )
    return [row["name"] for row in rows]


def kinds(admin: Database, database: str = COMPANY_DB) -> list[str]:
    return [name.rpartition("_")[2].partition(".")[0] for name in files(admin, database)]


def now(admin: Database) -> dt.datetime:
    """A moment of the server's clock, far enough from a full or differential backup to be restored from it:
    those count as finished in the next second."""
    [row] = admin.rows("WAITFOR DELAY '00:00:01.100'; SELECT GETDATE() AS now; WAITFOR DELAY '00:00:00.050'")
    moment = row["now"]
    assert isinstance(moment, dt.datetime)
    return moment


def restore(admin: Database, moment: dt.datetime | None = None) -> None:
    stop_at = moment.isoformat(timespec="milliseconds") if moment else None
    admin.run(f"EXEC dbo.RestoreCopy '{COMPANY_DB}', '{COPY}', @StopAt = %s", stop_at)


def entries(admin: Database, database: str) -> list[int]:
    rows = admin.rows(f"SELECT [Entry No_] AS no FROM {database}.nav.[Item Ledger Entry] ORDER BY [Entry No_]")
    return [row["no"] for row in rows]


def test_the_first_backup_is_a_full_one_whatever_was_asked_for(admin: Database) -> None:
    backup(admin, "log")
    backup(admin, "log")
    assert kinds(admin) == ["full", "log"]


def test_what_is_due_goes_by_the_age_of_the_last_backup(admin: Database) -> None:
    backup(admin)
    backup(admin)
    backup(admin, DifferentialHours=0)
    backup(admin, FullDays=0)
    assert kinds(admin) == ["full", "log", "differential", "full"]


def test_a_broken_log_chain_starts_over(admin: Database) -> None:
    backup(admin)
    admin.run(f"ALTER DATABASE {COMPANY_DB} SET RECOVERY SIMPLE")
    admin.run(f"ALTER DATABASE {COMPANY_DB} SET RECOVERY FULL")
    backup(admin)
    assert kinds(admin) == ["full", "full"]


def test_a_chain_whose_files_are_gone_starts_over(admin: Database) -> None:
    backup(admin)
    admin.run(f"EXEC master.sys.xp_delete_files '/backup/{COMPANY_DB}/*'")
    backup(admin)
    assert kinds(admin) == ["full"]


@pytest.fixture
def scratch(admin: Database) -> str:
    """A small database of its own, for tests that break it. The admin fixture drops it."""
    name = f"{COMPANY_DB}_scratch"
    admin.run(f"CREATE DATABASE {name}")
    admin.run(f"CREATE TABLE {name}.dbo.Entry (No int NOT NULL PRIMARY KEY, Goods char(4000) NOT NULL)")
    return name


def test_backups_started_in_the_same_moment_have_files_of_their_own(admin: Database) -> None:
    second = Database(ADMIN_DB)
    with ThreadPoolExecutor() as pool:
        for _ in range(10):
            list(pool.map(backup, (admin, second)))
    second.close()
    assert len(files(admin)) == 20


def test_a_database_restored_in_place_starts_over(admin: Database, scratch: str) -> None:
    def post(no: int) -> None:
        admin.run(f"INSERT INTO {scratch}.dbo.Entry (No, Goods) VALUES (%s, 'x')", no)

    def restored(moment: dt.datetime) -> list[int]:
        copy = f"{scratch}_copy"
        admin.run(f"EXEC dbo.RestoreCopy '{scratch}', '{copy}', %s", moment.isoformat(timespec="milliseconds"))
        rows = admin.rows(f"SELECT No FROM {copy}.dbo.Entry ORDER BY No")
        admin.run(f"DROP DATABASE {copy}")
        return [row["No"] for row in rows]

    backup(admin, database=scratch)
    post(1)
    backup(admin, database=scratch)
    # More than the new history will have, so that the log sequence numbers of the two overlap.
    for no in range(2, 50):
        post(no)
    abandoned = now(admin)
    backup(admin, database=scratch)
    full, first_log, _ = files(admin, scratch)
    admin.run(f"RESTORE DATABASE {scratch} FROM DISK = %s WITH NORECOVERY, REPLACE", full)
    admin.run(f"RESTORE LOG {scratch} FROM DISK = %s WITH RECOVERY", first_log)
    post(50)
    backup(admin, "log", scratch)
    post(51)
    current = now(admin)
    backup(admin, "log", scratch)
    assert kinds(admin, scratch) == ["full", "log", "log", "full", "log"]
    # Both histories can still be restored, each with its own entries.
    assert restored(abandoned) == [*range(1, 50)]
    assert restored(current) == [1, 50, 51]


def test_a_damaged_database_fails_the_backup_and_deletes_nothing(admin: Database, scratch: str) -> None:
    admin.run(f"INSERT INTO {scratch}.dbo.Entry (No, Goods) SELECT N, 'x' FROM {COMPANY_DB}.util.Number WHERE N <= 50")
    backup(admin, database=scratch)
    backup(admin, "full", scratch)
    page = admin.value(
        "SELECT MAX(allocated_page_page_id) FROM sys.dm_db_database_page_allocations"
        "(DB_ID(%s), OBJECT_ID(%s), 1, NULL, 'DETAILED') WHERE page_type = 1",
        scratch,
        f"{scratch}.dbo.Entry",
    )
    admin.run(f"ALTER DATABASE {scratch} SET SINGLE_USER WITH ROLLBACK IMMEDIATE")
    admin.run(f"DBCC WRITEPAGE ({scratch}, 1, {page}, 2000, 4, 0x41424344, 1)")
    admin.run(f"ALTER DATABASE {scratch} SET MULTI_USER")
    with pytest.raises(pymssql.Error, match="detected an error on page"):
        backup(admin, "full", scratch, KeepDays=0)
    assert kinds(admin, scratch) == ["full", "full"]


def test_old_backups_go_when_no_restore_needs_them(admin: Database) -> None:
    backup(admin)
    backup(admin)
    backup(admin, "full")
    backup(admin)
    assert kinds(admin) == ["full", "log", "full", "log"]
    backup(admin, KeepDays=0)
    assert kinds(admin) == ["full", "log", "log"]


@pytest.mark.parametrize(
    ("arguments", "message"),
    [
        (f"'{COMPANY_DB}', 'weekly'", "A backup is full, differential or log"),
        ("'nowhere'", "No database of that name"),
        ("'nav_admin_test'", "No database of that name is online with its recovery model set to FULL"),
    ],
)
def test_a_backup_that_makes_no_sense_is_refused(admin: Database, arguments: str, message: str) -> None:
    with pytest.raises(pymssql.Error, match=message):
        admin.run(f"EXEC dbo.BackupDatabase {arguments}")


def test_a_copy_can_be_restored_to_any_moment(admin: Database, company: Company) -> None:
    moments = [now(admin)]
    for kind in ("full", "log", "differential", "log", "log"):
        company.post("CENTRAL", 1, JUNE_1)
        backup(admin, kind)
        company.post("CENTRAL", 1, JUNE_1)
        moments.append(now(admin))
    backup(admin, "log")
    for posted, moment in list(enumerate(moments))[1:]:
        restore(admin, moment)
        assert entries(admin, COPY) == list(range(1, 2 * posted + 1))
        admin.run(f"DROP DATABASE {COPY}")
    with pytest.raises(pymssql.Error, match="no full backup from before that moment"):
        restore(admin, moments[0])


def test_the_moment_before_an_accident(admin: Database, company: Company) -> None:
    for _ in range(3):
        company.post("CENTRAL", 1, JUNE_1)
    backup(admin)
    before = now(admin)
    company.db.run("DELETE FROM nav.[Item Ledger Entry]")
    backup(admin)
    restore(admin, before)
    assert (entries(admin, COMPANY_DB), entries(admin, COPY)) == ([], [1, 2, 3])


def test_without_a_moment_everything_is_restored(admin: Database, company: Company) -> None:
    backup(admin)
    company.post("CENTRAL", 1, JUNE_1)
    backup(admin)
    restore(admin)
    assert entries(admin, COPY) == [1]


def test_a_moment_that_is_not_backed_up_yet_is_refused(admin: Database) -> None:
    backup(admin)
    now(admin)
    backup(admin)
    with pytest.raises(pymssql.Error, match="chain of backups ends before that moment") as refused:
        restore(admin, now(admin))
    assert admin.value("SELECT DB_ID(%s)", COPY) is None
    # The error names the last moment that can be restored.
    [covered] = re.findall(r"covered: ([-0-9]+ [:.0-9]+)", str(refused.value))
    restore(admin, dt.datetime.fromisoformat(covered))


def test_a_gap_in_the_log_backups_is_noticed(admin: Database, company: Company) -> None:
    backup(admin)
    company.post("CENTRAL", 1, JUNE_1)
    backup(admin)
    company.post("CENTRAL", 1, JUNE_1)
    moment = now(admin)
    backup(admin)
    _, missing, _ = files(admin)
    admin.run("EXEC master.sys.xp_delete_files %s", missing)
    with pytest.raises(pymssql.Error, match=r"chain of backups ends before that moment.*it is missing"):
        restore(admin, moment)


def test_a_file_that_is_no_backup_is_passed_over(admin: Database, company: Company) -> None:
    backup(admin)
    company.post("CENTRAL", 1, JUNE_1)
    backup(admin)
    admin.run(
        "EXEC master.sys.xp_copy_file '/var/opt/mssql/log/errorlog', %s", f"/backup/{COMPANY_DB}/29991231_log.trn"
    )
    restore(admin)
    assert entries(admin, COPY) == [1]


def test_a_restore_never_replaces_a_database(admin: Database) -> None:
    backup(admin)
    with pytest.raises(pymssql.Error, match="a database with the name of the copy already"):
        admin.run(f"EXEC dbo.RestoreCopy '{COMPANY_DB}', '{COMPANY_DB}'")


def test_a_copy_that_would_fill_the_disk_is_refused(admin: Database) -> None:
    backup(admin)
    with pytest.raises(pymssql.Error, match=r"The copy takes \d+ MB, and 2000000000 MB of the disk have to stay free"):
        admin.run(f"EXEC dbo.RestoreCopy '{COMPANY_DB}', '{COPY}', @KeepFreeMb = 2000000000")
    assert admin.value("SELECT DB_ID(%s)", COPY) is None


def test_a_restore_that_fails_gives_the_reason(admin: Database) -> None:
    backup(admin)
    folder = admin.value("SELECT CAST(SERVERPROPERTY('InstanceDefaultDataPath') AS nvarchar(200))")
    admin.run(f"CREATE DATABASE {COMPANY_DB}_scratch ON (NAME = taken, FILENAME = '{folder}{COPY}_1.mdf')")
    with pytest.raises(pymssql.Error, match=f"It is being used by database '{COMPANY_DB}_scratch'"):
        restore(admin)
    assert admin.value("SELECT DB_ID(%s)", COPY) is None


def test_a_failed_restore_leaves_files_alone_that_were_there(admin: Database) -> None:
    """Somebody may have detached a copy to keep it."""
    kept = f"{COMPANY_DB}_kept"
    backup(admin)
    admin.run(f"EXEC dbo.RestoreCopy '{COMPANY_DB}', '{kept}'")
    admin.run(f"EXEC master.dbo.sp_detach_db '{kept}'")
    with pytest.raises(pymssql.Error, match="cannot be restored over the existing"):
        admin.run(f"EXEC dbo.RestoreCopy '{COMPANY_DB}', '{kept}'")
    folder = admin.value("SELECT CAST(SERVERPROPERTY('InstanceDefaultDataPath') AS nvarchar(200))")
    names = ", ".join(f"(FILENAME = '{folder}{kept}_{file}')" for file in ("1.mdf", "2.ldf"))
    admin.run(f"CREATE DATABASE {kept} ON {names} FOR ATTACH")
    assert entries(admin, kept) == []


def test_the_drill_restores_checks_and_cleans_up(admin: Database, company: Company) -> None:
    company.post("CENTRAL", 1, JUNE_1)
    company.db.run("UPDATE nav.[Item Ledger Entry] SET [Remaining Quantity] = 1")
    admin.run(f"EXEC dbo.RunRestoreDrill '{COMPANY_DB}'")
    [drill] = admin.rows("SELECT * FROM dbo.RestoreDrill")
    assert (drill["Outcome"], drill["Problem"], drill["BackupFiles"]) == ("Passed", None, 2)
    assert drill["RestoreSeconds"] > 0
    assert admin.value("SELECT DB_ID(%s)", f"{COMPANY_DB}_drill") is None


def test_a_log_backup_that_goes_on_after_the_moment_is_cut_off_there(admin: Database, company: Company) -> None:
    # A backup notes its time first and may have to wait for another one. What is committed meanwhile is in it too.
    backup(admin)
    noted = now(admin)
    company.post("CENTRAL", 1, JUNE_1)
    moment = now(admin)
    company.post("CENTRAL", 1, JUNE_1)
    admin.run(
        f"BACKUP LOG {COMPANY_DB} TO DISK = '/backup/{COMPANY_DB}/{noted:%Y%m%d_%H%M%S}_000_0_log.trn'"
        f" WITH DESCRIPTION = '{noted.isoformat(' ', 'milliseconds')}', CHECKSUM"
    )
    backup(admin, "log")
    restore(admin, moment)
    assert entries(admin, COPY) == [1]


def test_the_drill_and_the_backup_job_may_run_at_the_same_time(admin: Database, company: Company) -> None:
    company.post("CENTRAL", 1, JUNE_1)
    company.db.run("UPDATE nav.[Item Ledger Entry] SET [Remaining Quantity] = 1")
    second = Database(ADMIN_DB)
    with ThreadPoolExecutor() as pool:
        drill = pool.submit(admin.run, f"EXEC dbo.RunRestoreDrill '{COMPANY_DB}'")
        while not drill.done():
            backup(second)
    second.close()
    drill.result()
    assert admin.value("SELECT Outcome FROM dbo.RestoreDrill") == "Passed"


def test_the_drill_fails_when_the_copy_is_not_sound(admin: Database, company: Company) -> None:
    company.post("CENTRAL", 1, JUNE_1)
    with pytest.raises(pymssql.Error, match="broken entries"):
        admin.run(f"EXEC dbo.RunRestoreDrill '{COMPANY_DB}'")
    [drill] = admin.rows("SELECT * FROM dbo.RestoreDrill")
    assert drill["Outcome"] == "Failed"
    assert "broken entries" in drill["Problem"]
    assert admin.value("SELECT DB_ID(%s)", f"{COMPANY_DB}_drill") is None
