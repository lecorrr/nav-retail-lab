"""Every constraint of the schemas `repl`, `cnt` and `web` turns away what it is there for."""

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
    "web.ServingLocation": {"LocationCode": "S001", "TakesOrders": 1, "KeepBackQty": 1, "KeepDays": 3},
    "web.WebOrder": {
        "OrderNo": "W-1",
        "CustomerNo": "WEB",
        "DiscountGroupCode": "",
        "LocationCode": "S001",
        "LastDay": "2026-06-30",
        "LedgerEntryNo": 0,
    },
    "web.WebOrderLine": {
        "ItemNo": "1001",
        "VariantCode": "",
        "Quantity": 2,
        "UnitPrice": 100,
        "LineDiscountPercent": 10,
        "LineAmount": 180,
    },
    "web.OfferedPrice": {"ItemNo": "1001", "UnitPrice": 100, "LineDiscountPercent": 10, "Price": 90, "IsForSale": 1},
    "web.OfferedStock": {"LocationCode": "S001", "ItemNo": "1001", "VariantCode": "", "AvailableQty": 1},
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
    "CK_ProposalLine_PromisedQty": ("repl.ProposalLine", {"PromisedQty": -1}),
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
    "CK_ServingLocation_KeepBackQty": ("web.ServingLocation", {"KeepBackQty": -1}),
    "CK_ServingLocation_KeepDays": ("web.ServingLocation", {"KeepDays": 31}),
    "FK_WebOrder_ServingLocation": ("web.WebOrder", {"LocationCode": "S009"}),
    "UX_WebOrder_OrderNo": ("web.WebOrder", {}),
    "CK_WebOrder_OrderNo": ("web.WebOrder", {"OrderNo": "w-1"}),
    "CK_WebOrder_Status": ("web.WebOrder", {"Status": "Lost", "EndedAt": NOW}),
    "CK_WebOrder_LedgerEntryNo": ("web.WebOrder", {"LedgerEntryNo": -1}),
    "CK_WebOrder_EndedAt": ("web.WebOrder", {"Status": "Done"}),
    "CK_WebOrder_Reason": ("web.WebOrder", {"Reason": "changed his mind"}),
    "FK_WebOrderLine_WebOrder": ("web.WebOrderLine", {"WebOrderId": 0}),
    "CK_WebOrderLine_Quantity": ("web.WebOrderLine", {"Quantity": 1000}),
    "CK_WebOrderLine_UnitPrice": ("web.WebOrderLine", {"UnitPrice": 0}),
    "CK_WebOrderLine_LineDiscountPercent": ("web.WebOrderLine", {"LineDiscountPercent": 101}),
    "CK_WebOrderLine_LineAmount": ("web.WebOrderLine", {"LineAmount": -1}),
    "CK_WebOrderLine_PostedQty": ("web.WebOrderLine", {"PostedQty": 3}),
    "CK_OfferedPrice_UnitPrice": ("web.OfferedPrice", {"UnitPrice": 0}),
    "CK_OfferedPrice_LineDiscountPercent": ("web.OfferedPrice", {"LineDiscountPercent": -1}),
    "CK_OfferedPrice_Price": ("web.OfferedPrice", {"Price": -1}),
    "FK_OfferedStock_ServingLocation": ("web.OfferedStock", {"LocationCode": "S009"}),
    "CK_OfferedStock_AvailableQty": ("web.OfferedStock", {"AvailableQty": -1}),
}
PARENTS = {
    "repl.ProposalLine": ("repl.Proposal", "ProposalId"),
    "cnt.Scan": ("cnt.StockCount", "StockCountId"),
    "cnt.Recount": ("cnt.StockCount", "StockCountId"),
    "cnt.StockCountLine": ("cnt.StockCount", "StockCountId"),
    "web.WebOrder": ("web.ServingLocation", "LocationCode"),
    "web.WebOrderLine": ("web.WebOrder", "WebOrderId"),
    "web.OfferedStock": ("web.ServingLocation", "LocationCode"),
}
SCHEMAS = "('repl', 'cnt', 'web')"


def insert(db: Database, table: str, row: dict[str, Value]) -> None:
    columns = ", ".join(row)
    db.run(f"INSERT INTO {table} ({columns}) VALUES ({', '.join(['%s'] * len(row))})", *row.values())


def good_row(db: Database, table: str) -> dict[str, Value]:
    """A row that can be inserted: the rows that it refers to are there."""
    row = dict(GOOD[table])
    if table in PARENTS:
        parent, key = PARENTS[table]
        insert(db, parent, good_row(db, parent))
        row[key] = db.value(f"SELECT {key} FROM {parent}")
    return row


@pytest.mark.parametrize("constraint", BAD)
def test_what_a_constraint_is_there_for_does_not_get_in(db: Database, constraint: str) -> None:
    table, bad = BAD[constraint]
    good = good_row(db, table)
    insert(db, table, good)
    if not constraint.startswith("UX_"):  # those need the good row, to be its double
        db.run(f"DELETE FROM {table}")
    with pytest.raises(pymssql.IntegrityError, match=constraint):
        insert(db, table, good | bad)


def test_no_constraint_is_forgotten_here(db: Database) -> None:
    rows = db.rows(
        f"""
        SELECT name FROM sys.check_constraints WHERE SCHEMA_NAME(schema_id) IN {SCHEMAS}
        UNION ALL
        SELECT name FROM sys.foreign_keys WHERE SCHEMA_NAME(schema_id) IN {SCHEMAS}
        UNION ALL
        SELECT i.name
        FROM sys.indexes AS i
        INNER JOIN sys.tables AS t ON t.object_id = i.object_id
        WHERE
            SCHEMA_NAME(t.schema_id) IN {SCHEMAS}
            AND i.is_unique = 1 AND i.is_primary_key = 0
        """
    )
    assert {row["name"] for row in rows} == set(BAD)
