-- From a draft to transfer orders: a planner releases it, Navision's side creates the orders, and their numbers come
-- back. Between the two, repl.CreateProposal counts a released proposal's goods as promised and on their way, so that
-- the next proposal does not ask for them again.

-- @ProposalId is the newest draft unless told otherwise.
CREATE OR ALTER PROCEDURE repl.ReleaseProposal
    @ProposalId  int = NULL
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @LockResult int, @Items nvarchar(1000), @Message nvarchar(2048);

    BEGIN TRY
        BEGIN TRANSACTION;

        -- The lock of repl.CreateProposal: a calculation under way would not see this release.
        EXEC @LockResult = sys.sp_getapplock
            @Resource = N'repl.CreateProposal',
            @LockMode = 'Exclusive',
            @LockOwner = 'Transaction',
            @LockTimeout = 2000;
        IF @LockResult < 0
        BEGIN;
            THROW 51003, 'Another proposal is being calculated. Try again when it is done.', 1;
        END;

        IF @ProposalId IS NULL
            SET @ProposalId = (SELECT MAX(ProposalId) FROM repl.Proposal WHERE Status = 'Draft');

        UPDATE repl.Proposal
        SET Status = 'Released', ReleasedAt = SYSUTCDATETIME(), ReleasedBy = ORIGINAL_LOGIN()
        WHERE ProposalId = @ProposalId AND Status = 'Draft';
        IF @@ROWCOUNT = 0
        BEGIN;
            THROW 51005, 'There is no such draft. Calculate a proposal first.', 1;
        END;

        IF NOT EXISTS (SELECT 1 FROM repl.ProposalLine WHERE ProposalId = @ProposalId AND AllocatedQty > 0)
        BEGIN;
            THROW 51006, 'The warehouse has nothing to give for this proposal, so there is nothing to order.', 1;
        END;

        -- A draft promises nothing, so web orders may have taken some of its goods since. Those that are under way are
        -- waited for, and later ones wait until this is through and count the released goods as promised.
        EXEC @LockResult = sys.sp_getapplock
            @Resource = N'stock.Promised',
            @LockMode = 'Exclusive',
            @LockOwner = 'Transaction',
            @LockTimeout = 10000;
        IF @LockResult < 0
        BEGIN;
            THROW 51012, 'Web orders keep the stock busy. Try again in a moment.', 1;
        END;
        SELECT @Items = STRING_AGG(m.ItemNo, N', ') WITHIN GROUP (ORDER BY m.ItemNo)
        FROM
            (
                SELECT DISTINCT TOP (10) g.ItemNo
                FROM
                    (
                        SELECT DISTINCT SourceCode, ItemNo, VariantCode
                        FROM repl.ProposalLine
                        WHERE ProposalId = @ProposalId AND AllocatedQty > 0
                    ) AS g
                INNER JOIN
                    (
                        SELECT LocationCode, ItemNo, VariantCode, SUM(Quantity) AS Quantity
                        FROM stock.Promised
                        GROUP BY LocationCode, ItemNo, VariantCode
                    ) AS p
                    ON p.LocationCode = g.SourceCode AND p.ItemNo = g.ItemNo AND p.VariantCode = g.VariantCode
                OUTER APPLY
                    (
                        SELECT s.[Quantity]
                        FROM nav.[Stock] AS s
                        WHERE
                            s.[Item No_] = g.ItemNo
                            AND s.[Variant Code] = g.VariantCode
                            AND s.[Location Code] = g.SourceCode
                    ) AS s
                WHERE p.Quantity > COALESCE(s.[Quantity], 0)
                ORDER BY g.ItemNo
            ) AS m;
        IF @Items IS NOT NULL
        BEGIN;
            SET @Message = CONCAT(
                N'The warehouse has less to give than when this proposal was calculated. Calculate it again. Items: ',
                @Items
            );
            THROW 51013, @Message, 1;
        END;

        -- The other drafts were calculated as if the warehouse still had these goods to give.
        UPDATE repl.Proposal SET Status = 'Cancelled' WHERE Status = 'Draft';

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        THROW;
    END CATCH;

    SELECT @ProposalId AS ProposalId;
END;
GO

-- Takes back a draft, or a released proposal whose orders were never created.
CREATE OR ALTER PROCEDURE repl.CancelProposal
    @ProposalId  int
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    UPDATE repl.Proposal SET Status = 'Cancelled' WHERE ProposalId = @ProposalId AND Status IN ('Draft', 'Released');
    IF @@ROWCOUNT = 0
    BEGIN;
        THROW 51007, 'Only a draft or a released proposal can be cancelled. Orders are cancelled in Navision.', 1;
    END;
END;
GO

-- The proposals that wait for their orders, oldest first.
CREATE OR ALTER PROCEDURE repl.ListReleasedProposals
AS
BEGIN
    SET NOCOUNT ON;

    SELECT ProposalId, AsOfDate, ReleasedAt, ReleasedBy
    FROM repl.Proposal
    WHERE Status = 'Released'
    ORDER BY ReleasedAt, ProposalId;
END;
GO

-- A released proposal as one JSON document, in the form that the extension in business-central/app/ takes.
CREATE OR ALTER PROCEDURE repl.ExportProposal
    @ProposalId  int
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM repl.Proposal WHERE ProposalId = @ProposalId AND Status = 'Released')
    BEGIN;
        THROW 51008, 'Only a released proposal can be sent. This one is a draft, cancelled or ordered already.', 1;
    END;

    -- In a variable, because SQL Server cuts a long FOR JSON result into rows of 2,033 characters.
    DECLARE @Document nvarchar(max) =
        (
            SELECT
                p.ProposalId AS proposalNo,
                p.AsOfDate AS asOfDate,
                JSON_QUERY
                (
                    (
                        SELECT
                            ROW_NUMBER() OVER (ORDER BY l.LocationCode, l.ItemNo, l.VariantCode) AS [lineNo],
                            l.SourceCode AS transferFromCode,
                            l.LocationCode AS transferToCode,
                            l.ItemNo AS itemNo,
                            l.VariantCode AS variantCode,
                            l.AllocatedQty AS quantity
                        FROM repl.ProposalLine AS l
                        WHERE l.ProposalId = p.ProposalId AND l.AllocatedQty > 0
                        ORDER BY l.LocationCode, l.ItemNo, l.VariantCode
                        FOR JSON PATH
                    )
                ) AS proposalLines
            FROM repl.Proposal AS p
            WHERE p.ProposalId = @ProposalId
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );
    SELECT @Document AS Document;
END;
GO

-- Notes which transfer order each line went into. After that the orders themselves say what is on its way.
--
-- @Orders is JSON: [{"transferToCode": "S001", "itemNo": "100001", "variantCode": "", "transferOrderNo": "1001"}, ...]
CREATE OR ALTER PROCEDURE repl.RecordTransferOrders
    @ProposalId  int,
    @Orders      nvarchar(max)
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    IF @Orders IS NULL OR ISJSON(@Orders) = 0 OR LEFT(@Orders, 1) <> N'['
    BEGIN;
        THROW 51009, 'The orders have to be a JSON array.', 1;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        UPDATE repl.Proposal SET Status = 'Ordered' WHERE ProposalId = @ProposalId AND Status = 'Released';
        IF @@ROWCOUNT = 0
        BEGIN;
            THROW 51010, 'This proposal is not waiting for its transfer orders.', 1;
        END;

        UPDATE l
        SET l.TransferOrderNo = o.TransferOrderNo
        FROM repl.ProposalLine AS l
        INNER JOIN OPENJSON(@Orders) WITH
            (
                LocationCode     nvarchar(10)  '$.transferToCode',
                ItemNo           nvarchar(20)  '$.itemNo',
                VariantCode      nvarchar(10)  '$.variantCode',
                TransferOrderNo  nvarchar(20)  '$.transferOrderNo'
            ) AS o
            ON o.LocationCode = l.LocationCode AND o.ItemNo = l.ItemNo AND o.VariantCode = l.VariantCode
        WHERE l.ProposalId = @ProposalId AND l.AllocatedQty > 0 AND o.TransferOrderNo <> N'';

        -- All or nothing. A line without an order would be promised to a store and never sent.
        IF EXISTS
            (
                SELECT 1
                FROM repl.ProposalLine
                WHERE ProposalId = @ProposalId AND AllocatedQty > 0 AND TransferOrderNo IS NULL
            )
        BEGIN;
            THROW 51011, 'Some lines of the proposal have no transfer order.', 1;
        END;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO
