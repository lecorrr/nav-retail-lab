-- Business Central runs on a database of its own in this lab, with a demo company in it. In a real company it would
-- have the stores and items already.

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
