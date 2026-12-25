-- The number that ties a sale to a web order. Trade in the stores has none.
ALTER TABLE sim.JournalLine ADD ExternalDocumentNo nvarchar(35) NOT NULL
CONSTRAINT DF_JournalLine_ExternalDocumentNo DEFAULT (N'');
GO
