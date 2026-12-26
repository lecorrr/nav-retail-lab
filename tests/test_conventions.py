"""Rules of the repository that a review could miss."""

from __future__ import annotations

import json
import re
import tomllib
from pathlib import Path

import pymssql
import pytest
from conftest import Company, Database

REPOSITORY = Path(__file__).parents[1]
DATABASE_FILES = REPOSITORY / "db"
COMPANY = "Lab Retail$"


def test_every_part_has_the_same_version() -> None:
    version = tomllib.loads((REPOSITORY / "pyproject.toml").read_text(encoding="utf-8"))["project"]["version"]
    extensions = (REPOSITORY / "business-central").glob("*/app.json")
    assert {file.parent.name: json.loads(file.read_text(encoding="utf-8"))["version"] for file in extensions} == {
        name: f"{version}.0" for name in ("app", "test", "lab")
    }
    app = (REPOSITORY / "stocktaking/source/version.pas").read_text(encoding="utf-8")
    assert f"ProgramVersion = '{version}'" in app
    assert (REPOSITORY / "CHANGELOG.md").read_text(encoding="utf-8").partition("\n## ")[2].startswith(f"{version} ")


def test_only_the_company_layer_names_the_company() -> None:
    naming = {file.name for file in DATABASE_FILES.rglob("*.sql") if COMPANY in file.read_text(encoding="utf-8")}
    assert naming == {
        "V001__navision_tables.sql",
        "V002__navision_keys_and_sift.sql",
        "V003__company_layer.sql",
        "V009__bar_codes.sql",
        "V012__prices.sql",
        "V013__stock_now.sql",
        "V018__general_ledger.sql",
        "V019__tills.sql",
        "V020__tax_invoices.sql",
    }


def test_reports_and_replenishment_never_write_to_navision() -> None:
    writes = re.compile(r"\b(INSERT\s+INTO|UPDATE|DELETE\s+FROM|MERGE\s+INTO)\s+(nav\.|dbo\.)", re.IGNORECASE)
    for file in (DATABASE_FILES / "programmable").glob("R__*.sql"):
        if "_sim_" not in file.name:
            assert not writes.search(file.read_text(encoding="utf-8")), file.name


def test_navision_tables_have_no_nulls(db: Database) -> None:
    assert (
        db.rows(
            "SELECT TABLE_NAME, COLUMN_NAME FROM INFORMATION_SCHEMA.COLUMNS"
            " WHERE TABLE_NAME LIKE 'Lab Retail$%%' AND TABLE_NAME NOT LIKE '%%$VSIFT$%%'"
            " AND DATA_TYPE <> 'timestamp' AND IS_NULLABLE = 'YES'"
        )
        == []
    )


def test_the_labs_own_tables_follow_its_rules(db: Database) -> None:
    broken = db.rows(
        """
        SELECT k.name AS place, 'foreign key without an index' AS rule_broken
        FROM sys.foreign_keys AS k
        INNER JOIN sys.foreign_key_columns AS c
            ON c.constraint_object_id = k.object_id AND c.constraint_column_id = 1
        WHERE NOT EXISTS
            (
                SELECT 1
                FROM sys.index_columns AS i
                WHERE i.object_id = k.parent_object_id AND i.column_id = c.parent_column_id AND i.key_ordinal = 1
            )
        UNION ALL
        SELECT name, 'constraint without a name of its own'
        FROM
            (
                SELECT name, is_system_named, schema_id FROM sys.check_constraints
                UNION ALL SELECT name, is_system_named, schema_id FROM sys.default_constraints
                UNION ALL SELECT name, is_system_named, schema_id FROM sys.key_constraints
            ) AS constraints
        WHERE is_system_named = 1 AND SCHEMA_NAME(schema_id) <> 'dbo'
        UNION ALL
        SELECT CONCAT(t.name, '.', c.name), CONCAT('type ', TYPE_NAME(c.user_type_id))
        FROM sys.columns AS c
        INNER JOIN sys.tables AS t ON t.object_id = c.object_id
        WHERE
            SCHEMA_NAME(t.schema_id) <> 'dbo'
            AND TYPE_NAME(c.user_type_id)
                IN ('float', 'real', 'money', 'smallmoney', 'datetime', 'smalldatetime', 'text', 'ntext', 'char')
        """
    )
    assert {(row["place"], row["rule_broken"]) for row in broken} == {
        # Nobody deletes a scale, a category or an item by itself, which is when the index would be used.
        ("FK_LoadedCompany_Scale", "foreign key without an index"),
        ("FK_WarehouseItem_Category", "foreign key without an index"),
        ("FK_StoreItem_WarehouseItem", "foreign key without an index"),
    }


@pytest.fixture
def report_reader(db: Database) -> str:
    db.run("IF USER_ID('test_reader') IS NULL CREATE USER test_reader WITHOUT LOGIN")
    db.run("ALTER ROLE ReportReader ADD MEMBER test_reader")
    return "test_reader"


def test_a_report_reader_runs_reports_and_nothing_else(company: Company, db: Database, report_reader: str) -> None:
    db.run(f"EXECUTE AS USER = '{report_reader}'")
    try:
        db.rows("EXEC rpt.StockOnDate @OnDate = '20260601'")
        for forbidden in (
            "SELECT TOP (1) 1 FROM dbo.[Lab Retail$Item]",
            "SELECT TOP (1) 1 FROM nav.[Item]",
            "SELECT TOP (1) 1 FROM repl.Proposal",
            "EXEC repl.CreateProposal @AsOfDate = '20260601'",
        ):
            with pytest.raises(pymssql.Error, match="permission was denied"):
                db.rows(forbidden)
    finally:
        db.run("REVERT")
