"""Connections to the test databases, and a small Navision company to fill by hand.

`make test` creates the databases. Without a server the tests are skipped on a laptop and fail in the
pipeline, where skipping would hide that nothing was tested.
"""

from __future__ import annotations

import datetime as dt
import json
import os
import threading
from collections.abc import Callable, Iterator, Mapping
from decimal import Decimal
from typing import Any

import pymssql
import pytest

COMPANY_DB = "nav_lab_test"
ADMIN_DB = "nav_admin_test"
JOBS = [f"{COMPANY_DB} {task}" for task in ("backup", "ledger check", "maintenance", "restore drill", "web orders")]
AS_OF = dt.date(2026, 6, 30)
BLANK_DATE = dt.datetime(1753, 1, 1)
SALE, TRANSFER = 1, 4
EVERYBODY = 2  # the sales type of a price or a discount

type Row = dict[str, Any]
type Value = str | int | float | Decimal | dt.date | None
type Propose = Callable[..., dict[str, Row]]

# Navision's fields in a price or discount line, by the names that the tests use. Any other name is that of the goods.
PRICE_FIELDS = {
    "sales_type": "Sales Type",
    "sales_code": "Sales Code",
    "first_day": "Starting Date",
    "last_day": "Ending Date",
    "minimum": "Minimum Quantity",
    "variant": "Variant Code",
    "currency": "Currency Code",
    "unit": "Unit of Measure Code",
    "takes_discount": "Allow Line Disc_",
    "with_vat": "Price Includes VAT",
    "type": "Type",
}

# Child tables first, so foreign keys never stand in the way.
TABLES = (
    "bas.Document",
    "bas.Exchange",
    "vat.InvoiceLine",
    "vat.Invoice",
    "vat.Exemption",
    "vat.Signer",
    "till.ZReport",
    "till.ReceiptLine",
    "till.Receipt",
    "till.Document",
    "till.Register",
    "sim.TillPackage",
    "web.OfferedPrice",
    "web.OfferedStock",
    "web.WebOrderLine",
    "web.WebOrder",
    "web.ServingLocation",
    "cnt.StockCountLine",
    "cnt.Recount",
    "cnt.Scan",
    "cnt.StockCount",
    "repl.ProposalLine",
    "repl.Proposal",
    "sim.JournalLine",
    "sim.StoreItem",
    "sim.WarehouseItem",
    "sim.LoadedCompany",
    "nav.[G_L - Item Ledger Relation]",
    "nav.[G_L Entry]",
    "nav.[G_L Account]",
    "nav.[Inventory Posting Setup]",
    "nav.[General Posting Setup]",
    "nav.[Post Value Entry to G_L]",
    "nav.[Value Entry]",
    "nav.[Item Ledger Entry]",
    "nav.[Transfer Line]",
    "nav.[Transfer Header]",
    "nav.[Stockkeeping Unit]",
    "nav.[Item Cross Reference]",
    "nav.[Sales Price]",
    "nav.[Sales Line Discount]",
    "nav.[Customer]",
    "nav.[Customer Price Group]",
    "nav.[Customer Discount Group]",
    "nav.[Item Discount Group]",
    "nav.[VAT Posting Setup]",
    "nav.[Item]",
    "nav.[Item Category]",
    "nav.[Vendor]",
    "nav.[Location]",
    "nav.[Company Information]",
)


class Database:
    """Runs statements and hands rows back as dictionaries."""

    def __init__(self, name: str = COMPANY_DB, login: str = "sa") -> None:
        self.connection = pymssql.connect(
            server=os.environ.get("NAVLAB_HOST", "127.0.0.1"),
            port=os.environ.get("NAVLAB_PORT", "14330"),
            user=login,
            password=os.environ["MSSQL_SA_PASSWORD" if login == "sa" else f"{login.upper()}_PASSWORD"],
            database=name,
            autocommit=True,
            login_timeout=10,
            timeout=600,
        )

    def rows(self, sql: str, *parameters: Value) -> list[Row]:
        with self.connection.cursor(as_dict=True) as cursor:
            cursor.execute(sql, parameters)
            return list(cursor.fetchall()) if cursor.description else []

    def run(self, sql: str, *parameters: Value) -> None:
        with self.connection.cursor() as cursor:
            cursor.execute(sql, parameters)
            while cursor.nextset():  # an error raised after a result set shows up only here
                pass

    def messages(self, sql: str, *parameters: Value) -> list[str]:
        """What a statement prints."""
        printed: list[str] = []

        def keep(_state: int, _severity: int, _server: bytes, _procedure: bytes, _line: int, text: bytes) -> None:
            printed.append(text.decode())

        self.connection._conn.set_msghandler(keep)
        self.run(sql, *parameters)
        self.connection._conn.set_msghandler(None)
        return printed

    def value(self, sql: str, *parameters: Value) -> Any:
        """The single value a query returns. It may have no name, as in SELECT COUNT(*), which a cursor
        that returns dictionaries refuses."""
        with self.connection.cursor() as cursor:
            cursor.execute(sql, parameters)
            [[value]] = cursor.fetchall()
        return value

    def clear(self) -> None:
        for table in TABLES:
            self.run(f"DELETE FROM {table}")

    def close(self) -> None:
        self.connection.close()


def at_once(work: list[Callable[[Database], None]]) -> list[pymssql.Error]:
    """Every piece of work gets a connection of its own and starts together with the others. Returns what failed."""
    start = threading.Barrier(len(work))
    failures: list[pymssql.Error] = []

    def run(piece: Callable[[Database], None]) -> None:
        connection = Database()
        try:
            start.wait()
            piece(connection)
        except pymssql.Error as failure:
            failures.append(failure)
        finally:
            connection.close()

    threads = [threading.Thread(target=run, args=(piece,)) for piece in work]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    return failures


def to_json(document: object) -> str:
    """Rows for the lab's extension in Business Central."""
    return json.dumps(document, default=lambda value: float(value) if isinstance(value, Decimal) else str(value))


class Company:
    """Writes Navision records. A test gives the fields it cares about; the rest are blank, the way
    Navision stores them: empty text, zero, the first of January 1753."""

    def __init__(self, db: Database) -> None:
        self.db = db
        self.entry_no = 0
        self.fields: dict[str, dict[str, Value]] = {}

    def insert(self, table: str, values: Mapping[str, Value]) -> None:
        if table not in self.fields:
            blank: dict[str, Value] = {"nvarchar": "", "datetime": BLANK_DATE}
            self.fields[table] = {
                row["name"]: blank.get(row["type"], 0)
                for row in self.db.rows(
                    "SELECT COLUMN_NAME AS name, DATA_TYPE AS type FROM INFORMATION_SCHEMA.COLUMNS"
                    " WHERE TABLE_NAME = %s AND DATA_TYPE <> 'timestamp'",
                    f"Lab Retail${table}",
                )
            }
        unknown = values.keys() - self.fields[table].keys()
        assert not unknown, f"{table} has no field {sorted(unknown)}"
        row = self.fields[table] | dict(values)
        names = ", ".join(f"[{name}]" for name in row)
        self.db.run(f"INSERT INTO nav.[{table}] ({names}) VALUES ({', '.join(['%s'] * len(row))})", *row.values())

    def location(self, code: str) -> None:
        self.insert("Location", {"Code": code, "Name": f"Location {code}"})

    def item(  # noqa: PLR0913 - the fields of an item
        self,
        no: str,
        *,
        category: str = "TOYS",
        blocked: bool = False,
        price: int | Decimal = 0,
        cost: int = 0,
        discount_group: str = "",
        vat_group: str = "VAT20",
        tariff: str = "9503",
        origin: str = "UA",
    ) -> None:
        self.insert(
            "Item",
            {
                "No_": no,
                "Description": f"Item {no}",
                "Item Category Code": category,
                "Blocked": int(blocked),
                "Unit Price": price,
                "Unit Cost": cost,
                "Item Disc_ Group": discount_group,
                "Price Includes VAT": 1,
                "Base Unit of Measure": "PCS",
                "VAT Prod_ Posting Group": vat_group,
                "Inventory Posting Group": "RESALE",
                "Tariff No_": tariff,
                "Country_Region of Origin Code": origin,
            },
        )

    def customer(
        self, no: str, *, price_group: str = "", discount_group: str = "", takes_discount: bool = True
    ) -> None:
        self.insert(
            "Customer",
            {
                "No_": no,
                "Customer Price Group": price_group,
                "Customer Disc_ Group": discount_group,
                "VAT Bus_ Posting Group": "DOMESTIC",
                "Allow Line Disc_": int(takes_discount),
            },
        )

    def price(self, amount: int | Decimal, **fields: Value) -> None:
        """A price line for item 1001, for everybody and all time unless told otherwise. PRICE_FIELDS has the names."""
        blank: dict[str, Value] = {
            "Item No_": "1001",
            "Sales Type": EVERYBODY,
            "Price Includes VAT": 1,
            "Allow Line Disc_": 1,
        }
        named = {PRICE_FIELDS.get(name, "Item No_"): value for name, value in fields.items()}
        self.insert("Sales Price", blank | {"Unit Price": amount} | named)

    def discount(self, percent: int | Decimal, **fields: Value) -> None:
        """The same for a discount line. Its goods are an item, or with type 1 an item discount group."""
        blank: dict[str, Value] = {"Type": 0, "Code": "1001", "Sales Type": EVERYBODY}
        named = {PRICE_FIELDS.get(name, "Code"): value for name, value in fields.items()}
        self.insert("Sales Line Discount", blank | {"Line Discount _": percent} | named)

    def sku(  # noqa: PLR0913 - the fields of a stockkeeping unit
        self,
        location: str,
        *,
        item: str = "1001",
        pack: int = 1,
        safety: int = 0,
        system: int = 2,
        source: str = "CENTRAL",
    ) -> None:
        self.insert(
            "Stockkeeping Unit",
            {
                "Location Code": location,
                "Item No_": item,
                "Order Multiple": pack,
                "Safety Stock Quantity": safety,
                "Replenishment System": system,
                "Transfer-from Code": source,
            },
        )

    def post(  # noqa: PLR0913 - the fields of an entry
        self,
        location: str,
        quantity: int,
        on: dt.date,
        *,
        item: str = "1001",
        entry_type: int | None = None,
        cost: int | Decimal | None = None,
        sales: int | Decimal = 0,
        order: str = "",
        document: str | None = None,
        transfer_order: str = "",
    ) -> int:
        """One item ledger entry with its value entry. Goods going out are a sale unless told otherwise. Every entry
        stays open: nothing here applies sales to receipts. The cost waits for the general ledger."""
        self.entry_no += 1
        if entry_type is None:
            entry_type = SALE if quantity < 0 else 0
        if cost is None:
            cost = quantity * 10
        moment = on if isinstance(on, dt.datetime) else dt.datetime.combine(on, dt.time())
        shared: dict[str, Value] = {
            "Entry No_": self.entry_no,
            "Item No_": item,
            "Location Code": location,
            "Posting Date": moment,
            "Document No_": document or f"DOC{self.entry_no}",
            "Order No_": transfer_order,
            "Invoiced Quantity": quantity,
        }
        self.insert(
            "Item Ledger Entry",
            shared
            | {
                "Entry Type": entry_type,
                "Quantity": quantity,
                "Remaining Quantity": quantity,
                "Open": 1,
                "Positive": int(quantity > 0),
                "External Document No_": order,
            },
        )
        self.insert(
            "Value Entry",
            shared
            | {
                "Item Ledger Entry Type": entry_type,
                "Item Ledger Entry No_": self.entry_no,
                "Item Ledger Entry Quantity": quantity,
                "Cost Amount (Actual)": cost,
                "Sales Amount (Actual)": sales,
                "Inventoriable": 1,
                "Inventory Posting Group": "RESALE",
                "Gen_ Bus_ Posting Group": "" if entry_type == TRANSFER else "DOMESTIC",
                "Gen_ Prod_ Posting Group": "RETAIL",
            },
        )
        if cost:
            self.insert(
                "Post Value Entry to G_L", {"Value Entry No_": self.entry_no, "Item No_": item, "Posting Date": moment}
            )
        return self.entry_no

    def forget_movements(self) -> None:
        """Empties the ledgers of the goods. Items and places stay."""
        for table in ("Value Entry", "Item Ledger Entry", "Post Value Entry to G_L"):
            self.db.run(f"DELETE FROM nav.[{table}]")

    def transfer_line(
        self, to: str, *, in_transit: int = 0, outstanding: int = 0, item: str = "1001", derived_from: int = 0
    ) -> None:
        """A line of a transfer order. For goods that were shipped Navision adds one that is derived from it and starts
        at the in-transit location."""
        self.entry_no += 1
        self.insert(
            "Transfer Line",
            {
                "Document No_": f"TO{self.entry_no}",
                "Line No_": 10000,
                "Item No_": item,
                "Outstanding Qty_ (Base)": outstanding,
                "Qty_ in Transit (Base)": in_transit,
                "Transfer-from Code": "TRANSIT" if derived_from else "CENTRAL",
                "Transfer-to Code": to,
                "Derived From Line No_": derived_from,
            },
        )

    def store(self, code: str, *, sold: int, left: int, pack: int = 1) -> None:
        """A store that had the item on the shelf for all 56 days of history, sold this many in them
        and has this many left."""
        self.sku(code, pack=pack)
        self.post(code, sold + left, AS_OF - dt.timedelta(days=90))
        if sold:
            self.post(code, -sold, AS_OF)


@pytest.fixture(scope="session")
def server() -> None:
    if "MSSQL_SA_PASSWORD" in os.environ:
        return
    reason = "MSSQL_SA_PASSWORD is not set. Run the tests with: make test"
    if os.environ.get("CI"):
        pytest.fail(reason)
    pytest.skip(reason)


@pytest.fixture
def db(server: None) -> Iterator[Database]:
    database = Database()
    database.clear()
    yield database
    database.close()


@pytest.fixture(scope="module")
def tiny(server: None) -> Iterator[Database]:
    """Three stores, 60 items, twelve weeks. The tests that share it only read, and none with the db fixture comes
    between them: that one empties the database."""
    database = Database()
    database.clear()
    database.run("EXEC sim.LoadCompany @ScaleName = 'tiny'")
    yield database
    database.close()


@pytest.fixture
def second_connection(server: None) -> Iterator[Database]:
    database = Database()
    yield database
    database.close()


@pytest.fixture
def admin(db: Database) -> Iterator[Database]:
    """The admin database. There are no backups of the test company yet, and the next one starts a new chain."""
    database = Database(ADMIN_DB)
    clean_up(database)
    database.run(f"ALTER DATABASE {COMPANY_DB} SET RECOVERY SIMPLE")
    database.run(f"ALTER DATABASE {COMPANY_DB} SET RECOVERY FULL")
    yield database
    clean_up(database)
    database.close()


@pytest.fixture
def jobs(admin: Database) -> Database:
    """The admin database with the jobs of the test company. They are switched off, so that they run when a test
    starts them and never by the clock."""
    admin.run(f"EXEC dbo.CreateJobs '{COMPANY_DB}'")
    for job in JOBS:
        admin.run("EXEC msdb.dbo.sp_update_job @job_name = %s, @enabled = 0", job)
    return admin


def clean_up(admin: Database) -> None:
    for row in admin.rows("SELECT name FROM sys.databases WHERE name LIKE %s", f"{COMPANY_DB}[_]%"):
        admin.run(f"DROP DATABASE [{row['name']}]")
    for row in admin.rows("SELECT name FROM msdb.dbo.sysjobs WHERE name LIKE %s", f"{COMPANY_DB} %"):
        admin.run("EXEC msdb.dbo.sp_delete_job @job_name = %s", row["name"])
    admin.run(f"EXEC master.sys.xp_delete_files '/backup/{COMPANY_DB}/*', '/backup/{COMPANY_DB}_scratch/*'")
    admin.run("DELETE FROM dbo.RestoreDrill")
    admin.run("DELETE FROM dbo.MaintenanceStep")


@pytest.fixture
def company(db: Database) -> Company:
    """One item and a warehouse. The warehouse is empty and there are no stores yet."""
    built = Company(db)
    built.location("CENTRAL")
    built.item("1001")
    return built


@pytest.fixture
def propose(db: Database) -> Propose:
    """Calculates a proposal and returns its lines by store."""

    def run(as_of: dt.date = AS_OF, **days: int) -> dict[str, Row]:
        options = "".join(f", @{name} = {value:d}" for name, value in days.items())
        [summary] = db.rows(f"EXEC repl.CreateProposal @AsOfDate = %s{options}", as_of.isoformat())
        lines = db.rows("SELECT * FROM repl.ProposalLine WHERE ProposalId = %s", summary["ProposalId"])
        assert summary["Lines"] == len(lines)
        return {line["LocationCode"]: line for line in lines}

    return run
