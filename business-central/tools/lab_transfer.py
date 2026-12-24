"""What `make transfer` runs: send_proposals.py, and what the lab needs around it.

Business Central has a demo company here. It has to be given the stores and items that the proposals are about, and its
orders have to be copied into the tables that SQL Server reads. A real company has one database for all of that.
"""

from __future__ import annotations

import json
import os
import urllib.parse

from business_central import BusinessCentral, Document
from send_proposals import Proposals, connect, run, send_all


class LabProposals(Proposals):
    def record_orders(self, proposal: int, lines: list[Document]) -> None:
        """Copies the orders in the same transaction. Otherwise a program that is stopped in between would leave a
        proposal that counts as ordered, with nothing on its way."""
        self.execute(
            """
            DECLARE @ProposalId int = %d, @Orders nvarchar(max) = %s;
            BEGIN TRANSACTION;
            EXEC repl.RecordTransferOrders @ProposalId, @Orders;
            EXEC sim.CopyTransferOrders @ProposalId;
            COMMIT TRANSACTION;
            """,
            proposal,
            json.dumps(lines),
        )

    def load_master_data(self, bc: BusinessCentral, proposal: int) -> None:
        """Gives the demo company the stores, routes and items of a proposal."""
        [[master_data]] = self.execute("EXEC sim.ExportMasterData %d", proposal)
        company = urllib.parse.quote(bc.company)
        address = f"{os.environ['BC_ODATA']}/LabMasterData_Load?company={company}"
        bc.request("POST", address, {"masterData": master_data})


def main() -> int:
    proposals, bc = LabProposals(connect("sa")), BusinessCentral.from_environment()
    for proposal in proposals.released():
        proposals.load_master_data(bc, proposal)
    return send_all(proposals, bc)


if __name__ == "__main__":
    run(main)
