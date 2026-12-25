"""Orders from the web shop: what is promised, to whom, and until when."""

from __future__ import annotations

import datetime as dt
import json
import threading
import time
from collections.abc import Callable, Iterator
from typing import Any

import pymssql
import pytest
from conftest import AS_OF, COMPANY_DB, Company, Database, Propose, Row, Value, at_once
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st

DAY = dt.timedelta(days=1)


class Shop:
    """The web shop. It sells item 1001 for 100 and item 1002 for 50."""

    def __init__(self, db: Database, company: Company) -> None:
        self.db = db
        self.company = company

    def message(
        self, no: str, *, item: str = "1001", quantity: int = 1, place: str = "S001", **fields: object
    ) -> dict[str, object]:
        """An order for one item, as the shop sends it."""
        line = {"itemNo": item, "quantity": quantity, "amount": quantity * {"1001": 100, "1002": 50}[item]}
        return {"orderNo": no, "customerNo": "WEB", "locationCode": place, "lines": [line], **fields}

    def send(self, message: object, procedure: str = "PlaceOrder") -> list[Row]:
        return self.db.rows(f"EXEC web.{procedure} %s", json.dumps(message))

    def place(self, no: str, quantity: int = 1, **fields: Any) -> str:
        """Places an order for one item and returns its status."""
        [row] = self.send(self.message(no, quantity=quantity, **fields))
        return str(row["Status"])

    def free(self, item: str = "1001", place: str = "S001") -> int:
        """How many pieces the next customer can have."""
        [row] = self.send(self.message("", item=item, place=place), "QuoteOrder")
        return int(row["AvailableQty"])

    def status(self, no: str) -> str:
        return str(self.db.rows("EXEC web.GetOrder %s", no)[0]["Status"])

    def settle(self) -> None:
        self.db.run("EXEC web.SettleOrders")

    def expire(self, no: str) -> None:
        """The last day of the order was yesterday."""
        self.db.run("UPDATE web.WebOrder SET LastDay = DATEADD(DAY, -1, %s) WHERE OrderNo = %s", today(self.db), no)


def today(db: Database) -> dt.date:
    day: dt.date = db.value("SELECT CAST(Moment AS date) FROM util.LocalTime(SYSUTCDATETIME())")
    return day


@pytest.fixture
def shop(company: Company, db: Database) -> Shop:
    """S001 has ten of the first item and three of the second, and the warehouse twenty of the first."""
    db.run("UPDATE nav.[Item] SET [Unit Price] = 100")
    company.location("S001")
    company.item("1002", price=50)
    company.customer("WEB", price_group="WEB")
    db.run(
        "INSERT INTO web.ServingLocation (LocationCode, TakesOrders, KeepBackQty, KeepDays)"
        " VALUES (N'S001', 1, 0, 3), (N'CENTRAL', 1, 0, 7)"
    )
    company.post("S001", 10, AS_OF)
    company.post("S001", 3, AS_OF, item="1002")
    company.post("CENTRAL", 20, AS_OF)
    return Shop(db, company)


# Placing an order


def test_an_order_reserves_its_goods(shop: Shop, db: Database) -> None:
    [row] = shop.send(shop.message("W-1", quantity=4))
    assert row == {
        "OrderNo": "W-1",
        "Status": "Open",
        "LastDay": today(db) + 3 * DAY,
        "ItemNo": "1001",
        "VariantCode": "",
        "Quantity": 4,
        "PostedQty": 0,
        "UnitPrice": 100,
        "LineDiscountPercent": 0,
        "LineAmount": 400,
        "AvailableQty": None,
        "Outcome": "ok",
    }
    assert shop.free() == 6
    assert shop.free("1002") == 3
    assert shop.free(place="CENTRAL") == 20


def test_a_quote_reserves_nothing_and_needs_no_amounts(shop: Shop) -> None:
    lines = [{"itemNo": "1001", "quantity": 4}, {"itemNo": "1002", "quantity": 4, "amount": 200}]
    for _ in range(2):
        quoted = shop.send(shop.message("", lines=lines), "QuoteOrder")
        assert [(row["Status"], row["LineAmount"], row["AvailableQty"], row["Outcome"]) for row in quoted] == [
            ("Quote", 400, 10, "ok"),
            ("Quote", 200, 3, "not enough"),
        ]


def test_what_is_not_there_is_not_promised(shop: Shop, db: Database) -> None:
    assert shop.place("W-1", 7) == "Open"
    [row] = shop.send(shop.message("W-2", quantity=4))
    assert (row["Status"], row["Outcome"], row["AvailableQty"], row["LastDay"]) == ("Refused", "not enough", 3, None)
    assert shop.place("W-2", 3) == "Open"
    assert shop.free() == 0
    assert db.value("SELECT COUNT(*) FROM web.WebOrder") == 2


def test_an_order_is_taken_as_a_whole_or_not_at_all(shop: Shop, db: Database) -> None:
    lines = [
        {"itemNo": "1001", "quantity": 1, "amount": 100},
        {"itemNo": "1002", "quantity": 4, "amount": 200},
    ]
    rows = shop.send(shop.message("W-1", lines=lines))
    assert [(row["Status"], row["Outcome"]) for row in rows] == [("Refused", "ok"), ("Refused", "not enough")]
    assert db.value("SELECT COUNT(*) FROM web.WebOrder") == 0
    assert shop.free() == 10
    lines[1] = {"itemNo": "1002", "quantity": 3, "amount": 150}
    assert {row["Status"] for row in shop.send(shop.message("W-1", lines=lines))} == {"Open"}


@pytest.mark.parametrize("amount", [99, 100.01, None, "", "a hundred"])
def test_a_customer_pays_what_he_was_shown_or_is_asked_again(shop: Shop, amount: object) -> None:
    [row] = shop.send(shop.message("W-1", lines=[{"itemNo": "1001", "quantity": 1, "amount": amount}]))
    assert (row["Status"], row["Outcome"], row["LineAmount"]) == ("Refused", "price", 100)


def test_discounts_for_the_quantity_and_for_the_card_are_in_the_amount(shop: Shop, db: Database) -> None:
    shop.company.insert("Customer Discount Group", {"Code": "CLUB"})
    shop.company.discount(5, sales_type=1, sales_code="CLUB")
    shop.company.discount(10, minimum=3)
    lines = [{"itemNo": "1001", "quantity": 2, "amount": 190}]
    [row] = shop.send(shop.message("W-1", lines=lines, discountGroup="CLUB"))
    assert (row["Status"], row["UnitPrice"], row["LineDiscountPercent"], row["LineAmount"]) == ("Open", 100, 5, 190)
    [row] = shop.send(shop.message("W-2", lines=[{"itemNo": "1001", "quantity": 3, "amount": 270}]))
    assert (row["Status"], row["LineDiscountPercent"]) == ("Open", 10)


def test_prices_are_those_of_the_day_in_kyiv(shop: Shop, db: Database) -> None:
    shop.company.discount(10, first_day=today(db), last_day=today(db))
    [row] = shop.send(shop.message(""), "QuoteOrder")
    assert row["LineAmount"] == 90


@pytest.mark.parametrize(
    ("utc", "kyiv"),
    [
        ("2026-12-20T21:59:59", "2026-12-20"),
        ("2026-12-20T22:00:00", "2026-12-21"),
        ("2026-06-14T20:59:59", "2026-06-14"),
        ("2026-06-14T21:00:00", "2026-06-15"),
    ],
)
def test_the_day_begins_at_midnight_in_kyiv(db: Database, utc: str, kyiv: str) -> None:
    assert str(db.value("SELECT CAST(Moment AS date) FROM util.LocalTime(%s)", utc)) == kyiv


@pytest.mark.parametrize(
    ("line", "outcome"),
    [
        ({"itemNo": "9999"}, "unknown item"),
        ({"itemNo": None}, "unknown item"),
        ({"itemNo": "1" * 500}, "unknown item"),
        ({"itemNo": "1003"}, "not for sale"),
        ({"itemNo": "DELIVERY"}, "not for sale"),
        ({"itemNo": "1004"}, "not for sale"),  # nobody has given it a price
        ({"variantCode": "RED"}, "not enough"),
        ({"variantCode": "A" * 11}, "unknown item"),
        ({"quantity": 0}, "quantity"),
        ({"quantity": -1}, "quantity"),
        ({"quantity": 1.5}, "quantity"),
        ({"quantity": 1000}, "quantity"),
        ({"quantity": 10**12}, "quantity"),
        ({"quantity": "many"}, "quantity"),
        ({"quantity": None}, "quantity"),
    ],
)
def test_every_line_says_what_is_wrong_with_it(shop: Shop, line: dict[str, object], outcome: str) -> None:
    shop.company.item("1003", price=10, blocked=True)
    shop.company.item("1004")
    shop.company.insert("Item", {"No_": "DELIVERY", "Type": 1, "Unit Price": 60})
    good = {"itemNo": "1001", "quantity": 1, "amount": 100}
    rows = shop.send(shop.message("W-1", lines=[good | line, good | {"itemNo": "1002", "amount": 50}]))
    assert [(row["Status"], row["Outcome"]) for row in rows] == [("Refused", outcome), ("Refused", "ok")]


def test_an_item_comes_once_in_an_order(shop: Shop) -> None:
    line = {"itemNo": "1001", "quantity": 1, "amount": 100}
    rows = shop.send(shop.message("W-1", lines=[line, line | {"variantCode": ""}, line | {"itemNo": "1002"}]))
    assert [row["Outcome"] for row in rows] == ["repeated", "repeated", "price"]


@pytest.mark.parametrize("line", [1, "1001", None, [], {}])
def test_whatever_stands_where_a_line_should_be_gets_an_answer(shop: Shop, line: object) -> None:
    [row] = shop.send(shop.message("W-1", lines=[line]))
    assert (row["Status"], row["Outcome"]) == ("Refused", "unknown item")


@pytest.mark.parametrize(
    ("fields", "error"),
    [
        ({"orderNo": ""}, "needs a number"),
        ({"orderNo": None}, "needs a number"),
        ({"orderNo": "9" * 36}, "needs a number"),
        ({"customerNo": "NOBODY"}, "no such customer"),
        ({"customerNo": "WEB" + "B" * 30}, "no such customer"),
        ({"discountGroup": "FRIENDS"}, "no such discount group"),
        ({"locationCode": "S009"}, "takes no web orders"),
        ({"locationCode": None}, "takes no web orders"),
        ({"lines": []}, "1 to 100 lines"),
        ({"lines": [{}] * 101}, "1 to 100 lines"),
        ({"lines": None}, "array of lines"),
        ({"lines": {"itemNo": "1001"}}, "array of lines"),
        ({"lines": "1001"}, "array of lines"),
    ],
)
def test_an_order_that_makes_no_sense_is_refused(shop: Shop, fields: dict[str, object], error: str) -> None:
    with pytest.raises(pymssql.Error, match=error):
        shop.send(shop.message("W-1") | fields)


@pytest.mark.parametrize("text", [None, "", "W-1", "[1]", '{"lines": [1]'])
def test_an_order_has_to_be_a_json_object(shop: Shop, db: Database, text: str | None) -> None:
    with pytest.raises(pymssql.Error, match="has to be a JSON object"):
        db.run("EXEC web.PlaceOrder %s", text)


def test_a_store_can_stop_taking_orders_and_keeps_those_it_has(shop: Shop, db: Database) -> None:
    shop.place("W-1")
    db.run("UPDATE web.ServingLocation SET TakesOrders = 0 WHERE LocationCode = N'S001'")
    for procedure in ("QuoteOrder", "PlaceOrder"):
        with pytest.raises(pymssql.Error, match="takes no web orders"):
            shop.send(shop.message("W-2"), procedure)
    assert shop.status("W-1") == "Open"
    assert [row["LocationCode"] for row in db.rows("EXEC web.ListLocations")] == ["CENTRAL"]


# Goods that somebody else has


def test_a_store_keeps_some_pieces_back(shop: Shop, db: Database) -> None:
    db.run("UPDATE web.ServingLocation SET KeepBackQty = 2 WHERE LocationCode = N'S001'")
    assert (shop.free(), shop.free("1002")) == (8, 1)
    db.run("UPDATE web.ServingLocation SET KeepBackQty = 5 WHERE LocationCode = N'S001'")
    assert (shop.free(), shop.free("1002")) == (5, 0)


def test_goods_on_a_transfer_order_belong_to_the_store_that_gets_them(shop: Shop) -> None:
    shop.company.transfer_line("S002", outstanding=15, in_transit=3)
    assert shop.free(place="CENTRAL") == 5


def test_goods_on_the_road_are_not_promised_a_second_time(shop: Shop, db: Database) -> None:
    shop.company.transfer_line("S002", outstanding=6, in_transit=4)
    shop.company.transfer_line("S002", outstanding=4, derived_from=10000)
    assert db.rows("SELECT LocationCode, Quantity FROM stock.Promised") == [{"LocationCode": "CENTRAL", "Quantity": 6}]


def test_goods_of_a_released_proposal_belong_to_the_stores(shop: Shop, db: Database, propose: Propose) -> None:
    shop.company.store("S002", sold=56, left=0)
    propose()
    assert shop.free(place="CENTRAL") == 20  # a draft promises nothing
    db.run("EXEC repl.ReleaseProposal")
    assert shop.free(place="CENTRAL") == 7
    assert shop.place("W-1", 8, place="CENTRAL") == "Refused"


# The same order again


def test_an_order_sent_twice_is_placed_once(shop: Shop, db: Database) -> None:
    message = shop.message("W-1", quantity=4)
    assert shop.send(message) == shop.send(message)
    assert shop.free() == 6
    assert db.value("SELECT COUNT(*) FROM web.WebOrder") == 1


def test_it_gets_its_answer_even_if_the_goods_are_dearer_or_gone_by_now(shop: Shop) -> None:
    message = shop.message("W-1", quantity=10)
    first = shop.send(message)
    shop.company.price(120)
    shop.company.post("S001", -10, AS_OF)
    assert shop.send(message) == first


def test_it_gets_its_answer_even_if_the_store_has_stopped_taking_orders(shop: Shop, db: Database) -> None:
    message = shop.message("W-1")
    first = shop.send(message)
    db.run("UPDATE web.ServingLocation SET TakesOrders = 0 WHERE LocationCode = N'S001'")
    assert shop.send(message) == first


@pytest.mark.parametrize(
    "difference",
    [
        {"locationCode": "CENTRAL"},
        {"discountGroup": "CLUB"},
        {"lines": [{"itemNo": "1001", "quantity": 2, "amount": 200}]},
        {"lines": [{"itemNo": "1001", "quantity": 1, "amount": 100}, {"itemNo": "1002", "quantity": 1, "amount": 50}]},
        {"lines": [{"itemNo": "1002", "quantity": 1, "amount": 50}]},
        {"lines": [{"itemNo": "1001", "quantity": 1, "amount": 90}]},
    ],
)
def test_another_order_with_the_same_number_is_refused(shop: Shop, difference: dict[str, object]) -> None:
    shop.company.insert("Customer Discount Group", {"Code": "CLUB"})
    shop.place("W-1")
    with pytest.raises(pymssql.Error, match="Another order has this number"):
        shop.send(shop.message("W-1") | difference)
    assert (shop.free(), shop.free("1002"), shop.free(place="CENTRAL")) == (9, 3, 20)


def test_navision_keeps_numbers_in_capitals_and_so_does_this(shop: Shop, db: Database) -> None:
    shop.place(" w-1 ")
    assert db.value("SELECT OrderNo FROM web.WebOrder") == "W-1"
    assert shop.status("w-1") == "Open"
    db.run("EXEC web.CancelOrder N'w-1'")
    assert shop.status("W-1") == "Cancelled"


# The end of an order


def test_a_cancelled_order_gives_its_goods_back(shop: Shop, db: Database) -> None:
    shop.place("W-1", 4)
    for reason in ("changed his mind", "again"):
        db.run("EXEC web.CancelOrder N'W-1', %s", reason)
    assert (shop.status("W-1"), shop.free()) == ("Cancelled", 10)
    assert db.value("SELECT Reason FROM web.WebOrder") == "changed his mind"
    # Sending it again does not bring it back.
    assert shop.place("W-1", 4) == "Cancelled"
    assert shop.free() == 10


def test_after_the_last_day_the_goods_are_free_without_anybody_doing_anything(shop: Shop, db: Database) -> None:
    shop.place("W-1", 4)
    db.run("UPDATE web.WebOrder SET LastDay = %s", today(db))
    shop.settle()
    assert (shop.status("W-1"), shop.free()) == ("Open", 6)
    shop.expire("W-1")
    assert shop.free() == 10
    assert shop.status("W-1") == "Open"
    shop.settle()
    assert (shop.status("W-1"), shop.free()) == ("Expired", 10)
    db.run("EXEC web.CancelOrder N'W-1'")
    assert shop.status("W-1") == "Expired"


def test_an_order_is_done_when_the_ledger_has_its_sale(shop: Shop, db: Database) -> None:
    shop.place("W-1", 4)
    shop.place("W-2", 1)
    shop.company.post("S001", -4, AS_OF, order="W-1")
    # Until the job has run, the goods count as sold and as reserved.
    assert shop.free() == 1
    shop.settle()
    assert (shop.status("W-1"), shop.status("W-2"), shop.free()) == ("Done", "Open", 5)
    with pytest.raises(pymssql.Error, match="has the goods already"):
        db.run("EXEC web.CancelOrder N'W-1'")


def test_what_was_not_collected_stays_reserved(shop: Shop, db: Database) -> None:
    lines = [{"itemNo": "1001", "quantity": 4, "amount": 400}, {"itemNo": "1002", "quantity": 2, "amount": 100}]
    shop.send(shop.message("W-1", lines=lines))
    shop.company.post("S001", -4, AS_OF, order="W-1")
    shop.company.post("S001", -1, AS_OF, item="1002", order="W-1")
    shop.settle()
    assert (shop.status("W-1"), shop.free(), shop.free("1002")) == ("Open", 6, 1)
    posted = {row["ItemNo"]: row["PostedQty"] for row in db.rows("EXEC web.GetOrder N'W-1'")}
    assert posted == {"1001": 4, "1002": 1}
    shop.expire("W-1")
    shop.settle()
    assert (shop.status("W-1"), shop.free("1002")) == ("Expired", 2)


def test_more_or_less_than_was_ordered(shop: Shop) -> None:
    shop.place("W-1", 2)
    shop.company.post("S001", -5, AS_OF, order="W-1")
    shop.company.post("S001", 4, AS_OF, entry_type=1, order="W-1")  # four of them come back at once
    shop.settle()
    assert (shop.status("W-1"), shop.free()) == ("Open", 8)
    shop.company.post("S001", -3, AS_OF, order="W-1")
    shop.settle()
    assert (shop.status("W-1"), shop.free()) == ("Done", 6)


def test_a_return_with_the_wrong_number_does_no_harm(shop: Shop) -> None:
    """The order is new, and more has come back for it than went out."""
    shop.place("W-1", 2)
    shop.company.post("S001", 1, AS_OF, entry_type=1, order="W-1")
    shop.settle()
    assert (shop.status("W-1"), shop.free()) == ("Open", 9)


def test_other_entries_do_not_end_an_order(shop: Shop) -> None:
    shop.place("W-0")
    shop.company.post("S001", -2, AS_OF, order="W-1")  # an old one: the shop has begun its numbers anew
    shop.place("W-1", 2)
    shop.company.post("S001", -2, AS_OF)  # nobody told the till about the order
    shop.company.post("S001", -2, AS_OF, order="W-11")
    shop.company.post("S001", -2, AS_OF, entry_type=4, order="W-1")  # a transfer
    shop.settle()
    assert shop.status("W-1") == "Open"


def test_an_unknown_order_is_unknown(shop: Shop, db: Database) -> None:
    for question in ("web.GetOrder N'W-9'", "web.CancelOrder N'W-9'"):
        with pytest.raises(pymssql.Error, match="no such order"):
            db.run(f"EXEC {question}")


# Many customers at once


def test_the_last_pieces_are_promised_once(shop: Shop, db: Database) -> None:
    def customer(number: int) -> Callable[[Database], None]:
        def orders(connection: Database) -> None:
            for attempt in range(5):
                Shop(connection, shop.company).place(f"W-{number}-{attempt}")

        return orders

    assert at_once([customer(number) for number in range(16)]) == []
    assert db.value("SELECT COUNT(*) FROM web.WebOrder") == 10
    assert shop.free() == 0


def test_one_order_from_many_connections_is_placed_once(shop: Shop, db: Database) -> None:
    message = shop.message("W-1", quantity=3)
    answers: list[list[Row]] = []

    def sends(connection: Database) -> None:
        answers.extend(Shop(connection, shop.company).send(message) for _ in range(5))

    assert at_once([sends] * 8) == []
    assert db.value("SELECT COUNT(*) FROM web.WebOrder") == 1
    assert len(answers) == 40
    assert all(answer == answers[0] for answer in answers)
    assert shop.free() == 7


def test_orders_for_the_same_goods_in_another_order_do_not_wait_for_each_other(shop: Shop, db: Database) -> None:
    shop.company.post("S001", 1000, AS_OF)
    shop.company.post("S001", 1000, AS_OF, item="1002")
    lines = [{"itemNo": "1001", "quantity": 1, "amount": 100}, {"itemNo": "1002", "quantity": 1, "amount": 50}]

    def customer(number: int) -> Callable[[Database], None]:
        def orders(connection: Database) -> None:
            for attempt in range(10):
                turned = lines[:: 1 if number % 2 else -1]
                Shop(connection, shop.company).send(shop.message(f"W-{number}-{attempt}", lines=turned))

        return orders

    assert at_once([customer(number) for number in range(12)]) == []
    assert db.value("SELECT COUNT(*) FROM web.WebOrder") == 120


def test_two_orders_with_one_number_at_the_same_moment(shop: Shop, second_connection: Database) -> None:
    """They have no item in common, so the locks on the items let both through."""
    other = Shop(second_connection, shop.company)
    second_connection.run("BEGIN TRANSACTION")
    other.place("W-1", item="1002")
    failures: list[Exception] = []

    def place() -> None:
        try:
            shop.place("W-1")
        except pymssql.Error as failure:
            failures.append(failure)

    thread = threading.Thread(target=place)
    thread.start()
    time.sleep(0.5)
    assert thread.is_alive()
    second_connection.run("COMMIT TRANSACTION")
    thread.join()
    assert "Another order has this number" in str(failures)
    assert shop.free() == 10


def test_a_long_order_waits_for_no_order_with_other_goods(
    shop: Shop, db: Database, second_connection: Database
) -> None:
    """For a hundred lines SQL Server would rather read all orders than look one up, and that one is not done yet."""
    items = [f"2{number:03}" for number in range(100)]
    for item in items:
        shop.company.item(item, price=10)
        shop.company.post("S001", 1, AS_OF, item=item)
    second_connection.run("BEGIN TRANSACTION")
    Shop(second_connection, shop.company).place("W-1")
    db.run("SET LOCK_TIMEOUT 3000")
    lines = [{"itemNo": item, "quantity": 1, "amount": 10} for item in items]
    assert {row["Status"] for row in shop.send(shop.message("W-2", lines=lines))} == {"Open"}
    second_connection.run("ROLLBACK TRANSACTION")


def test_whoever_loses_a_deadlock_is_told_to_send_the_order_again(
    shop: Shop, db: Database, second_connection: Database
) -> None:
    """Somebody holds all order lines and then wants the order that is waiting for them."""
    second_connection.run("SET DEADLOCK_PRIORITY HIGH")
    second_connection.run("BEGIN TRANSACTION")
    second_connection.run("SELECT 1 AS x FROM web.WebOrderLine WITH (TABLOCKX)")
    failures: list[str] = []

    def place() -> None:
        try:
            shop.place("W-1")
        except pymssql.Error as failure:
            failures.append(str(failure))

    thread = threading.Thread(target=place)
    thread.start()
    time.sleep(0.5)
    second_connection.run("SELECT 1 AS x FROM web.WebOrder WITH (TABLOCKX)")
    second_connection.run("ROLLBACK TRANSACTION")
    thread.join()
    assert "Send the order again" in failures[0]
    assert shop.place("W-1") == "Open"


# Proposals and web orders want the same goods


def test_a_release_waits_for_orders_under_way_and_then_sees_that_the_goods_are_gone(
    shop: Shop, db: Database, second_connection: Database, propose: Propose
) -> None:
    shop.company.store("S002", sold=56, left=0)
    assert propose()["S002"]["AllocatedQty"] == 13
    customer = Shop(second_connection, shop.company)
    second_connection.run("BEGIN TRANSACTION")
    assert customer.place("W-1", 10, place="CENTRAL") == "Open"
    refusals: list[str] = []

    def release() -> None:
        try:
            db.run("EXEC repl.ReleaseProposal")
        except pymssql.Error as refusal:
            refusals.append(str(refusal))

    thread = threading.Thread(target=release)
    thread.start()
    time.sleep(0.5)
    assert thread.is_alive()
    second_connection.run("COMMIT TRANSACTION")
    thread.join()
    assert "has less to give than when this proposal was calculated" in refusals[0]
    assert "Items: 1001" in refusals[0]
    assert db.value("SELECT Status FROM repl.Proposal") == "Draft"
    assert propose()["S002"]["AllocatedQty"] == 10
    db.run("EXEC repl.ReleaseProposal")
    assert shop.free(place="CENTRAL") == 0


def test_an_order_waits_for_a_release_and_then_sees_that_the_goods_are_gone(
    shop: Shop, second_connection: Database, propose: Propose
) -> None:
    shop.company.store("S002", sold=56, left=0)
    propose()
    second_connection.run("BEGIN TRANSACTION")
    second_connection.run("EXEC repl.ReleaseProposal")
    statuses: list[str] = []
    thread = threading.Thread(target=lambda: statuses.append(shop.place("W-1", 10, place="CENTRAL")))
    thread.start()
    time.sleep(0.5)
    assert thread.is_alive()
    second_connection.run("COMMIT TRANSACTION")
    thread.join()
    assert statuses == ["Refused"]
    assert shop.free(place="CENTRAL") == 7


def test_goods_promised_to_a_web_order_are_gone_for_the_store_and_for_the_warehouse(
    shop: Shop, propose: Propose
) -> None:
    shop.company.store("S002", sold=56, left=13)
    assert "S002" not in propose()
    shop.db.run("INSERT INTO web.ServingLocation VALUES (N'S002', 1, 0, 3)")
    shop.place("W-1", 4, place="S002")
    line = propose()["S002"]
    assert (line["OnHandQty"], line["PromisedQty"], line["NeededQty"], line["AllocatedQty"]) == (13, 4, 4, 4)
    shop.place("W-2", 18, place="CENTRAL")
    assert propose()["S002"]["AllocatedQty"] == 2


def test_scarce_goods_go_first_to_the_store_whose_goods_are_promised(shop: Shop, propose: Propose) -> None:
    # Both sell one a day and have eight left, but seven of the second store's are for a web order.
    shop.company.store("S002", sold=56, left=8, pack=5)
    shop.company.store("S003", sold=56, left=8, pack=5)
    shop.db.run("INSERT INTO web.ServingLocation VALUES (N'S003', 1, 0, 3)")
    shop.place("W-1", 7, place="S003")
    shop.place("W-2", 15, place="CENTRAL")
    assert {store: line["AllocatedQty"] for store, line in propose().items()} == {"S002": 0, "S003": 5}


# Whatever happens, in whatever order


steps = st.lists(
    st.one_of(
        st.tuples(st.just("order"), st.integers(1, 6)),
        st.tuples(st.just("sell"), st.integers(1, 6)),
        st.tuples(st.just("receive"), st.integers(1, 6)),
        st.tuples(st.sampled_from(["cancel", "collect", "expire", "settle"]), st.integers(0, 20)),
    ),
    max_size=12,
)


@settings(max_examples=25, deadline=None, suppress_health_check=[HealthCheck.function_scoped_fixture])
@given(steps=steps)
def test_the_shop_never_promises_more_than_there_is(shop: Shop, db: Database, steps: list[tuple[str, int]]) -> None:
    """The same steps are kept in two dictionaries, and after every step both have to agree."""
    db.run("DELETE FROM web.WebOrderLine")
    db.run("DELETE FROM web.WebOrder")
    stock = int(db.value("SELECT [Quantity] FROM nav.[Stock] WHERE [Item No_] = N'1001' AND [Location Code] = N'S001'"))
    reserved: dict[str, int] = {}
    placed: list[tuple[str, int]] = []
    for number, (step, value) in enumerate(steps):
        free = max(0, stock - sum(reserved.values()))
        order, quantity = placed[value % len(placed)] if placed and step in ("cancel", "collect", "expire") else ("", 0)
        if step == "order":
            order = f"W-{number}"
            taken = shop.place(order, value) == "Open"
            assert taken == (value <= free)
            if taken:
                placed.append((order, value))
                reserved[order] = value
        elif step == "sell":
            shop.company.post("S001", -value, AS_OF)
            stock -= value
        elif step == "receive":
            shop.company.post("S001", value, AS_OF)
            stock += value
        elif step == "settle":
            shop.settle()
        elif order in reserved:
            if step == "cancel":
                db.run("EXEC web.CancelOrder %s", order)
            elif step == "expire":
                shop.expire(order)
            else:
                shop.company.post("S001", -quantity, AS_OF, order=order)
                shop.settle()
                stock -= quantity
            del reserved[order]
        assert shop.free() == max(0, stock - sum(reserved.values()))


# The reports


def test_a_store_sees_what_to_put_aside(shop: Shop, db: Database) -> None:
    shop.place("W-1", 4)
    shop.place("W-2", 2, item="1002")
    shop.place("W-3", 5, place="CENTRAL")
    shop.place("W-4", 1)
    shop.company.post("S001", -1, AS_OF, order="W-1")
    shop.expire("W-4")
    shop.settle()
    rows = db.rows("EXEC rpt.OpenWebOrders N'S001'")
    assert [(row["OrderNo"], row["ItemNo"], row["ItemDescription"], row["Quantity"]) for row in rows] == [
        ("W-1", "1001", "Item 1001", 3),
        ("W-2", "1002", "Item 1002", 2),
    ]
    assert rows[0]["LastDay"] == today(db) + 3 * DAY
    assert rows[0]["PlacedAt"].date() == today(db)
    assert [row["OrderNo"] for row in db.rows("EXEC rpt.OpenWebOrders")] == ["W-3", "W-1", "W-2"]


def test_when_goods_go_missing_the_first_customers_keep_theirs(shop: Shop, db: Database) -> None:
    for order, quantity in (("W-1", 3), ("W-2", 4), ("W-3", 3)):
        shop.place(order, quantity)
    assert db.rows("EXEC rpt.WebOrdersAtRisk") == []
    shop.company.post("S001", -5, AS_OF, entry_type=3)  # a stock count has found five less
    rows = db.rows("EXEC rpt.WebOrdersAtRisk")
    assert [(row["OrderNo"], row["OnHandQty"], row["Quantity"], row["MissingQty"]) for row in rows] == [
        ("W-2", 5, 4, 2),
        ("W-3", 5, 3, 3),
    ]
    assert shop.free() == 0


# Who may do what


@pytest.fixture
def web_login(shop: Shop) -> Iterator[Shop]:
    connection = Database(COMPANY_DB, "nav_webshop")
    yield Shop(connection, shop.company)
    connection.close()


def test_the_shop_works_with_orders_and_sees_no_table(web_login: Shop) -> None:
    assert web_login.place("W-1", 4) == "Open"
    assert web_login.free() == 6
    web_login.db.run("EXEC web.CancelOrder N'W-1'")
    assert web_login.status("W-1") == "Cancelled"
    forbidden: list[tuple[str, tuple[Value, ...]]] = [
        ("EXEC web.SettleOrders", ()),
        ("EXEC web.RefreshOffers", ()),
        ("EXEC rpt.OpenWebOrders", ()),
        ("SELECT * FROM web.FreeStock(N'S001', N'1001', N'')", ()),
        ("SELECT * FROM web.WebOrder", ()),
        ("SELECT * FROM stock.Promised", ()),
        ("SELECT * FROM price.BestPrice(N'1001', N'', 1, N'WEB', NULL, %s)", (AS_OF,)),
    ]
    for statement, parameters in forbidden:
        with pytest.raises(pymssql.Error, match="permission was denied"):
            web_login.db.rows(statement, *parameters)
