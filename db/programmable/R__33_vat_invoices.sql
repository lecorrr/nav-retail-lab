-- Tax invoices for the sales in the stores: one a day for the whole chain, and one more on days with goods that are
-- free of VAT.
--
-- They are made from the receipts and not from the ledger, because the tax service has the same receipts. So a day
-- waits until every receipt of every till is here. An invoice that was made stays as it is, however often somebody asks
-- for it.

-- The last day on which the invoice of a day can be registered without a fine, by the rule for the time of martial law
-- (item 89 of subsection 2 of section XX of the Tax Code).
CREATE OR ALTER FUNCTION vat.RegisterBy
(
    @Day  date
)
RETURNS TABLE
AS
RETURN
(
    SELECT DATEADD(DAY, IIF(DAY(@Day) <= 15, 5, 18), EOMONTH(@Day)) AS LastDay
);
GO

-- The invoices of a period with their totals. "Difference" is a kopeck at most for each rate. One sum in six cannot be
-- had: with 20% nothing makes 10.05, because 8.37 makes 10.04 and 8.38 makes 10.06. "VatOnZReports" is what the tills
-- have printed. They round the VAT of every receipt, and the invoice rounds that of the whole day.
CREATE OR ALTER FUNCTION vat.InvoiceTotals
(
    @FirstDay  date,
    @LastDay   date
)
RETURNS TABLE
AS
RETURN
(
    SELECT
        i.InvoiceId,
        i.Day,
        i.InvoiceNo,
        i.IsExempt,
        i.MadeOn,
        t.Lines,
        t.Takings,
        t.BaseAmount,
        t.VatAmount,
        t.BaseAmount + t.VatAmount - t.Takings AS Difference,
        CASE WHEN i.IsExempt = 0 THEN z.Vat END AS VatOnZReports
    FROM vat.Invoice AS i
    CROSS APPLY
        (
            SELECT
                SUM(r.Lines) AS Lines,
                CAST(SUM(r.Amount) AS decimal(19, 2)) AS Takings,
                CAST(SUM(r.BaseAmount) AS decimal(19, 2)) AS BaseAmount,
                CAST(SUM(r.VatAmount) AS decimal(19, 2)) AS VatAmount
            FROM
                (
                    SELECT
                        COUNT(*) AS Lines,
                        SUM(l.Amount) AS Amount,
                        SUM(l.BaseAmount) AS BaseAmount,
                        CAST(SUM(l.VatAmount) AS decimal(19, 2)) AS VatAmount  -- the form has a total for each rate
                    FROM vat.InvoiceLine AS l
                    WHERE l.InvoiceId = i.InvoiceId
                    GROUP BY l.RateCode
                ) AS r
        ) AS t
    OUTER APPLY
        (
            SELECT CAST(SUM(z.SalesVat - z.ReturnsVat) AS decimal(19, 2)) AS Vat
            FROM till.Document AS d
            INNER JOIN till.ZReport AS z ON z.RegisterNo = d.RegisterNo AND z.DocumentNo = d.DocumentNo
            WHERE d.IssuedAt >= i.Day AND d.IssuedAt < DATEADD(DAY, 1, i.Day)
        ) AS z
    WHERE i.Day >= @FirstDay AND i.Day <= @LastDay
);
GO

-- Makes what can be made and is not there yet, and lists all days of the period with their invoices or with what they
-- wait for. Safe to repeat.
CREATE OR ALTER PROCEDURE vat.MakeInvoices
    @FirstDay  date,
    @LastDay   date
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @LockResult int;

    IF @FirstDay IS NULL OR @LastDay IS NULL OR @FirstDay > @LastDay OR DATEDIFF(DAY, @FirstDay, @LastDay) > 366
    BEGIN;
        THROW 60001, 'Give a period of a year at most, whose first day is not after its last.', 1;
    END;

    CREATE TABLE #Day
    (
        Day      date           NOT NULL PRIMARY KEY,
        WasMade  bit            NOT NULL,
        Problem  nvarchar(400)  COLLATE DATABASE_DEFAULT NULL
    );
    CREATE TABLE #Line
    (
        Day          date            NOT NULL,
        ItemNo       nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        VatRate      decimal(5, 2)   NOT NULL,
        PieceAmount  decimal(19, 6)  NOT NULL,
        Quantity     decimal(15, 3)  NOT NULL,
        Amount       decimal(19, 2)  NOT NULL,
        Description  nvarchar(100)   COLLATE DATABASE_DEFAULT NULL,
        TariffNo     nvarchar(20)    COLLATE DATABASE_DEFAULT NULL,
        IsImported   bit             NOT NULL,
        UnitName     nvarchar(10)    COLLATE DATABASE_DEFAULT NULL,
        UnitCode     nvarchar(4)     COLLATE DATABASE_DEFAULT NULL,
        BenefitCode  int             NULL,
        Problem      nvarchar(200)   COLLATE DATABASE_DEFAULT NULL,
        PRIMARY KEY (Day, VatRate, ItemNo, PieceAmount)
    );

    BEGIN TRANSACTION;

    -- Of two at once, the second waits here and then finds that everything is made.
    EXEC @LockResult = sys.sp_getapplock
        @Resource = N'vat.MakeInvoices', @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 30000;
    IF @LockResult < 0
    BEGIN;
        THROW 60002, 'Somebody else is making tax invoices. Try again when that is done.', 1;
    END;

    WITH First AS
    (
        SELECT
            Day,
            IIF(Problem IS NULL, NULL, CONCAT(LocationCode, N' till ', DeskNo, N': ', Problem)) AS Problem,
            ROW_NUMBER() OVER (PARTITION BY Day ORDER BY IIF(Problem IS NULL, 1, 0), LocationCode, DeskNo) AS Place
        FROM till.DayOfRegister(@FirstDay, @LastDay)
    )
    INSERT INTO #Day (Day, WasMade, Problem)
    SELECT f.Day, IIF(EXISTS (SELECT 1 FROM vat.Invoice AS i WHERE i.Day = f.Day), 1, 0), f.Problem
    FROM First AS f
    WHERE f.Place = 1
    OPTION (RECOMPILE);

    -- One line for every price at which an item was sold, less what came back on the same day. When a piece came back
    -- for another price, as one of three for 100.00 does, the item gets one line with the average. Goods that came back
    -- on a later day are not here: they belong to an adjustment of the invoice of the first day.
    WITH ByPrice AS
    (
        SELECT
            l.Day,
            l.ItemNo,
            l.VatRate,
            p.PieceAmount,
            SUM(l.Quantity) AS Quantity,
            SUM(l.Amount) AS Amount,
            MIN(SUM(l.Quantity)) OVER (PARTITION BY l.Day, l.ItemNo, l.VatRate) AS LeastQuantity
        FROM till.SoldLine AS l
        INNER JOIN #Day AS d ON d.Day = l.Day
        CROSS APPLY (SELECT CAST(l.Amount / l.Quantity AS decimal(19, 6)) AS PieceAmount) AS p
        WHERE l.SoldOn = l.Day AND d.WasMade = 0 AND d.Problem IS NULL
        GROUP BY l.Day, l.ItemNo, l.VatRate, p.PieceAmount
    ),
    Sold AS
    (
        SELECT Day, ItemNo, VatRate, g.PieceAmount, SUM(Quantity) AS Quantity, SUM(Amount) AS Amount
        FROM ByPrice AS b
        CROSS APPLY (SELECT IIF(b.LeastQuantity < 0, 0, b.PieceAmount) AS PieceAmount) AS g
        GROUP BY Day, ItemNo, VatRate, g.PieceAmount
    )
    INSERT INTO #Line
    (
        Day, ItemNo, VatRate, PieceAmount, Quantity, Amount, Description, TariffNo, IsImported, UnitName, UnitCode,
        BenefitCode, Problem
    )
    SELECT
        s.Day,
        s.ItemNo,
        s.VatRate,
        s.PieceAmount,
        s.Quantity,
        s.Amount,
        i.[Description],
        i.[Tariff No_],
        o.IsImported,
        u.Name,
        u.ClassifierCode,
        x.BenefitCode,
        CASE
            WHEN i.[No_] IS NULL THEN N'it is not in Navision'
            WHEN s.Quantity < 0 OR s.Amount < 0 THEN N'more came back than was sold'
            WHEN i.[Tariff No_] LIKE N'%[^0-9]%' OR LEN(i.[Tariff No_]) NOT IN (4, 6, 8, 10)
                THEN N'it has no tariff code'
            WHEN i.[Country_Region of Origin Code] = N'' THEN N'it has no country of origin'
            WHEN o.IsImported = 1 AND LEN(i.[Tariff No_]) < 10
                THEN N'it is imported, so its tariff code needs all ten digits'
            WHEN u.UnitOfMeasureCode IS NULL
                THEN CONCAT(N'its unit ', i.[Base Unit of Measure], N' is not in vat.Unit')
            WHEN s.VatRate = 0 AND x.VatProdPostingGroup IS NULL
                THEN N'it was sold without VAT, and vat.Exemption does not say why'
        END
    FROM Sold AS s
    LEFT JOIN nav.[Item] AS i ON i.[No_] = s.ItemNo
    CROSS APPLY (SELECT IIF(i.[Country_Region of Origin Code] <> N'UA', 1, 0) AS IsImported) AS o
    LEFT JOIN vat.Unit AS u ON u.UnitOfMeasureCode = i.[Base Unit of Measure]
    LEFT JOIN vat.Exemption AS x ON x.VatProdPostingGroup = i.[VAT Prod_ Posting Group] AND s.VatRate = 0
    WHERE s.Quantity <> 0
    OPTION (RECOMPILE);

    UPDATE d
    SET d.Problem = p.Problem
    FROM #Day AS d
    INNER JOIN
        (
            SELECT Day, MIN(CONCAT(N'item ', ItemNo, N': ', Problem)) AS Problem
            FROM #Line
            WHERE Problem IS NOT NULL
            GROUP BY Day
        ) AS p ON p.Day = d.Day;

    DELETE FROM l
    FROM #Line AS l
    INNER JOIN #Day AS d ON d.Day = l.Day
    WHERE d.Problem IS NOT NULL;

    INSERT INTO vat.Invoice (Day, IsExempt, MadeOn)
    SELECT DISTINCT l.Day, IIF(l.VatRate = 0, 1, 0), CAST(t.Moment AS date)
    FROM #Line AS l
    CROSS APPLY util.LocalTime(SYSUTCDATETIME()) AS t;

    -- The base of a line is the difference of two rounded sums. So each is right to the kopeck, and all of them
    -- together are what the takings of the day are without VAT.
    WITH RunningSum AS
    (
        SELECT
            Day, ItemNo, VatRate, PieceAmount, Quantity, Amount, Description, TariffNo, IsImported, UnitName, UnitCode,
            BenefitCode,
            SUM(Amount) OVER
                (PARTITION BY Day, VatRate ORDER BY ItemNo, PieceAmount ROWS UNBOUNDED PRECEDING) AS SoFar
        FROM #Line
    )
    INSERT INTO vat.InvoiceLine
    (
        InvoiceId, Position, ItemNo, Description, TariffNo, IsImported, UnitName, UnitCode, Quantity, UnitPrice,
        RateCode, BenefitCode, Amount, BaseAmount, VatAmount
    )
    SELECT
        i.InvoiceId,
        ROW_NUMBER() OVER (PARTITION BY i.InvoiceId ORDER BY s.ItemNo, s.VatRate, s.PieceAmount),
        s.ItemNo,
        s.Description,
        s.TariffNo,
        s.IsImported,
        s.UnitName,
        s.UnitCode,
        s.Quantity,
        b.BaseAmount / s.Quantity,
        IIF(s.VatRate = 0, 903, s.VatRate),
        s.BenefitCode,
        s.Amount,
        b.BaseAmount,
        b.BaseAmount * s.VatRate / 100
    FROM RunningSum AS s
    INNER JOIN vat.Invoice AS i ON i.Day = s.Day AND i.IsExempt = IIF(s.VatRate = 0, 1, 0)
    CROSS APPLY
        (
            SELECT
                CAST(s.SoFar * 100 / (100 + s.VatRate) AS decimal(19, 2))
                - CAST((s.SoFar - s.Amount) * 100 / (100 + s.VatRate) AS decimal(19, 2)) AS BaseAmount
        ) AS b;

    COMMIT TRANSACTION;

    -- A receipt can still come after that: from a till that nobody had entered in till.Register, or one whose clock was
    -- wrong.
    WITH ReceiptsNow AS
    (
        SELECT g.Day, SUM(g.Amount) AS Amount
        FROM
            (
                SELECT l.Day, SUM(l.Amount) AS Amount
                FROM till.SoldLine AS l
                INNER JOIN #Day AS d ON d.Day = l.Day
                WHERE l.SoldOn = l.Day AND d.WasMade = 1
                GROUP BY l.Day, l.ItemNo, l.VatRate
                HAVING SUM(l.Quantity) <> 0
            ) AS g
        GROUP BY g.Day
    ),
    Total AS
    (
        SELECT *, SUM(Takings) OVER (PARTITION BY Day) AS TakingsOfDay
        FROM vat.InvoiceTotals(@FirstDay, @LastDay)
    )
    SELECT
        d.Day,
        CASE
            WHEN d.WasMade = 1 THEN IIF(n.Amount = t.TakingsOfDay, 'made before', 'receipts changed')
            WHEN d.Problem IS NOT NULL THEN 'waits'
            WHEN t.InvoiceId IS NULL THEN 'nothing sold'
            ELSE 'made'
        END AS State,
        t.InvoiceId,
        t.InvoiceNo,
        t.IsExempt,
        t.Lines,
        t.Takings,
        t.BaseAmount,
        t.VatAmount,
        t.Difference,
        t.VatOnZReports,
        r.LastDay AS RegisterBy,
        CASE WHEN d.WasMade = 0 THEN d.Problem END AS WaitsFor,
        n.Amount - t.TakingsOfDay AS ComeSince  -- the takings of receipts that came too late for the invoices
    FROM #Day AS d
    CROSS APPLY vat.RegisterBy(d.Day) AS r
    LEFT JOIN Total AS t ON t.Day = d.Day
    LEFT JOIN ReceiptsNow AS n ON n.Day = d.Day
    ORDER BY d.Day, t.IsExempt
    OPTION (RECOMPILE);
END;
GO

-- Everything that goes into the file of one invoice: its head, and then its lines.
CREATE OR ALTER PROCEDURE vat.ReadInvoice
    @InvoiceId  int
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM vat.Invoice WHERE InvoiceId = @InvoiceId)
    BEGIN;
        THROW 60003, 'There is no such tax invoice.', 1;
    END;
    IF NOT EXISTS (SELECT 1 FROM nav.[Company Information]) OR NOT EXISTS (SELECT 1 FROM vat.Signer)
    BEGIN;
        THROW 60004, 'Fill in the Company Information in Navision, and vat.Signer.', 1;
    END;

    SELECT
        i.Day,
        i.InvoiceNo,
        i.IsExempt,
        i.MadeOn,
        c.[Registration No_] AS CompanyNo,
        c.[VAT Registration No_] AS VatNo,
        c.[Name] AS CompanyName,
        s.TaxOfficeCode,
        s.Name AS SignerName,
        s.PersonalTaxNo AS SignerTaxNo,
        (
            SELECT STRING_AGG(b.LegalBasis, N'; ') WITHIN GROUP (ORDER BY b.LegalBasis)
            FROM
                (
                    SELECT DISTINCT x.LegalBasis
                    FROM vat.InvoiceLine AS l
                    INNER JOIN vat.Exemption AS x ON x.BenefitCode = l.BenefitCode
                    WHERE l.InvoiceId = i.InvoiceId
                ) AS b
        ) AS LegalBasis
    FROM vat.Invoice AS i
    CROSS JOIN nav.[Company Information] AS c
    CROSS JOIN vat.Signer AS s
    WHERE i.InvoiceId = @InvoiceId;

    SELECT
        Position, Description, TariffNo, IsImported, UnitName, UnitCode, Quantity, UnitPrice, RateCode, BenefitCode,
        BaseAmount, VatAmount
    FROM vat.InvoiceLine
    WHERE InvoiceId = @InvoiceId
    ORDER BY Position;
END;
GO
