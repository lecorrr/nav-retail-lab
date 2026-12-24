"""Every constraint of the schemas `repl` and `cnt` turns away what it is there for."""

from __future__ import annotations

import pymssql
import pytest
from conftest import Database, Value

NOW = "2026-06-30T18:00:00"
SCAN_ID = "6f1c0000-0000-4000-8000-000000000001"

# A row that every constraint lets in.
GOOD: dict[str, dict[str, Value]] = {
    "repl.Proposal": {
        "AsOfDate": "2026-06-30",
        "HistoryDays": 56,
        "LeadTimeDays": 3,
        "ReviewDays": 7,
        "SafetyDays": 3,
    },
    "repl.ProposalLine": {
        "LocationCode": "S001",
        "ItemNo": "1001",
        "VariantCode": "",
        "SourceCode": "CENTRAL",
        "SoldQty": 0,
        "DaysInStock": 0,
        "DailyDemand": 0,
        "OnHandQty": 0,
        "IncomingQty": 0,
        "TargetQty": 0,
        "PackSize": 1,
        "NeededQty": 5,
        "AllocatedQty": 5,
    },
    "cnt.StockCount": {"LocationCode": "S001", "StartedBy": "Ірина"},
    "cnt.Scan": {
        "ScanId": SCAN_ID,
        "ItemNo": "1001",
        "VariantCode": "",
        "Quantity": 1,
        "Shelf": "",
        "CountedBy": "Олена",
        "ScannedAt": NOW,
        "LedgerEntryNo": 0,
        "RecountNo": 0,
    },
    "cnt.Recount": {"ItemNo": "1001", "VariantCode": "", "AskedBy": "Ірина"},
    "cnt.StockCountLine": {
        "ItemNo": "1001",
        "VariantCode": "",
        "BookQty": 1,
        "CountedQty": 1,
        "WasScanned": 1,
        "UnitCost": 1,
    },
}
# What each constraint is there for: the table, and the fields that make a good row a bad one.
BAD: dict[str, tuple[str, dict[str, Value]]] = {
    "CK_Proposal_Status": ("repl.Proposal", {"Status": "Lost", "ReleasedAt": NOW, "ReleasedBy": "sa"}),
    "CK_Proposal_HistoryDays": ("repl.Proposal", {"HistoryDays": 6}),
    "CK_Proposal_LeadTimeDays": ("repl.Proposal", {"LeadTimeDays": -1}),
    "CK_Proposal_ReviewDays": ("repl.Proposal", {"ReviewDays": 0}),
    "CK_Proposal_SafetyDays": ("repl.Proposal", {"SafetyDays": 61}),
    "CK_Proposal_Released": ("repl.Proposal", {"Status": "Released"}),
    "UX_Proposal_OneDraftADay": ("repl.Proposal", {}),
    "FK_ProposalLine_Proposal": ("repl.ProposalLine", {"ProposalId": 0}),
    "CK_ProposalLine_PackSize": ("repl.ProposalLine", {"PackSize": -1}),
    "CK_ProposalLine_NeededQty": ("repl.ProposalLine", {"NeededQty": 0, "AllocatedQty": 0}),
    "CK_ProposalLine_AllocatedQty": ("repl.ProposalLine", {"AllocatedQty": 6}),
    "CK_ProposalLine_TransferOrderNo": ("repl.ProposalLine", {"TransferOrderNo": ""}),
    "CK_StockCount_Status": ("cnt.StockCount", {"Status": "Lost", "EndedAt": NOW, "EndedBy": "Ірина"}),
    "CK_StockCount_StartedBy": ("cnt.StockCount", {"LocationCode": "S002", "StartedBy": ""}),
    "CK_StockCount_Ended": ("cnt.StockCount", {"Status": "Closed"}),
    "UX_StockCount_OneOpenPerLocation": ("cnt.StockCount", {}),
    "FK_Scan_StockCount": ("cnt.Scan", {"StockCountId": 0}),
    "UX_Scan_ScanId": ("cnt.Scan", {}),
    "CK_Scan_Quantity": ("cnt.Scan", {"Quantity": 10_000}),
    "CK_Scan_CountedBy": ("cnt.Scan", {"CountedBy": ""}),
    "CK_Scan_LedgerEntryNo": ("cnt.Scan", {"LedgerEntryNo": -1}),
    "CK_Scan_RecountNo": ("cnt.Scan", {"RecountNo": -1}),
    "FK_Recount_StockCount": ("cnt.Recount", {"StockCountId": 0}),
    "CK_Recount_AskedBy": ("cnt.Recount", {"AskedBy": ""}),
    "FK_StockCountLine_StockCount": ("cnt.StockCountLine", {"StockCountId": 0}),
    "CK_StockCountLine_CountedQty": ("cnt.StockCountLine", {"CountedQty": -1}),
    "CK_StockCountLine_WasScanned": ("cnt.StockCountLine", {"WasScanned": 0}),
}
PARENTS = {
    "repl.ProposalLine": ("repl.Proposal", "ProposalId"),
    "cnt.Scan": ("cnt.StockCount", "StockCountId"),
    "cnt.Recount": ("cnt.StockCount", "StockCountId"),
    "cnt.StockCountLine": ("cnt.StockCount", "StockCountId"),
}


def insert(db: Database, table: str, row: dict[str, Value]) -> None:
    columns = ", ".join(row)
    db.run(f"INSERT INTO {table} ({columns}) VALUES ({', '.join(['%s'] * len(row))})", *row.values())


@pytest.mark.parametrize("constraint", BAD)
def test_what_a_constraint_is_there_for_does_not_get_in(db: Database, constraint: str) -> None:
    table, bad = BAD[constraint]
    good = dict(GOOD[table])
    if table in PARENTS:
        parent, key = PARENTS[table]
        insert(db, parent, GOOD[parent])
        good[key] = db.value(f"SELECT {key} FROM {parent}")
    insert(db, table, good)
    if not constraint.startswith("UX_"):  # those need the good row, to be its double
        db.run(f"DELETE FROM {table}")
    with pytest.raises(pymssql.IntegrityError, match=constraint):
        insert(db, table, good | bad)


def test_no_constraint_is_forgotten_here(db: Database) -> None:
    rows = db.rows(
        """
        SELECT name FROM sys.check_constraints WHERE SCHEMA_NAME(schema_id) IN ('repl', 'cnt')
        UNION ALL
        SELECT name FROM sys.foreign_keys WHERE SCHEMA_NAME(schema_id) IN ('repl', 'cnt')
        UNION ALL
        SELECT i.name
        FROM sys.indexes AS i
        INNER JOIN sys.tables AS t ON t.object_id = i.object_id
        WHERE
            SCHEMA_NAME(t.schema_id) IN ('repl', 'cnt')
            AND i.is_unique = 1 AND i.is_primary_key = 0
        """
    )
    assert {row["name"] for row in rows} == set(BAD)
