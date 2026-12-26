-- What the accountants' program has to know: the stores, the vendors, the goods that came from them, and what every
-- store sold on every day. Each is one XML element (accounting/schemas/exchange.xsd describes them).
--
-- Brings bas.Document up to date. New entries in Navision's ledger say which documents to look at again, and one is
-- only sent again when it reads differently then. The sales of a day come once its tax invoice is made, because the
-- VAT of the stores has to be that of the invoice.
CREATE OR ALTER PROCEDURE bas.RegisterChanges
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @BeginsOn date, @LastValueEntryNo int, @FirstDay date, @LastDay date;
    SELECT @BeginsOn = BeginsOn, @LastValueEntryNo = LastValueEntryNo FROM bas.Exchange;
    DECLARE @NewestEntryNo int = COALESCE((SELECT MAX([Entry No_]) FROM nav.[Value Entry]), 0);

    CREATE TABLE #Current
    (
        Kind         varchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        DocumentKey  nvarchar(40)   COLLATE DATABASE_DEFAULT NOT NULL,
        Day          date           NULL,
        Content      nvarchar(max)  COLLATE DATABASE_DEFAULT NOT NULL,
        PRIMARY KEY (Kind, DocumentKey)
    );
    CREATE TABLE #Day (Day date NOT NULL PRIMARY KEY);
    CREATE TABLE #Receipt (DocumentNo nvarchar(20) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY);
    CREATE TABLE #Takings
    (
        LocationCode  nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        Day           date            NOT NULL,
        CategoryCode  nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        VatRate       decimal(5, 2)   NOT NULL,
        SoldOn        date            NOT NULL,
        Amount        decimal(19, 2)  NOT NULL,
        INDEX IX_Takings CLUSTERED (LocationCode, Day)
    );
    CREATE TABLE #Cost
    (
        LocationCode  nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        Day           date            NOT NULL,
        CategoryCode  nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        Amount        decimal(19, 2)  NOT NULL,
        PRIMARY KEY (LocationCode, Day, CategoryCode)
    );

    INSERT INTO #Current (Kind, DocumentKey, Content)
    SELECT 'Store', l.[Code], (SELECT l.[Code] AS [@Code], l.[Name] AS [@Name] FOR XML PATH('Store'))
    FROM nav.[Location] AS l
    WHERE l.[Use As In-Transit] = 0
    UNION ALL
    SELECT 'Vendor', v.[No_], (SELECT v.[No_] AS [@Code], v.[Name] AS [@Name] FOR XML PATH('Vendor'))
    FROM nav.[Vendor] AS v;

    -- A later entry may change the cost of what was received or sold long ago.
    SELECT v.[Item Ledger Entry No_] AS ItemLedgerEntryNo, v.[Item Ledger Entry Type] AS EntryType,
        CAST(v.[Posting Date] AS date) AS Day
    INTO #New
    FROM nav.[Value Entry] AS v
    WHERE
        v.[Entry No_] > @LastValueEntryNo
        AND v.[Entry No_] <= @NewestEntryNo
        AND v.[Item Ledger Entry Type] IN (0, 1)
        AND v.[Posting Date] >= @BeginsOn
    OPTION (RECOMPILE);  -- mostly these are a few of millions

    INSERT INTO #Receipt (DocumentNo)
    SELECT DISTINCT e.[Document No_]
    FROM #New AS n
    INNER JOIN nav.[Item Ledger Entry] AS e ON e.[Entry No_] = n.ItemLedgerEntryNo
    WHERE n.EntryType = 0;

    INSERT INTO #Day (Day)
    SELECT i.Day
    FROM vat.Invoice AS i
    WHERE
        i.Day >= @BeginsOn
        AND
        (
            EXISTS (SELECT 1 FROM #New AS n WHERE n.EntryType = 1 AND n.Day = i.Day)
            OR NOT EXISTS (SELECT 1 FROM bas.Document AS d WHERE d.Kind = 'RetailSales' AND d.Day = i.Day)
        )
    GROUP BY i.Day;
    SELECT @FirstDay = MIN(Day), @LastDay = MAX(Day) FROM #Day;

    INSERT INTO #Current (Kind, DocumentKey, Day, Content)
    SELECT
        'GoodsReceived',
        r.DocumentNo,
        h.Day,
        (
            SELECT
                r.DocumentNo AS [@No],
                h.Day AS [@Date],
                h.VendorNo AS [@Vendor],
                h.ExternalDocumentNo AS [@VendorDocument],
                (
                    SELECT
                        e.[Location Code] AS [@Store],
                        i.[Item Category Code] AS [@Category],
                        CAST(SUM(e.[Quantity]) AS decimal(15, 3)) AS [@Quantity],
                        CAST(SUM(c.Amount) AS decimal(19, 2)) AS [@Amount]
                    FROM nav.[Item Ledger Entry] AS e
                    INNER JOIN nav.[Item] AS i ON i.[No_] = e.[Item No_]
                    CROSS APPLY
                        (
                            SELECT SUM(v.[Cost Amount (Actual)]) AS Amount
                            FROM nav.[Value Entry] AS v
                            WHERE v.[Item Ledger Entry No_] = e.[Entry No_]
                        ) AS c
                    WHERE e.[Document No_] = r.DocumentNo AND e.[Entry Type] = 0
                    GROUP BY e.[Location Code], i.[Item Category Code]
                    ORDER BY e.[Location Code], i.[Item Category Code]
                    FOR XML PATH('Goods'), TYPE
                )
            FOR XML PATH('GoodsReceived')
        )
    FROM #Receipt AS r
    CROSS APPLY
        (
            SELECT TOP (1)
                CAST(e.[Posting Date] AS date) AS Day,
                e.[Source No_] AS VendorNo,
                NULLIF(e.[External Document No_], N'') AS ExternalDocumentNo
            FROM nav.[Item Ledger Entry] AS e
            WHERE e.[Document No_] = r.DocumentNo AND e.[Entry Type] = 0
            ORDER BY e.[Entry No_]
        ) AS h;

    INSERT INTO #Takings (LocationCode, Day, CategoryCode, VatRate, SoldOn, Amount)
    SELECT s.LocationCode, s.Day, i.[Item Category Code], s.VatRate, s.SoldOn, SUM(s.Amount)
    FROM till.SoldLine AS s
    INNER JOIN #Day AS d ON d.Day = s.Day
    INNER JOIN nav.[Item] AS i ON i.[No_] = s.ItemNo
    WHERE s.Day >= @FirstDay AND s.Day <= @LastDay
    GROUP BY s.LocationCode, s.Day, i.[Item Category Code], s.VatRate, s.SoldOn
    OPTION (RECOMPILE);

    INSERT INTO #Cost (LocationCode, Day, CategoryCode, Amount)
    SELECT v.[Location Code], d.Day, i.[Item Category Code], -SUM(v.[Cost Amount])
    FROM nav.[Value Entry Totals] AS v
    INNER JOIN #Day AS d ON d.Day = CAST(v.[Posting Date] AS date)
    INNER JOIN nav.[Item] AS i ON i.[No_] = v.[Item No_]
    WHERE
        v.[Item Ledger Entry Type] = 1
        AND v.[Posting Date] >= @FirstDay
        AND v.[Posting Date] < DATEADD(DAY, 1, @LastDay)
    GROUP BY v.[Location Code], d.Day, i.[Item Category Code]
    OPTION (RECOMPILE, MAXDOP 4);

    -- The VAT of a day's invoice, divided among the stores by what they sold. Each share is the difference of two
    -- rounded sums, so that they make the invoice to the kopeck.
    WITH OfStore AS
    (
        SELECT LocationCode, Day, VatRate, SUM(Amount) AS Amount
        FROM #Takings
        WHERE SoldOn = Day
        GROUP BY LocationCode, Day, VatRate
    ),
    RunningSum AS
    (
        SELECT
            LocationCode, Day, VatRate, Amount,
            SUM(Amount) OVER (PARTITION BY Day, VatRate ORDER BY LocationCode ROWS UNBOUNDED PRECEDING) AS SoFar,
            SUM(Amount) OVER (PARTITION BY Day, VatRate) AS OfAll
        FROM OfStore
    ),
    OfInvoice AS
    (
        SELECT i.Day, l.RateCode, CAST(SUM(l.VatAmount) AS decimal(19, 2)) AS VatAmount
        FROM vat.Invoice AS i
        INNER JOIN vat.InvoiceLine AS l ON l.InvoiceId = i.InvoiceId
        INNER JOIN #Day AS d ON d.Day = i.Day
        WHERE i.IsExempt = 0
        GROUP BY i.Day, l.RateCode
    )
    SELECT
        s.LocationCode,
        s.Day,
        s.VatRate,
        s.Amount,
        CAST(COALESCE(i.VatAmount * s.SoFar / NULLIF(s.OfAll, 0), 0) AS decimal(19, 2))
        - CAST(COALESCE(i.VatAmount * (s.SoFar - s.Amount) / NULLIF(s.OfAll, 0), 0) AS decimal(19, 2)) AS VatAmount
    INTO #Vat
    FROM RunningSum AS s
    LEFT JOIN OfInvoice AS i ON i.Day = s.Day AND i.RateCode = s.VatRate;

    WITH StoreDay AS
    (
        SELECT LocationCode, Day FROM #Takings
        UNION
        SELECT LocationCode, Day FROM #Cost
    ),
    Paid AS
    (
        SELECT
            r.LocationCode, r.Day, SUM(r.CashAmount) AS CashAmount, SUM(r.CardAmount) AS CardAmount,
            SUM(r.Rounding) AS Rounding
        FROM till.ValidReceipt AS r
        INNER JOIN #Day AS d ON d.Day = r.Day
        GROUP BY r.LocationCode, r.Day
    )
    INSERT INTO #Current (Kind, DocumentKey, Day, Content)
    SELECT
        'RetailSales',
        CONCAT(s.LocationCode, N' ', s.Day),
        s.Day,
        (
            SELECT
                s.LocationCode AS [@Store],
                s.Day AS [@Date],
                CAST(COALESCE(p.CashAmount, 0) AS decimal(19, 2)) AS [@Cash],
                CAST(COALESCE(p.CardAmount, 0) AS decimal(19, 2)) AS [@Card],
                CAST(COALESCE(p.Rounding, 0) AS decimal(19, 2)) AS [@Rounding],
                (
                    SELECT CAST(v.VatRate AS int) AS [@Rate], v.Amount AS [@Amount], v.VatAmount AS [@Vat]
                    FROM #Vat AS v
                    WHERE v.LocationCode = s.LocationCode AND v.Day = s.Day
                    ORDER BY v.VatRate
                    FOR XML PATH('Vat'), TYPE
                ),
                (
                    SELECT
                        COALESCE(t.CategoryCode, c.CategoryCode) AS [@Category],
                        CAST(COALESCE(t.Amount, 0) AS decimal(19, 2)) AS [@Amount],
                        CAST(COALESCE(c.Amount, 0) AS decimal(19, 2)) AS [@Cost]
                    FROM
                        (
                            SELECT CategoryCode, SUM(Amount) AS Amount
                            FROM #Takings
                            WHERE LocationCode = s.LocationCode AND Day = s.Day AND SoldOn = Day
                            GROUP BY CategoryCode
                        ) AS t
                    FULL JOIN
                        (
                            SELECT CategoryCode, Amount
                            FROM #Cost
                            WHERE LocationCode = s.LocationCode AND Day = s.Day
                        ) AS c ON c.CategoryCode = t.CategoryCode
                    ORDER BY COALESCE(t.CategoryCode, c.CategoryCode)
                    FOR XML PATH('Goods'), TYPE
                ),
                (
                    SELECT
                        t.SoldOn AS [@SoldOn],
                        CAST(t.VatRate AS int) AS [@Rate],
                        CAST(-SUM(t.Amount) AS decimal(19, 2)) AS [@Amount]
                    FROM #Takings AS t
                    WHERE t.LocationCode = s.LocationCode AND t.Day = s.Day AND t.SoldOn <> t.Day
                    GROUP BY t.SoldOn, t.VatRate
                    ORDER BY t.SoldOn, t.VatRate
                    FOR XML PATH('Returned'), TYPE
                )
            FOR XML PATH('RetailSales')
        )
    FROM StoreDay AS s
    LEFT JOIN Paid AS p ON p.LocationCode = s.LocationCode AND p.Day = s.Day;

    -- What reads as before keeps its place in the exchange.
    UPDATE d
    SET
        d.Day = c.Day,
        d.Content = c.Content,
        d.ChangedAt = SYSUTCDATETIME(),
        d.FirstSentIn = NULL,
        d.IsConfirmed = 0,
        d.RefusedBecause = NULL
    FROM bas.Document AS d
    INNER JOIN #Current AS c ON c.Kind = d.Kind AND c.DocumentKey = d.DocumentKey
    WHERE c.Content COLLATE Latin1_General_100_BIN2 <> d.Content;

    INSERT INTO bas.Document (Kind, DocumentKey, Day, Content)
    SELECT c.Kind, c.DocumentKey, c.Day, c.Content
    FROM #Current AS c
    WHERE NOT EXISTS (SELECT 1 FROM bas.Document AS d WHERE d.Kind = c.Kind AND d.DocumentKey = c.DocumentKey);

    UPDATE bas.Exchange SET LastValueEntryNo = @NewestEntryNo;
END;
GO

-- Everything that BAS has to know, and how far each piece has got.
CREATE OR ALTER PROCEDURE bas.ListDocuments
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        Kind,
        DocumentKey,
        Day,
        CASE
            WHEN IsConfirmed = 1 THEN 'BAS has it'
            WHEN RefusedBecause IS NOT NULL THEN 'refused'
            WHEN FirstSentIn IS NOT NULL THEN 'sent'
            ELSE 'not sent yet'
        END AS State,
        RefusedBecause,
        Content
    FROM bas.Document
    ORDER BY Kind, Day, DocumentKey;
END;
GO
