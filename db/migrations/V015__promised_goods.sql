-- What a store has promised to others is no longer there for its customers, so the need is worked out without it.
ALTER TABLE repl.ProposalLine ADD PromisedQty decimal(19, 5) NOT NULL
CONSTRAINT DF_ProposalLine_PromisedQty DEFAULT (0);
GO
ALTER TABLE repl.ProposalLine ADD CONSTRAINT CK_ProposalLine_PromisedQty CHECK (PromisedQty >= 0);

-- For what is promised of one item, among the lines of all proposals.
CREATE NONCLUSTERED INDEX IX_ProposalLine_ItemNo ON repl.ProposalLine (ItemNo, VariantCode)
INCLUDE (SourceCode, AllocatedQty);
GO
