"""The scheduled jobs, run by SQL Server Agent itself."""

from __future__ import annotations

import time

import pymssql
import pytest
from conftest import COMPANY_DB, JOBS, Company, Database


def run(admin: Database, job: str) -> None:
    admin.run("EXEC dbo.RunJob %s", job)


def listed(admin: Database) -> dict[str, dict[str, object]]:
    return {row["Job"]: row for row in admin.rows("EXEC dbo.ListJobs") if row["Job"] in JOBS}


@pytest.mark.parametrize("job", JOBS)
def test_every_job_works(jobs: Database, job: str) -> None:
    run(jobs, job)
    assert (listed(jobs)[job]["LastRun"], listed(jobs)[job]["Error"]) == ("passed", "")


def test_the_jobs_run_when_they_should(jobs: Database) -> None:
    rows = jobs.rows(
        "SELECT name, freq_type, freq_interval, freq_subday_type, freq_subday_interval, active_start_time"
        " FROM msdb.dbo.sysschedules WHERE name LIKE %s",
        f"{COMPANY_DB} %",
    )
    schedules = {name: tuple(times) for name, *times in (row.values() for row in rows)}
    # 4 is daily and 8 weekly, with 1 for Sunday. A subday type of 4 counts minutes.
    assert schedules == {
        f"{COMPANY_DB} backup": (4, 1, 4, 15, 0),
        f"{COMPANY_DB} maintenance": (4, 1, 1, 0, 20000),
        f"{COMPANY_DB} ledger check": (4, 1, 1, 0, 30000),
        f"{COMPANY_DB} restore drill": (8, 1, 1, 0, 40500),
        f"{COMPANY_DB} web orders": (4, 1, 4, 5, 0),
    }


def test_a_new_job_is_switched_on(admin: Database) -> None:
    admin.run(f"EXEC dbo.CreateJobs '{COMPANY_DB}'")
    assert {row["Switch"] for row in listed(admin).values()} == {"on"}


def test_creating_the_jobs_again_changes_nothing_but_their_definition(jobs: Database) -> None:
    job = f"{COMPANY_DB} ledger check"
    run(jobs, job)
    jobs.run("EXEC msdb.dbo.sp_update_jobstep @job_name = %s, @step_id = 1, @command = 'SELECT 1'", job)
    jobs.run(f"EXEC dbo.CreateJobs '{COMPANY_DB}'")
    assert sorted(listed(jobs)) == JOBS
    assert (listed(jobs)[job]["Switch"], listed(jobs)[job]["LastRun"]) == ("off", "passed")
    [step] = jobs.rows(
        "SELECT s.command FROM msdb.dbo.sysjobsteps AS s INNER JOIN msdb.dbo.sysjobs AS j ON j.job_id = s.job_id"
        " WHERE j.name = %s",
        job,
    )
    assert "ops.CheckLedgers" in step["command"]


def test_a_job_that_is_running_is_waited_for(jobs: Database) -> None:
    job = f"{COMPANY_DB} restore drill"
    jobs.run("EXEC msdb.dbo.sp_start_job @job_name = %s, @output_flag = 0", job)
    deadline = time.monotonic() + 30
    while not jobs.value(
        "SELECT COUNT(*) FROM msdb.dbo.sysjobactivity AS a INNER JOIN msdb.dbo.sysjobs AS j ON j.job_id = a.job_id"
        " WHERE j.name = %s AND a.start_execution_date IS NOT NULL AND a.stop_execution_date IS NULL",
        job,
    ):
        assert time.monotonic() < deadline, "the job never started"
    run(jobs, job)
    assert jobs.value("SELECT COUNT(*) FROM dbo.RestoreDrill WHERE Outcome = 'Passed'") == 1


@pytest.mark.parametrize("task", ["ledger check", "restore drill"])
def test_a_job_that_fails_says_why(jobs: Database, company: Company, task: str) -> None:
    job = f"{COMPANY_DB} {task}"
    company.insert("Item Ledger Entry", {"Entry No_": 1, "Quantity": 1})
    with pytest.raises(pymssql.Error, match="The job failed"):
        run(jobs, job)
    assert "broken entries" in str(listed(jobs)[job]["Error"])
    with pytest.raises(pymssql.Error, match="A job failed when it last ran"):
        jobs.run("EXEC dbo.ListJobs @FailOnFailure = 1")


def test_everything_a_job_prints_is_shown(admin: Database) -> None:
    job = f"{COMPANY_DB} long talk"
    talk = (
        "DECLARE @i int = 0; WHILE @i < 100 BEGIN SET @i += 1; PRINT CONCAT('line ', @i); END;"
        " PRINT REPLICATE('#', 1500);"
    )
    admin.run("EXEC msdb.dbo.sp_add_job @job_name = %s", job)
    admin.run("EXEC msdb.dbo.sp_add_jobstep @job_name = %s, @step_name = 'talk', @flags = 8, @command = %s", job, talk)
    admin.run("EXEC msdb.dbo.sp_add_jobserver @job_name = %s", job)
    messages = admin.messages("EXEC dbo.RunJob %s", job)
    assert set(messages) >= {f"line {no}" for no in range(1, 101)}
    assert "".join(messages).count("#") == 1500
    # sqlcmd shows the first 970 characters of a message and drops the rest.
    assert max(len(message) for message in messages) <= 970


def test_an_unknown_job_is_refused(admin: Database) -> None:
    with pytest.raises(pymssql.Error, match="There is no job of that name"):
        run(admin, "nothing of the kind")
