"""A small company whose books go to BAS. A test may let days pass, deliveries come and costs change."""

from __future__ import annotations

import datetime as dt
from decimal import Decimal

from conftest import Company, Database, Row
from made_up_shop import DAY, JUNE_1, enter_pieces, forget_receipts
from made_up_till import Line, open_till, send


class Books:
    """Two stores, a vendor and goods of two categories. BAS has the books from the first of June on."""

    def __init__(self, company: Company, db: Database) -> None:
        self.company, self.db = company, db
        for store in ("S001", "S002"):
            company.location(store)
        company.item("1002", category="FOOD", vat_group="VAT7")
        company.insert("Vendor", {"No_": "V1", "Name": "Vendor & Co"})
        self.reset()

    def reset(self) -> None:
        for table in ("bas.Document", "bas.Exchange"):
            self.db.run(f"DELETE FROM {table}")
        forget_receipts(self.db)
        self.company.forget_movements()
        self.db.run("INSERT INTO bas.Exchange (BeginsOn) VALUES (%s)", JUNE_1)
        enter_pieces(self.db)
        self.tills = {store: open_till(self.db, store) for store in ("S001", "S002")}
        self.sales: list[int] = []  # ledger entries
        self.receipts: list[int] = []
        self.day = JUNE_1 - DAY

    def next_day(self, *amounts: int, cash: bool = False) -> dt.date:
        """Every store sells one piece for the next of these amounts, and the day gets its tax invoice."""
        self.day += DAY
        for till, amount in zip(self.tills.values(), amounts, strict=False):
            till.at(self.day)
            till.sell(Line("1001", 1, amount), cash=cash)
        self.end_day()
        for store, amount in zip(self.tills, amounts, strict=False):
            self.sales.append(
                self.company.post(store, -1, self.day, cost=-10, sales=round(Decimal(amount) / Decimal("1.2"), 2))
            )
        return self.day

    def end_day(self) -> None:
        for till in self.tills.values():
            till.at(self.day, hour=21)
            till.close()
            send(self.db, till)
        self.db.run("EXEC vat.MakeInvoices %s, %s", self.day, self.day)

    def receive_goods(self, cost: int) -> str:
        number = self.company.post(
            "CENTRAL", 5, self.day, cost=cost, document=f"PR{len(self.receipts) + 1}", order="A-17"
        )
        self.db.run("UPDATE nav.[Item Ledger Entry] SET [Source No_] = 'V1' WHERE [Entry No_] = %d", number)
        self.receipts.append(number)
        return f"PR{len(self.receipts)}"

    def adjust_cost(self, entry: int, amount: int) -> None:
        """What Navision posts when goods turn out to have cost something else."""
        self.company.entry_no += 1
        [old] = self.db.rows("SELECT * FROM nav.[Value Entry] WHERE [Entry No_] = %d", entry)
        kept = {name: value for name, value in old.items() if name != "timestamp"}
        zero = {name: 0 for name in ("Sales Amount (Actual)", "Invoiced Quantity", "Item Ledger Entry Quantity")}
        self.company.insert(
            "Value Entry", kept | zero | {"Entry No_": self.company.entry_no, "Cost Amount (Actual)": amount}
        )

    def documents(self) -> dict[tuple[str, str], Row]:
        """What BAS has to know, as it was written down last."""
        return {(row["Kind"], row["DocumentKey"]): row for row in self.db.rows("EXEC bas.ListDocuments")}
