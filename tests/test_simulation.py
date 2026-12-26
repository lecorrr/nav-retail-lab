"""The simulated company: is it sound, is it repeatable, and do the reports agree with its ledgers?"""

from __future__ import annotations

import datetime as dt
import json
from decimal import ROUND_HALF_UP, Decimal

import pymssql
import pytest
from conftest import SALE, Database, Row

LAST_SUNDAY = dt.date(2026, 12, 20)
VAT = Decimal("1.2")


def ledger(db: Database) -> list[tuple[object, ...]]:
    return [
        tuple(row.values())
        for row in db.rows(
            "SELECT e.[Entry No_], e.[Posting Date], e.[Document No_], e.[Location Code], e.[Item No_], e.[Quantity],"
            " e.[Remaining Quantity], v.[Cost Amount (Actual)], v.[Sales Amount (Actual)]"
            " FROM nav.[Item Ledger Entry] AS e"
            " INNER JOIN nav.[Value Entry] AS v ON v.[Item Ledger Entry No_] = e.[Entry No_] ORDER BY e.[Entry No_]"
        )
    ]


def test_the_ledgers_pass_every_check(tiny: Database) -> None:
    assert tiny.value("SELECT COUNT(*) FROM nav.[Item Ledger Entry]") > 1000
    assert tiny.rows("EXEC ops.CheckLedgers") == []


def test_the_company_is_marked_complete(tiny: Database) -> None:
    [row] = tiny.rows("SELECT * FROM sim.LoadedCompany")
    assert (row["ScaleName"], row["LastDate"]) == ("tiny", LAST_SUNDAY)
    assert row["FinishedAt"] is not None


def test_the_log_is_kept_again_after_the_load(tiny: Database) -> None:
    assert tiny.value("SELECT recovery_model_desc FROM sys.databases WHERE database_id = DB_ID()") == "FULL"


def test_every_item_has_a_bar_code_with_a_correct_check_digit(tiny: Database) -> None:
    codes = tiny.rows(
        "SELECT i.[No_] AS item, x.[Cross-Reference No_] AS code FROM nav.[Item] AS i"
        " LEFT JOIN nav.[Item Cross Reference] AS x ON x.[Item No_] = i.[No_] AND x.[Cross-Reference Type] = 3"
    )
    assert len(codes) == 60
    for row in codes:
        digits = [int(digit) for digit in row["code"]]
        assert row["code"].startswith(f"200000{row['item']}")
        assert len(digits) == 13
        assert (sum(digits[::2]) + 3 * sum(digits[1::2])) % 10 == 0


def test_trade_fills_every_week_up_to_the_last_day(tiny: Database) -> None:
    [row] = tiny.rows(
        "SELECT MIN([Posting Date]) AS first, MAX([Posting Date]) AS last,"
        " COUNT(DISTINCT DATEDIFF(DAY, '20260928', [Posting Date]) / 7) AS weeks"
        " FROM nav.[Item Ledger Entry] WHERE [Entry Type] = %s",
        SALE,
    )
    assert (row["first"].date(), row["last"].date(), row["weeks"]) == (dt.date(2026, 9, 28), LAST_SUNDAY, 12)


def test_open_transfer_lines_are_what_is_on_the_road(tiny: Database) -> None:
    on_the_road = tiny.value("SELECT SUM([Quantity]) FROM nav.[Item Ledger Entry] WHERE [Location Code] = N'TRANSIT'")
    assert on_the_road > 0
    assert on_the_road == tiny.value("SELECT SUM([Qty_ in Transit (Base)]) FROM nav.[Transfer Line]")


def test_open_entries_are_the_newest_receipts(tiny: Database) -> None:
    # First in, first out: no receipt may be used up while an older one of the same goods is still open.
    assert (
        tiny.value(
            "SELECT COUNT(*) FROM nav.[Item Ledger Entry] AS older"
            " INNER JOIN nav.[Item Ledger Entry] AS newer"
            " ON newer.[Location Code] = older.[Location Code] AND newer.[Item No_] = older.[Item No_]"
            " AND newer.[Entry No_] > older.[Entry No_] AND newer.[Posting Date] >= older.[Posting Date]"
            " WHERE older.[Positive] = 1 AND newer.[Positive] = 1"
            " AND older.[Remaining Quantity] > 0 AND newer.[Remaining Quantity] < newer.[Quantity]"
        )
        == 0
    )


def test_sales_are_posted_at_the_price_less_the_discount(tiny: Database) -> None:
    def kopecks(amount: Decimal) -> Decimal:
        return amount.quantize(Decimal("0.01"), ROUND_HALF_UP)

    rates = set()
    for sale in tiny.rows(
        "SELECT -v.[Valued Quantity] AS units, i.[Unit Price] AS price, v.[Sales Amount (Actual)] AS amount,"
        " -v.[Discount Amount] AS discount"
        " FROM nav.[Value Entry] AS v INNER JOIN nav.[Item] AS i ON i.[No_] = v.[Item No_]"
        " WHERE v.[Item Ledger Entry Type] = %s",
        SALE,
    ):
        full = sale["units"] * sale["price"]
        rate = round(sale["discount"] * VAT / full, 2)
        assert (sale["amount"], sale["discount"]) == (kopecks(full * (1 - rate) / VAT), kopecks(full * rate / VAT))
        rates.add(rate)
    assert rates == {Decimal(percent) / 100 for percent in (0, 10, 15, 20, 25, 30)}


def test_every_sale_was_made_at_the_price_of_its_day(tiny: Database) -> None:
    """The price lists know the promotions of the past, and nothing about the trade was changed for them."""
    sales = "SELECT COUNT(*) FROM nav.[Value Entry] WHERE [Item Ledger Entry Type] = 1 AND [Discount Amount] <> 0"
    assert tiny.value(sales) > 100
    assert tiny.rows("EXEC rpt.SalesOffPriceList '20260928', '20261220'") == []


def test_new_prices_begin_on_the_monday_after_the_last_day_of_trade(tiny: Database) -> None:
    changed = {
        day: sum(len(tiny.rows("EXEC rpt.PriceTags %s, %s", store, f"2026-12-{day}")) for store in ("S001", "S002"))
        for day in (20, 21, 22)
    }
    assert changed[21] > 5
    assert (changed[20], changed[22]) == (0, 0)


def test_the_sale_before_new_year_takes_no_other_discount(tiny: Database) -> None:
    without, with_card = (
        {
            row["ItemNo"]: row["Price"]
            for row in tiny.rows("EXEC rpt.PriceList N'WEB', '20261221', %s", card)
            if row["LastDay"] == dt.date(2026, 12, 31)
        }
        for card in (None, "CLUB")
    )
    assert without
    assert with_card == without


def test_the_price_lists_have_only_the_problems_that_they_should_have(tiny: Database) -> None:
    found = {row["Problem"] for row in tiny.rows("EXEC rpt.PriceProblems '20261221'")}
    assert found <= {"never taken", "below cost"}


@pytest.mark.parametrize("day", [dt.date(2026, 10, 9), dt.date(2026, 11, 30), LAST_SUNDAY])
def test_stock_on_a_date_agrees_with_the_ledgers(tiny: Database, day: dt.date) -> None:
    quantity: dict[tuple[str, str], Decimal] = {}
    cost: dict[tuple[str, str], Decimal] = {}
    for _, posted, _, location, item, moved, _, value, _ in ledger(tiny):
        assert isinstance(posted, dt.datetime)
        if posted.date() <= day:
            key = (str(location), str(item))
            quantity[key] = quantity.get(key, Decimal(0)) + Decimal(str(moved))
            cost[key] = cost.get(key, Decimal(0)) + Decimal(str(value))
    reported = tiny.rows("EXEC rpt.StockOnDate @OnDate = %s", day.isoformat())
    assert {(row["LocationCode"], row["ItemNo"]): row["Quantity"] for row in reported} == {
        key: left for key, left in quantity.items() if left
    }
    assert sum(row["CostAmount"] for row in reported) == sum(cost.values())


def ledger_report(db: Database, on: str) -> dict[str, dict[str, Decimal]]:
    """What explains the difference between stock and general ledger, by account, without the zeros."""
    names = ("NotPosted", "OtherDay", "OtherAccount", "PostedDirectly", "Broken")
    rows = db.rows("EXEC rpt.StockAgainstLedger %s", on)
    assert all(row["Difference"] == sum(row[name] for name in names) for row in rows)
    return {row["AccountNo"]: {name: row[name] for name in names if row[name]} for row in rows}


def cost_moved(db: Database, first: str, last: str, places: str) -> Decimal:
    amount = db.value(
        "SELECT SUM([Cost Amount (Actual)]) FROM nav.[Value Entry]"
        f" WHERE [Posting Date] BETWEEN %s AND %s AND [Location Code] {places}",
        first,
        last,
    )
    assert isinstance(amount, Decimal)
    return amount


def test_the_general_ledger_differs_from_the_stock_where_something_went_wrong(tiny: Database) -> None:
    on_the_wrong_account = cost_moved(tiny, "20260928", "20261025", "= 'S003'")
    assert ledger_report(tiny, "20261129") == {
        "281": {"OtherAccount": -on_the_wrong_account},
        "282": {"OtherAccount": on_the_wrong_account},
        "287": {},
    }
    assert ledger_report(tiny, "20261130") == {
        "281": {"OtherAccount": -on_the_wrong_account},
        "282": {
            "OtherAccount": on_the_wrong_account,
            "OtherDay": cost_moved(tiny, "20261130", "20261130", "LIKE 'S%'"),
            "PostedDirectly": 8640,
        },
        "287": {"OtherDay": cost_moved(tiny, "20261130", "20261130", "= 'TRANSIT'")},
    }
    assert ledger_report(tiny, "20261220") == {
        "281": {"OtherAccount": -on_the_wrong_account},
        "282": {
            "OtherAccount": on_the_wrong_account,
            "PostedDirectly": 8640,
            "NotPosted": cost_moved(tiny, "20261220", "20261220", "LIKE 'S%'"),
        },
        "287": {},
    }


def test_after_the_batch_job_nothing_waits(tiny: Database) -> None:
    before = ledger_report(tiny, "20261220")
    tiny.run("BEGIN TRANSACTION")
    try:
        tiny.run("EXEC sim.PostInventoryCost")
        after = ledger_report(tiny, "20261220")
        assert tiny.rows("EXEC ops.CheckLedgers") == []
    finally:
        tiny.run("ROLLBACK")
    assert before["282"].pop("NotPosted")
    assert after == before


@pytest.mark.parametrize("on", [dt.date(2026, 11, 15), LAST_SUNDAY])
def test_the_age_reports_have_all_the_stock_there_is(tiny: Database, on: dt.date) -> None:
    value: dict[str, Decimal] = {}
    for row in tiny.rows("EXEC rpt.StockOnDate %s", on):
        value[row["LocationCode"]] = value.get(row["LocationCode"], Decimal(0)) + row["CostAmount"]
    aged = tiny.rows("EXEC rpt.AgedStock %s", on)
    assert {row["Code"]: row["CostAmount"] for row in aged if row["GroupedBy"] == "store"} == value
    assert sum(row["CostAmount"] for row in aged if row["GroupedBy"] == "category") == sum(value.values())
    parts = ("UpTo30Days", "UpTo90Days", "UpTo180Days", "UpTo365Days", "Older")
    assert all(sum(row[part] for part in parts) == row["CostAmount"] for row in aged)
    # The first goods came five days before the first Monday.
    oldest = max(row["Days"] for row in tiny.rows("EXEC rpt.OldestStock %s, @OlderThan = 30", on))
    assert oldest <= (on - dt.date(2026, 9, 23)).days


def test_margin_and_classes_have_all_the_sales_there_are(tiny: Database) -> None:
    [sold] = tiny.rows(
        "SELECT SUM([Sales Amount (Actual)]) AS sales, SUM([Sales Amount (Actual)] + [Cost Amount (Actual)]) AS margin"
        " FROM nav.[Value Entry]"
        " WHERE [Item Ledger Entry Type] = 1 AND [Posting Date] BETWEEN '20261026' AND '20261220'"
    )
    for by in ("category", "store", "item"):
        rows = tiny.rows("EXEC rpt.MarginChange '20261026', '20261220', @By = %s", by)
        assert sum(row["SalesNow"] for row in rows) == sold["sales"]
        assert sum(row["MarginNow"] for row in rows) == sold["margin"]
    classes = tiny.rows("EXEC rpt.AbcXyz '20261220', @Weeks = 8")
    assert sum(row["SalesAmount"] for row in classes) == sold["sales"]
    assert {row["Abc"] for row in classes} >= {"A", "B", "C"}


def test_collected_web_orders_leave_the_books_in_order(db: Database) -> None:
    """From the shop's pages to Navision's ledger: what was ordered is gone, and nothing else."""
    db.run("EXEC sim.LoadCompany @ScaleName = 'tiny'")
    db.run("EXEC web.RefreshOffers")
    offered = db.rows("EXEC web.ListStock")
    before = {(row["LocationCode"], row["ItemNo"]): row["AvailableQty"] for row in offered}
    ordered: dict[tuple[str, str], int] = {}
    for number, (place, item) in enumerate([*sorted(before)[::5]] * 2):
        line = {"itemNo": item, "quantity": min(before[place, item] // 2, 9)}
        if not line["quantity"]:
            continue
        order = {"orderNo": f"W-{number}", "customerNo": "WEB", "discountGroup": "CLUB", "locationCode": place}
        [quote] = db.rows("EXEC web.QuoteOrder %s", json.dumps(order | {"lines": [line]}))
        paid = line | {"amount": float(quote["LineAmount"])}
        [placed] = db.rows("EXEC web.PlaceOrder %s", json.dumps(order | {"lines": [paid]}))
        assert placed["Status"] == "Open"
        ordered[place, item] = ordered.get((place, item), 0) + placed["Quantity"]
    assert len(ordered) > 5
    [message] = db.messages("EXEC sim.CollectWebOrders")
    assert message.endswith(f"collected, {sum(ordered.values())} pieces")
    assert db.rows("EXEC ops.CheckLedgers") == []
    db.run("EXEC web.SettleOrders")
    db.run("EXEC web.RefreshOffers")
    assert db.rows("SELECT DISTINCT Status FROM web.WebOrder") == [{"Status": "Done"}]
    after = {(row["LocationCode"], row["ItemNo"]): row["AvailableQty"] for row in db.rows("EXEC web.ListStock")}
    assert after == {key: quantity - ordered.get(key, 0) for key, quantity in before.items()}
    # Every one of them paid less than the store's list says, thanks to the card or to the web shop's own prices.
    paid_less = db.rows("EXEC rpt.SalesOffPriceList '20261221', '20991231'")
    assert all(row["Difference"] < 0 for row in paid_less)


def test_the_same_seed_gives_the_same_company(db: Database) -> None:
    ledgers = []
    for seed in (7, 7, 8):
        db.clear()
        db.run("EXEC sim.LoadCompany @ScaleName = 'tiny', @Seed = %s", seed)
        ledgers.append(ledger(db))
    assert ledgers[0] == ledgers[1]
    assert ledgers[0] != ledgers[2]


@pytest.mark.parametrize(
    ("price", "sales", "discount"),
    [(1209, "856.38", "151.13"), (1239, "877.63", "154.88"), (19299, "13670.13", "2412.38")],
)
def test_half_a_kopeck_goes_up(db: Database, price: int, sales: str, discount: str) -> None:
    # At 15% off these prices end in exactly half a kopeck, and arithmetic in float loses it. The discount
    # comes in as a float, the way the simulation draws it.
    [row] = db.rows("SELECT * FROM sim.SaleAmounts(1, %s, CAST(0.15 AS float))", price)
    assert (row["SalesAmount"], row["DiscountAmount"]) == (Decimal(sales), Decimal(discount))


@pytest.mark.parametrize("mean", [0.05, 0.5, 1.0, 1.9, 2.1, 8.0])
def test_units_average_to_their_mean(db: Database, mean: float) -> None:
    [row] = db.rows(
        "SELECT AVG(CAST(a.Units AS float)) AS average, VAR(CAST(a.Units AS float)) AS variance FROM util.Number AS n"
        " CROSS APPLY sim.Uniform(1, 'test', CAST(n.N AS nvarchar(10))) AS u"
        " CROSS APPLY sim.Units(%s, u.U) AS a",
        mean,
    )
    # A Poisson distribution's variance is its mean.
    assert row["average"] == pytest.approx(mean, rel=0.1)
    assert row["variance"] == pytest.approx(mean, rel=0.15)


def test_a_loaded_database_is_not_loaded_again(company: object, db: Database) -> None:
    db.run(
        "INSERT INTO sim.LoadedCompany (ScaleName, Seed, FirstMonday, LastDate)"
        " VALUES ('tiny', 1, '20260928', '20261220')"
    )
    with pytest.raises(pymssql.Error, match="already holds a company"):
        db.run("EXEC sim.LoadCompany @ScaleName = 'tiny'")


@pytest.mark.parametrize(
    ("arguments", "message"),
    [
        ("@ScaleName = 'huge'", "Unknown scale"),
        ("@ScaleName = 'tiny', @LastSunday = '20261221'", "has to be a Sunday"),
    ],
)
def test_a_load_that_makes_no_sense_is_refused(db: Database, arguments: str, message: str) -> None:
    with pytest.raises(pymssql.Error, match=message):
        db.run(f"EXEC sim.LoadCompany {arguments}")
    assert db.value("SELECT COUNT(*) FROM sim.LoadedCompany") == 0


def test_a_company_from_before_the_general_ledger_gets_the_same_one(db: Database) -> None:
    """Versions up to 0.5 had none, and called every cost posted. The work is interrupted once and goes on."""

    def books() -> list[list[Row]]:
        return [
            db.rows(
                "SELECT [G_L Account No_], [Posting Date], [Global Dimension 1 Code], [Description], [User ID],"
                " SUM([Amount]) AS total, COUNT(*) AS entries FROM nav.[G_L Entry]"
                " GROUP BY [G_L Account No_], [Posting Date], [Global Dimension 1 Code], [Description], [User ID]"
                " ORDER BY 1, 2, 3, 4, 5"
            ),
            db.rows("SELECT [Value Entry No_] FROM nav.[Post Value Entry to G_L] ORDER BY 1"),
            db.rows("SELECT [Entry No_], [Cost Posted to G_L] FROM nav.[Value Entry] ORDER BY 1"),
            db.rows("SELECT [Location Code], [Inventory Account] FROM nav.[Inventory Posting Setup] ORDER BY 1"),
        ]

    db.run("EXEC sim.LoadCompany @ScaleName = 'tiny'")
    before = books()
    assert db.messages("EXEC sim.PostCostOfThePast") == []
    for table in (
        "G_L - Item Ledger Relation",
        "G_L Entry",
        "Post Value Entry to G_L",
        "Inventory Posting Setup",
        "General Posting Setup",
        "G_L Account",
    ):
        db.run(f"DELETE FROM nav.[{table}]")
    db.run("UPDATE nav.[Value Entry] SET [Cost Posted to G_L] = [Cost Amount (Actual)]")
    db.run("UPDATE sim.LoadedCompany SET WeeksInLedger = 0, FinishedAt = NULL")
    assert db.messages("EXEC sim.PostCostOfThePast") == []  # not while a company is being loaded
    db.run("UPDATE sim.LoadedCompany SET FinishedAt = SYSUTCDATETIME()")

    ledger = "dbo.[Lab Retail$G_L Entry]"
    db.run(f"ALTER TABLE {ledger} ADD CONSTRAINT Interruption CHECK ([Posting Date] < '20261111')")
    try:
        with pytest.raises(pymssql.Error, match="Interruption"):
            db.run("EXEC sim.PostCostOfThePast")
    finally:
        db.run(f"ALTER TABLE {ledger} DROP CONSTRAINT Interruption")
    assert db.value("SELECT WeeksInLedger FROM sim.LoadedCompany") == 6
    assert db.messages("EXEC sim.PostCostOfThePast") == [
        "general ledger: week 8 of 12",
        "general ledger: week 12 of 12",
    ]
    assert books() == before
    assert db.rows("EXEC ops.CheckLedgers") == []


def test_a_company_from_before_the_tills_gets_its_tax_data(db: Database) -> None:
    db.run("EXEC sim.LoadCompany @ScaleName = 'tiny'")
    query = "SELECT [No_], [Tariff No_], [Country_Region of Origin Code] FROM nav.[Item] ORDER BY [No_]"
    items = db.rows(query)
    assert all(len(item["Tariff No_"]) == 10 and item["Country_Region of Origin Code"] for item in items)
    db.run("UPDATE nav.[Item] SET [Tariff No_] = '', [Country_Region of Origin Code] = ''")
    db.run("DELETE FROM nav.[Company Information]")
    db.run("DELETE FROM vat.Signer")
    for _ in range(2):
        db.run("EXEC sim.AddTaxData")
    assert db.rows(query) == items
    assert (
        db.value("SELECT COUNT(*) FROM nav.[Company Information]") == db.value("SELECT COUNT(*) FROM vat.Signer") == 1
    )
