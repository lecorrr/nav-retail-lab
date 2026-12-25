-- The accounts of the simulated company, and the job that brings the cost of goods into its general ledger.
--
-- 281, 282, 902 and 947 are in the Ukrainian chart of accounts. The other three are sub-accounts of the kind that a
-- company adds by itself.
CREATE OR ALTER PROCEDURE sim.CreateAccounts
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    INSERT INTO nav.[G_L Account] ([No_], [Name], [Blocked])
    VALUES
        (N'281', N'Товари на складі', 0),
        (N'282', N'Товари в торгівлі', 0),
        (N'287', N'Товари в дорозі', 0),
        (N'2899', N'Транзитний рахунок переміщень', 0),
        (N'6319', N'Транзитний рахунок закупівель', 0),
        (N'902', N'Собівартість реалізованих товарів', 0),
        (N'947', N'Нестачі і втрати від псування цінностей', 0);

    -- The third store was set up as a copy of the warehouse. sim.PostCostOfWeek has somebody notice.
    INSERT INTO nav.[Inventory Posting Setup] ([Location Code], [Invt_ Posting Group Code], [Inventory Account])
    SELECT
        [Code],
        N'RESALE',
        CASE WHEN [Use As In-Transit] = 1 THEN N'287' WHEN [Code] IN (N'CENTRAL', N'S003') THEN N'281' ELSE N'282' END
    FROM nav.[Location];

    -- Transfers have no business posting group.
    INSERT INTO nav.[General Posting Setup]
    (
        [Gen_ Bus_ Posting Group], [Gen_ Prod_ Posting Group], [COGS Account], [Inventory Adjmt_ Account],
        [Direct Cost Applied Account]
    )
    VALUES
        (N'', N'RETAIL', N'', N'2899', N''),
        (N'DOMESTIC', N'RETAIL', N'902', N'947', N'6319');
END;
GO

-- Stands in for Navision's batch job "Post Inventory Cost to G/L". The waiting value entries of a day that agree in
-- place, posting groups, kind and sign become two entries in the general ledger: one on the account of the goods, one
-- on the other side. Goods without an account in the setup go on waiting. Navision does the same, without a word.
-- make bc-test compares the entries with those that Microsoft's own code makes in Business Central.
CREATE OR ALTER PROCEDURE sim.PostInventoryCost
    @UpTo         date = NULL,  -- null for everything that waits
    @PostingDate  date = NULL,  -- null for the day of the goods
    @FromScratch  bit = 0       -- 1 when the value entries say that they are posted and nothing is
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @LastEntryNo int, @DocumentNo nvarchar(20), @Posted int, @Left int;

    CREATE TABLE #Waiting
    (
        ValueEntryNo      int             NOT NULL PRIMARY KEY,
        PostingNo         int             NOT NULL,
        PostingDate       date            NOT NULL,
        StockAccountNo    nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        OtherAccountNo    nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        StoreCode         nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        Kind              nvarchar(30)    COLLATE DATABASE_DEFAULT NOT NULL,
        GroupCodes        nvarchar(80)    COLLATE DATABASE_DEFAULT NOT NULL,
        Amount            decimal(19, 2)  NOT NULL
    );

    BEGIN TRANSACTION;

    INSERT INTO #Waiting
        (ValueEntryNo, PostingNo, PostingDate, StockAccountNo, OtherAccountNo, StoreCode, Kind, GroupCodes, Amount)
    SELECT
        v.[Entry No_],
        DENSE_RANK() OVER
        (
            ORDER BY
                v.[Posting Date], v.[Location Code], v.[Inventory Posting Group], v.[Gen_ Bus_ Posting Group],
                v.[Gen_ Prod_ Posting Group], v.[Global Dimension 1 Code], k.Kind, SIGN(c.Amount)
        ),
        v.[Posting Date],
        s.[Inventory Account],
        k.AccountNo,
        v.[Global Dimension 1 Code],
        k.Kind,
        CONCAT(
            v.[Location Code], N',', v.[Inventory Posting Group], N',', v.[Gen_ Bus_ Posting Group], N',',
            v.[Gen_ Prod_ Posting Group]
        ),
        c.Amount
    FROM nav.[Post Value Entry to G_L] AS q
    INNER JOIN nav.[Value Entry] AS v ON v.[Entry No_] = q.[Value Entry No_]
    INNER JOIN nav.[Inventory Posting Setup] AS s
        ON s.[Location Code] = v.[Location Code] AND s.[Invt_ Posting Group Code] = v.[Inventory Posting Group]
    INNER JOIN nav.[General Posting Setup] AS g
        ON g.[Gen_ Bus_ Posting Group] = v.[Gen_ Bus_ Posting Group]
        AND g.[Gen_ Prod_ Posting Group] = v.[Gen_ Prod_ Posting Group]
    CROSS APPLY
        (SELECT v.[Cost Amount (Actual)] - IIF(@FromScratch = 1, 0, v.[Cost Posted to G_L]) AS Amount) AS c
    CROSS APPLY
        (
            SELECT
                CASE v.[Item Ledger Entry Type]
                    WHEN 0 THEN N'Direct Cost Applied' WHEN 1 THEN N'COGS' ELSE N'Inventory Adjmt.'
                END AS Kind,
                CASE v.[Item Ledger Entry Type]
                    WHEN 0 THEN g.[Direct Cost Applied Account]
                    WHEN 1 THEN g.[COGS Account]
                    ELSE g.[Inventory Adjmt_ Account]
                END AS AccountNo
        ) AS k
    INNER JOIN nav.[G_L Account] AS stock ON stock.[No_] = s.[Inventory Account] AND stock.[Blocked] = 0
    INNER JOIN nav.[G_L Account] AS other ON other.[No_] = k.AccountNo AND other.[Blocked] = 0
    WHERE c.Amount <> 0 AND (@UpTo IS NULL OR q.[Posting Date] < DATEADD(DAY, 1, @UpTo))
    OPTION (RECOMPILE);
    SET @Posted = @@ROWCOUNT;

    SELECT @DocumentNo = CONCAT(N'COST-', CONVERT(char(6), COALESCE(@PostingDate, MAX(PostingDate)), 12))
    FROM #Waiting;
    SET @LastEntryNo = COALESCE((SELECT MAX([Entry No_]) FROM nav.[G_L Entry]), 0);

    INSERT INTO nav.[G_L Entry]
    (
        [Entry No_], [G_L Account No_], [Posting Date], [Document No_], [Description], [Amount],
        [Global Dimension 1 Code], [User ID], [Source Code], [System-Created Entry], [VAT Amount], [Debit Amount],
        [Credit Amount], [Additional-Currency Amount], [Add_-Currency Debit Amount], [Add_-Currency Credit Amount]
    )
    SELECT
        @LastEntryNo + 2 * p.PostingNo - side.IsStock,
        side.AccountNo,
        COALESCE(@PostingDate, p.PostingDate),
        @DocumentNo,
        CONCAT(side.Title, N', ', p.GroupCodes),
        side.Amount,
        p.StoreCode,
        N'LAB',
        N'INVTPCOST',
        1,
        0,
        IIF(side.Amount > 0, side.Amount, 0),
        IIF(side.Amount < 0, -side.Amount, 0),
        0,
        0,
        0
    FROM
        (
            SELECT
                PostingNo, PostingDate, StockAccountNo, OtherAccountNo, StoreCode, Kind, GroupCodes,
                SUM(Amount) AS Amount
            FROM #Waiting
            GROUP BY PostingNo, PostingDate, StockAccountNo, OtherAccountNo, StoreCode, Kind, GroupCodes
        ) AS p
    CROSS APPLY
        (
            VALUES
                (1, p.StockAccountNo, CONCAT(N'Inventory - ', p.Kind), p.Amount),
                (0, p.OtherAccountNo, CONCAT(p.Kind, N' - Inventory'), -p.Amount)
        ) AS side (IsStock, AccountNo, Title, Amount);

    INSERT INTO nav.[G_L - Item Ledger Relation] ([G_L Entry No_], [Value Entry No_])
    SELECT @LastEntryNo + 2 * w.PostingNo - side.IsStock, w.ValueEntryNo
    FROM #Waiting AS w
    CROSS JOIN (VALUES (1), (0)) AS side (IsStock);

    IF @FromScratch = 0
        UPDATE v
        SET v.[Cost Posted to G_L] = v.[Cost Amount (Actual)]
        FROM nav.[Value Entry] AS v
        INNER JOIN #Waiting AS w ON w.ValueEntryNo = v.[Entry No_];

    DELETE q
    FROM nav.[Post Value Entry to G_L] AS q
    INNER JOIN #Waiting AS w ON w.ValueEntryNo = q.[Value Entry No_];

    COMMIT TRANSACTION;

    -- For whoever starts the job by hand.
    IF @@NESTLEVEL = 1
    BEGIN
        SET @Left = (SELECT COUNT(*) FROM nav.[Post Value Entry to G_L]);
        RAISERROR (N'cost of %d value entries posted, %d still wait', 0, 1, @Posted, @Left);
    END;
END;
GO

-- The job at the end of a week, in a company where things go wrong. rpt.StockAgainstLedger has to find each of them:
--
--   * For its first four weeks the third store had the account of the warehouse in its setup. The setup was corrected
--     then, and what was posted by that time stayed where it was.
--   * The last whole month was closed before the job had run for its last day. The cost of that day went into the next
--     month.
--   * On the same day an accountant wrote off a shortage in the general ledger, and nobody did it in the stock.
--   * The job has not run since the last day of trade.
CREATE OR ALTER PROCEDURE sim.PostCostOfWeek
    @WeekNo       int,
    @FromScratch  bit = 0
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @Monday date, @UpTo date, @MonthEnd date, @EntryNo int, @Shortage decimal(19, 2) = 8640;
    SELECT
        @Monday = DATEADD(WEEK, @WeekNo, FirstMonday),
        @UpTo = IIF(
            DATEADD(DAY, 7 * @WeekNo + 6, FirstMonday) < LastDate, DATEADD(DAY, 7 * @WeekNo + 6, FirstMonday),
            DATEADD(DAY, -1, LastDate)
        ),
        @MonthEnd = EOMONTH(LastDate, -1)
    FROM sim.LoadedCompany;

    IF @MonthEnd BETWEEN @Monday AND @UpTo
    BEGIN
        DECLARE @DayBefore date = DATEADD(DAY, -1, @MonthEnd), @DayAfter date = DATEADD(DAY, 1, @MonthEnd);
        EXEC sim.PostInventoryCost @UpTo = @DayBefore, @FromScratch = @FromScratch;
        EXEC sim.PostInventoryCost @UpTo = @MonthEnd, @PostingDate = @DayAfter, @FromScratch = @FromScratch;

        SET @EntryNo = (SELECT MAX([Entry No_]) FROM nav.[G_L Entry]);
        INSERT INTO nav.[G_L Entry]
        (
            [Entry No_], [G_L Account No_], [Posting Date], [Document No_], [Description], [Amount],
            [Global Dimension 1 Code], [User ID], [Source Code], [System-Created Entry], [VAT Amount], [Debit Amount],
            [Credit Amount], [Additional-Currency Amount], [Add_-Currency Debit Amount], [Add_-Currency Credit Amount]
        )
        SELECT
            @EntryNo + side.LineNumber, side.AccountNo, @MonthEnd, N'АКТ-14', N'Нестача за актом',
            side.Debit - side.Credit, N'S002', N'BUH02', N'GENJNL', 0, 0, side.Debit, side.Credit, 0, 0, 0
        FROM
            (VALUES (1, N'947', @Shortage, 0), (2, N'282', 0, @Shortage))
            AS side (LineNumber, AccountNo, Debit, Credit);
    END;

    EXEC sim.PostInventoryCost @UpTo = @UpTo, @FromScratch = @FromScratch;

    IF @WeekNo = 3
        UPDATE nav.[Inventory Posting Setup]
        SET [Inventory Account] = N'282'
        WHERE [Location Code] = N'S003';

    UPDATE sim.LoadedCompany SET WeeksInLedger = @WeekNo + 1;
END;
GO

-- Gives a general ledger to a company that was loaded before there was one, as if it had always been there. make up
-- runs this, and it ends at once when there is nothing to do. Each week is a transaction of its own, so the log can be
-- emptied in between, and whatever interrupts it, the next make up goes on from there.
CREATE OR ALTER PROCEDURE sim.PostCostOfThePast
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @WeekNo int, @Weeks int;
    SELECT @WeekNo = WeeksInLedger, @Weeks = DATEDIFF(DAY, FirstMonday, LastDate) / 7 + 1
    FROM sim.LoadedCompany
    WHERE FinishedAt IS NOT NULL;

    WHILE @WeekNo <= @Weeks
    BEGIN
        BEGIN TRANSACTION;
        IF @WeekNo = 0
        BEGIN
            EXEC sim.CreateAccounts;
            INSERT INTO nav.[Post Value Entry to G_L] ([Value Entry No_], [Item No_], [Posting Date])
            SELECT [Entry No_], [Item No_], [Posting Date]
            FROM nav.[Value Entry]
            WHERE [Cost Amount (Actual)] <> 0;
        END;

        EXEC sim.PostCostOfWeek @WeekNo = @WeekNo, @FromScratch = 1;

        -- What still waits is not posted, whatever it said before.
        IF @WeekNo = @Weeks
            UPDATE v
            SET v.[Cost Posted to G_L] = 0
            FROM nav.[Value Entry] AS v
            INNER JOIN nav.[Post Value Entry to G_L] AS q ON q.[Value Entry No_] = v.[Entry No_];
        COMMIT TRANSACTION;

        SET @WeekNo += 1;
        IF @WeekNo % 4 = 0 OR @WeekNo = @Weeks
            RAISERROR (N'general ledger: week %d of %d', 0, 1, @WeekNo, @Weeks) WITH NOWAIT;
    END;
END;
GO
