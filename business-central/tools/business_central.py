"""A client for the API of the extension in ../app."""

from __future__ import annotations

import base64
import json
import os
import urllib.error
import urllib.parse
import urllib.request
from typing import Any

type Document = dict[str, Any]

# Business Central answers a request for orders only when all of them are there.
TIMEOUT_SECONDS = 600


class ApiError(Exception):
    """Business Central was reached and answered with an error. The message is its own."""

    def __init__(self, status: int, message: str) -> None:
        super().__init__(message)
        self.status = status


class BusinessCentral:
    """One company."""

    def __init__(self, server: str, company: str, login: str, password: str) -> None:
        self.server = server
        self.company = company
        self.authorization = "Basic " + base64.b64encode(f"{login}:{password}".encode()).decode()
        self.api = ""

    @classmethod
    def from_environment(cls) -> BusinessCentral:
        return cls(
            server=os.environ["BC_API"],
            company=os.environ.get("BC_COMPANY", "CRONUS International Ltd."),
            login=os.environ.get("BC_LOGIN", "LAB"),
            password=os.environ["BC_PASSWORD"],
        )

    def get_all(self, entities: str) -> list[Document]:
        """Every entity of a list, however many pages it comes in."""
        found: list[Document] = []
        address = self.address(entities)
        while address:
            page = self.request("GET", address)
            found += page["value"]
            address = page.get("@odata.nextLink", "")
        return found

    def post(self, entity: str, document: Document | None = None) -> Document:
        return self.request("POST", self.address(entity), document or {})

    def address(self, entity: str) -> str:
        if not self.api:
            api = f"{self.server}/lecorrr/replenishment/v1.0"
            name = urllib.parse.quote("name eq '{}'".format(self.company.replace("'", "''")))
            companies = self.request("GET", f"{api}/companies?$filter={name}")["value"]
            if not companies:
                raise ApiError(404, f"There is no company {self.company}.")
            self.api = f"{api}/companies({companies[0]['id']})"
        return f"{self.api}/{entity}"

    def request(self, method: str, address: str, document: Document | None = None) -> Document:
        request = urllib.request.Request(  # noqa: S310 - the address comes from the settings
            address,
            method=method,
            data=None if document is None else json.dumps(document).encode(),
            headers={"Authorization": self.authorization, "Content-Type": "application/json"},
        )
        try:
            with urllib.request.urlopen(request, timeout=TIMEOUT_SECONDS) as response:  # noqa: S310
                body = response.read()
        except urllib.error.HTTPError as error:
            raise ApiError(error.code, message_in(error.read())) from error
        return json.loads(body) if body else {}


def message_in(body: bytes) -> str:
    try:
        # The server adds a number to its message, which helps nobody but whoever has its log.
        return str(json.loads(body)["error"]["message"]).partition("  CorrelationId:")[0]
    except (ValueError, KeyError, TypeError):  # an answer from in front of the API
        return body.decode(errors="replace")[:500]
