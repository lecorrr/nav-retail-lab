-- What happens to a proposal after the draft: a planner releases it, Navision creates the transfer orders, and their
-- numbers come back.

-- Both are null for a draft, and for a proposal that was cancelled as one.
ALTER TABLE repl.Proposal ADD ReleasedAt datetime2(0) NULL, ReleasedBy nvarchar(128) NULL;
-- Null until the order exists, and for good in lines that the warehouse had nothing for.
ALTER TABLE repl.ProposalLine ADD TransferOrderNo nvarchar(20) NULL;
GO

ALTER TABLE repl.ProposalLine ADD CONSTRAINT CK_ProposalLine_TransferOrderNo
CHECK (TransferOrderNo IS NULL OR (TransferOrderNo <> N'' AND AllocatedQty > 0));

ALTER TABLE repl.Proposal DROP CONSTRAINT CK_Proposal_Status;
ALTER TABLE repl.Proposal ADD CONSTRAINT CK_Proposal_Status
CHECK (Status IN ('Draft', 'Released', 'Ordered', 'Cancelled'));
ALTER TABLE repl.Proposal ADD CONSTRAINT CK_Proposal_Released
CHECK
(
    (ReleasedAt IS NULL AND ReleasedBy IS NULL AND Status IN ('Draft', 'Cancelled'))
    OR (ReleasedAt IS NOT NULL AND ReleasedBy IS NOT NULL AND Status <> 'Draft')
);
GO
