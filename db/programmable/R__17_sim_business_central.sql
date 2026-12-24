-- Business Central runs on a database of its own in this lab, with a demo company in it. In a real company it would
-- have the stores and items already, and its transfer orders would be in the tables that the rest of this code reads.
-- These two procedures make up for that.

-- What Business Central has to know before it can create the orders of a proposal: one JSON document for the extension
-- in business-central/lab/.
CREATE OR ALTER PROCEDURE sim.ExportMasterData
    @ProposalId  int
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Lines TABLE
    (
        SourceCode    nvarchar(10)  NOT NULL,
        LocationCode  nvarchar(10)  NOT NULL,
        ItemNo        nvarchar(20)  NOT NULL
    );
    INSERT INTO @Lines (SourceCode, LocationCode, ItemNo)
    SELECT DISTINCT SourceCode, LocationCode, ItemNo
    FROM repl.ProposalLine
    WHERE ProposalId = @ProposalId AND AllocatedQty > 0;

    DECLARE @Document nvarchar(max) =
        (
            SELECT
                -- A new demo company starts its orders from the beginning. These go on where the lab's own orders stop.
                (
                    SELECT CONCAT(N'TO', RIGHT(CONCAT(N'00000', 1 + COALESCE(MAX(CAST(RIGHT([No_], 6) AS int)), 0)), 6))
                    FROM nav.[Transfer Header]
                    WHERE [No_] LIKE N'TO[0-9][0-9][0-9][0-9][0-9][0-9]'
                ) AS nextTransferOrderNo,
                (
                    SELECT [Code] AS code, [Name] AS name, CAST([Use As In-Transit] AS bit) AS isInTransit
                    FROM nav.[Location]
                    WHERE
                        [Use As In-Transit] = 1
                        OR [Code] IN (SELECT SourceCode FROM @Lines)
                        OR [Code] IN (SELECT LocationCode FROM @Lines)
                    ORDER BY [Code]
                    FOR JSON PATH
                ) AS locations,
                (
                    SELECT DISTINCT SourceCode AS [from], LocationCode AS [to], N'TRANSIT' AS through
                    FROM @Lines
                    ORDER BY SourceCode, LocationCode
                    FOR JSON PATH
                ) AS routes,
                (
                    SELECT [No_] AS no, [Description] AS description, [Base Unit of Measure] AS unit
                    FROM nav.[Item]
                    WHERE [No_] IN (SELECT ItemNo FROM @Lines)
                    ORDER BY [No_]
                    FOR JSON PATH
                ) AS items
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );
    SELECT @Document AS Document;
END;
GO

-- Copies the orders of a proposal from Business Central's side to this one.
CREATE OR ALTER PROCEDURE sim.CopyTransferOrders
    @ProposalId  int
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @Shipped date, @Received date;
    SELECT @Shipped = DATEADD(DAY, 1, AsOfDate), @Received = DATEADD(DAY, 1 + LeadTimeDays, AsOfDate)
    FROM repl.Proposal
    WHERE ProposalId = @ProposalId AND Status = 'Ordered';
    IF @Shipped IS NULL
    BEGIN;
        THROW 53005, 'This proposal has no transfer orders to copy.', 1;
    END;

    BEGIN TRANSACTION;

    INSERT INTO nav.[Transfer Header]
    (
        [No_], [Transfer-from Code], [Transfer-to Code], [Posting Date], [Shipment Date], [Receipt Date], [Status],
        [In-Transit Code], [Last Shipment No_]
    )
    SELECT DISTINCT TransferOrderNo, SourceCode, LocationCode, @Shipped, @Shipped, @Received, 0, N'TRANSIT', N''
    FROM repl.ProposalLine
    WHERE ProposalId = @ProposalId AND TransferOrderNo IS NOT NULL;

    INSERT INTO nav.[Transfer Line]
    (
        [Document No_], [Line No_], [Item No_], [Quantity], [Quantity Shipped], [Quantity Received], [Status],
        [Description], [Outstanding Qty_ (Base)], [Unit of Measure Code], [Variant Code], [In-Transit Code],
        [Qty_ in Transit (Base)], [Transfer-from Code], [Transfer-to Code], [Shipment Date], [Receipt Date],
        [Derived From Line No_]
    )
    SELECT
        l.TransferOrderNo,
        ROW_NUMBER() OVER (PARTITION BY l.TransferOrderNo ORDER BY l.ItemNo, l.VariantCode) * 10000,
        l.ItemNo, l.AllocatedQty, 0, 0, 0, COALESCE(i.[Description], N''), l.AllocatedQty,
        COALESCE(i.[Base Unit of Measure], N''), l.VariantCode, N'TRANSIT', 0, l.SourceCode, l.LocationCode,
        @Shipped, @Received, 0
    FROM repl.ProposalLine AS l
    LEFT JOIN nav.[Item] AS i ON i.[No_] = l.ItemNo
    WHERE l.ProposalId = @ProposalId AND l.TransferOrderNo IS NOT NULL;

    COMMIT TRANSACTION;
END;
GO
