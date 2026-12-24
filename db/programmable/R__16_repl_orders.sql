-- A planner releases a draft. From then on repl.CreateProposal counts its goods as promised and on their way, so that
-- the next proposal does not ask for them again.

-- @ProposalId is the newest draft unless told otherwise.
CREATE OR ALTER PROCEDURE repl.ReleaseProposal
    @ProposalId  int = NULL
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @LockResult int;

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
