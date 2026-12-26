"""The accountant's connection to the database: it may make tax invoices and exchange data with BAS, and no more."""

from __future__ import annotations

import os
from types import TracebackType
from typing import Any, Self

import pymssql

type Row = dict[str, Any]


class Accountant:
    def __init__(self) -> None:
        self.connection = pymssql.connect(
            server=os.environ.get("NAVLAB_HOST", "127.0.0.1"),
            port=os.environ.get("NAVLAB_PORT", "14330"),
            user="nav_accountant",
            password=os.environ["NAV_ACCOUNTANT_PASSWORD"],
            database=os.environ.get("NAVLAB_DATABASE", "nav_lab"),
            autocommit=True,
            login_timeout=10,
            timeout=1800,
        )

    def ask(self, statement: str, *values: Any) -> list[list[Row]]:
        """Every table that a statement returns."""
        with self.connection.cursor(as_dict=True) as cursor:
            cursor.execute(statement, values)
            tables = [list(cursor.fetchall())] if cursor.description else []
            while cursor.nextset():
                if cursor.description:
                    tables.append(list(cursor.fetchall()))
            return tables

    def __enter__(self) -> Self:
        return self

    def __exit__(
        self, kind: type[BaseException] | None, error: BaseException | None, trace: TracebackType | None
    ) -> None:
        self.connection.close()
