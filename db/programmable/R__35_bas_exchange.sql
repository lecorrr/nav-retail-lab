-- The messages that go to BAS and come back.
--
-- <Message From="NAV" To="BAS" No="7" TakenNo="6" ConfirmedNo="5" Everything="false"> ... </Message>
--
-- "TakenNo" is the last message that the sender has taken from the other side, and "ConfirmedNo" the last of its own
-- that the other side says it has. A document is in every message until BAS has taken one of them, so it does not
-- matter which of them arrive. "Everything" says that what is not in the message does not exist.
--
-- Either database may be restored from a backup and forget what it had taken and sent. The other one still knows, and
-- so do its messages.

-- BAS may have anything now, so it gets everything again. A number that was used before the database went back must not
-- be used again, and nobody knows them any more. So they go on from the milliseconds since 2020, which nobody has
-- reached by counting.
CREATE OR ALTER PROCEDURE bas.StartOver
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @Milliseconds bigint = DATEDIFF_BIG(MILLISECOND, '20200101', SYSUTCDATETIME());

    UPDATE e
    SET e.LastSentNo = n.No, e.EverythingAfterNo = n.No
    FROM bas.Exchange AS e
    CROSS APPLY (SELECT IIF(e.LastSentNo > @Milliseconds, e.LastSentNo, @Milliseconds) AS No) AS n;

    UPDATE bas.Document SET FirstSentIn = NULL, IsConfirmed = 0, RefusedBecause = NULL;
END;
GO

-- Waits for its turn, and looks whether this database was restored since the last time.
CREATE OR ALTER PROCEDURE bas.OpenExchange
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @LockResult int;
    DECLARE @Fork uniqueidentifier =
        (SELECT recovery_fork_guid FROM sys.database_recovery_status WHERE database_id = DB_ID());

    EXEC @LockResult = sys.sp_getapplock
        @Resource = N'bas.Exchange', @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 30000;
    IF @LockResult < 0
    BEGIN;
        THROW 61001, 'Another exchange with BAS is going on. Try again when it is done.', 1;
    END;
    IF NOT EXISTS (SELECT 1 FROM bas.Exchange)
    BEGIN;
        THROW 61002, 'Say in bas.Exchange on which day the books in BAS begin.', 1;
    END;

    IF EXISTS (SELECT 1 FROM bas.Exchange WHERE RecoveryFork <> @Fork)
    BEGIN
        EXEC bas.StartOver;
    END;
    UPDATE bas.Exchange SET RecoveryFork = @Fork;
END;
GO

-- The next message, as text in one row. It has everything that BAS has not confirmed. One without documents is of use
-- too, since it says what was taken.
CREATE OR ALTER PROCEDURE bas.MakeMessage
    @UpTo  date = NULL  -- keeps back what is of a later day. Null for nothing
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @MessageNo bigint, @Head nvarchar(400), @Documents int, @Content nvarchar(max);

    BEGIN TRANSACTION;
    EXEC bas.OpenExchange;
    EXEC bas.RegisterChanges;

    UPDATE bas.Exchange
    SET
        @MessageNo = LastSentNo = LastSentNo + 1,
        @Head = CONCAT(
            N'<Message From="NAV" To="BAS" No="', LastSentNo + 1, N'" TakenNo="', LastTakenNo, N'" ConfirmedNo="',
            ConfirmedNo, N'" Everything="', IIF(ConfirmedNo <= EverythingAfterNo, N'true', N'false'), N'">'
        );

    UPDATE bas.Document
    SET FirstSentIn = @MessageNo
    WHERE FirstSentIn IS NULL AND (@UpTo IS NULL OR Day IS NULL OR Day <= @UpTo);

    SELECT
        @Documents = COUNT(*),
        @Content = STRING_AGG(Content, N'') WITHIN GROUP
            (
                -- What others refer to comes before them.
                ORDER BY CASE Kind WHEN 'Store' THEN 1 WHEN 'Vendor' THEN 2 WHEN 'GoodsReceived' THEN 3 ELSE 4 END,
                Day, DocumentKey
            )
    FROM bas.Document
    WHERE FirstSentIn IS NOT NULL AND IsConfirmed = 0 AND RefusedBecause IS NULL;

    COMMIT TRANSACTION;

    SELECT @MessageNo AS MessageNo, @Documents AS Documents, CONCAT(@Head, @Content, N'</Message>') AS Message;
END;
GO

-- Takes a message of BAS and says what became of it. BAS confirms with its "TakenNo", and names the documents that it
-- did not want:
--
-- <Refused Kind="RetailSales" Key="S001 2026-10-31" SentIn="5" Reason="..."/>
CREATE OR ALTER PROCEDURE bas.TakeMessage
    @Message  nvarchar(max)
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @Xml xml = CONVERT(xml, @Message);
    DECLARE
        @MessageNo bigint = @Xml.value('(/Message[@From = "BAS" and @To = "NAV"]/@No)[1]', 'bigint'),
        @TakenNo bigint = @Xml.value('(/Message/@TakenNo)[1]', 'bigint'),
        @ConfirmedNo bigint = @Xml.value('(/Message/@ConfirmedNo)[1]', 'bigint'),
        @LastSentNo bigint, @LastTakenNo bigint, @WasConfirmedNo bigint,
        @Outcome varchar(100) = 'took a message of BAS', @Confirmed int = 0, @Refused int = 0, @Forgotten int = 0;

    IF @MessageNo IS NULL OR @TakenNo IS NULL OR @ConfirmedNo IS NULL
    BEGIN;
        THROW 61003, 'This is not a message from BAS to Navision.', 1;
    END;

    BEGIN TRANSACTION;
    EXEC bas.OpenExchange;

    SELECT @LastSentNo = LastSentNo, @LastTakenNo = LastTakenNo, @WasConfirmedNo = ConfirmedNo
    FROM bas.Exchange;

    IF @MessageNo <= @LastTakenNo
    BEGIN
        SET @Outcome = 'has had this message of BAS before';
    END;
    ELSE IF @TakenNo > @LastSentNo OR @ConfirmedNo > @LastTakenNo
    BEGIN
        -- BAS knows of messages that this database does not. So this is an older one, and SQL Server could not tell,
        -- because the whole machine went back to a snapshot.
        SET @Outcome = 'has gone back, as BAS can tell. It gets everything again';
        UPDATE bas.Exchange
        SET LastTakenNo = @MessageNo, LastSentNo = IIF(@TakenNo > LastSentNo, @TakenNo, LastSentNo);
        EXEC bas.StartOver;
    END;
    ELSE
    BEGIN
        UPDATE bas.Exchange SET LastTakenNo = @MessageNo, ConfirmedNo = @TakenNo;

        IF @TakenNo < @WasConfirmedNo
        BEGIN
            -- What BAS confirmed or refused after that message it has forgotten.
            SET @Outcome = 'took a message of BAS, which has gone back';
            UPDATE bas.Document
            SET FirstSentIn = NULL, IsConfirmed = 0, RefusedBecause = NULL
            WHERE FirstSentIn > @TakenNo AND (IsConfirmed = 1 OR RefusedBecause IS NOT NULL);
            SET @Forgotten = @@ROWCOUNT;
        END;

        UPDATE d
        SET d.RefusedBecause = r.Reason
        FROM bas.Document AS d
        INNER JOIN
            (
                SELECT
                    x.Doc.value('@Kind', 'varchar(20)') AS Kind,
                    x.Doc.value('@Key', 'nvarchar(40)') AS DocumentKey,
                    x.Doc.value('@SentIn', 'bigint') AS SentIn,
                    x.Doc.value('@Reason', 'nvarchar(250)') AS Reason
                FROM @Xml.nodes('/Message/Refused') AS x (Doc)
            ) AS r ON r.Kind = d.Kind AND r.DocumentKey = d.DocumentKey
        -- One that has changed since then goes out again, and BAS will say what it makes of that.
        WHERE d.FirstSentIn <= r.SentIn AND d.IsConfirmed = 0;
        SET @Refused = @@ROWCOUNT;

        UPDATE bas.Document
        SET IsConfirmed = 1
        WHERE FirstSentIn <= @TakenNo AND IsConfirmed = 0 AND RefusedBecause IS NULL;
        SET @Confirmed = @@ROWCOUNT;
    END;

    COMMIT TRANSACTION;

    SELECT @Outcome AS Outcome, @Confirmed AS Confirmed, @Refused AS Refused, @Forgotten AS Forgotten;
END;
GO

-- After somebody has done something about the reason, such as opening the month in BAS again.
CREATE OR ALTER PROCEDURE bas.SendRefusedAgain
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    BEGIN TRANSACTION;
    EXEC bas.OpenExchange;
    UPDATE bas.Document SET FirstSentIn = NULL, RefusedBecause = NULL WHERE RefusedBecause IS NOT NULL;
    COMMIT TRANSACTION;
END;
GO

-- For what neither side can see: somebody has changed a document in BAS by hand, or this server went back to a snapshot
-- of the whole machine.
CREATE OR ALTER PROCEDURE bas.SendEverythingAgain
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    BEGIN TRANSACTION;
    EXEC bas.OpenExchange;
    EXEC bas.StartOver;
    COMMIT TRANSACTION;
END;
GO
