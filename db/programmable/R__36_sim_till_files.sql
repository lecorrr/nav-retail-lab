-- Writes what the tills issued as documents of the tax service (check01.xsd and zrep01.xsd), and those of a till and a
-- day into one file. Everything here is sold with 20% VAT, which the tills call "А". Works on the temporary tables of
-- sim.CreateReceipts.
CREATE OR ALTER PROCEDURE sim.WriteTillFiles
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    CREATE TABLE #Xml
    (
        RegisterNo  bigint         NOT NULL,
        DocumentNo  int            NOT NULL,
        Content     nvarchar(max)  COLLATE DATABASE_DEFAULT NOT NULL,
        PRIMARY KEY (RegisterNo, DocumentNo)
    );

    -- The parts of a head that every document has.
    SELECT
        d.RegisterNo,
        d.DocumentNo,
        d.Kind,
        d.Day,
        d.VisitId,
        CAST(SUBSTRING(f.Digest, 1, 16) AS uniqueidentifier) AS Uid,
        CONVERT(varchar(10), SUBSTRING(f.Digest, 17, 5), 2) AS FiscalNo,
        c.[Registration No_] AS CompanyNo,
        c.[VAT Registration No_] AS VatNo,
        c.[Name] AS CompanyName,
        l.[Name] AS StoreName,
        l.[City] AS Address,
        CONVERT(char(8), REPLACE(CONVERT(char(10), d.IssuedAt, 104), '.', '')) AS IssuedOn,
        REPLACE(CONVERT(char(8), d.IssuedAt, 108), ':', '') AS IssuedAt,
        g.DeskNo,
        CONCAT(N'Касир ', g.LocationCode, N'-', g.DeskNo) AS Cashier
    INTO #Head
    FROM #Document AS d
    INNER JOIN till.Register AS g ON g.RegisterNo = d.RegisterNo
    INNER JOIN nav.[Location] AS l ON l.[Code] = g.LocationCode
    CROSS JOIN nav.[Company Information] AS c
    CROSS APPLY (SELECT HASHBYTES('SHA2_256', CONCAT(d.RegisterNo, N'|', d.DocumentNo)) AS Digest) AS f;

    CREATE UNIQUE CLUSTERED INDEX IX_Head ON #Head (RegisterNo, DocumentNo);
    CREATE NONCLUSTERED INDEX IX_Head_VisitId ON #Head (VisitId, Kind) INCLUDE (FiscalNo);

    INSERT INTO #Xml (RegisterNo, DocumentNo, Content)
    SELECT
        h.RegisterNo,
        h.DocumentNo,
        (
            SELECT
                k.DocType AS [CHECKHEAD/DOCTYPE],
                k.DocSubtype AS [CHECKHEAD/DOCSUBTYPE],
                h.Uid AS [CHECKHEAD/UID],
                h.CompanyNo AS [CHECKHEAD/TIN],
                h.VatNo AS [CHECKHEAD/IPN],
                h.CompanyName AS [CHECKHEAD/ORGNM],
                h.StoreName AS [CHECKHEAD/POINTNM],
                h.Address AS [CHECKHEAD/POINTADDR],
                h.IssuedOn AS [CHECKHEAD/ORDERDATE],
                h.IssuedAt AS [CHECKHEAD/ORDERTIME],
                h.DocumentNo AS [CHECKHEAD/ORDERNUM],
                h.DeskNo AS [CHECKHEAD/CASHDESKNUM],
                h.RegisterNo AS [CHECKHEAD/CASHREGISTERNUM],
                IIF(h.Kind = 'return', h.IssuedOn, NULL) AS [CHECKHEAD/ORDERRETDATE],
                IIF(h.Kind = 'return', s.FiscalNo, NULL) AS [CHECKHEAD/ORDERRETNUM],
                IIF(h.Kind = 'cancel', s.FiscalNo, NULL) AS [CHECKHEAD/ORDERSTORNUM],
                h.Cashier AS [CHECKHEAD/CASHIER],
                1 AS [CHECKHEAD/VER],
                h.FiscalNo AS [CHECKHEAD/ORDERTAXNUM],
                t.Paid AS [CHECKTOTAL/SUM],
                NULLIF(t.Amount - t.Paid, 0) AS [CHECKTOTAL/RNDSUM],
                IIF(t.Amount <> t.Paid, t.Amount, NULL) AS [CHECKTOTAL/NORNDSUM],
                NULLIF(t.FullAmount - t.Amount, 0) AS [CHECKTOTAL/DISCOUNTSUM],
                (
                    SELECT
                        1 AS [@ROWNUM],
                        CAST(t.PaysByCard AS int) AS [PAYFORMCD],
                        IIF(t.PaysByCard = 1, N'БАНКІВСЬКА КАРТКА', N'ГОТІВКА') AS [PAYFORMNM],
                        t.Paid AS [SUM]
                    WHERE t.Paid IS NOT NULL
                    FOR XML PATH('ROW'), ROOT('CHECKPAY'), TYPE
                ),
                (
                    SELECT
                        1 AS [@ROWNUM],
                        0 AS [TYPE],
                        N'ПДВ' AS [NAME],
                        N'А' AS [LETTER],
                        '20.00' AS [PRC],
                        t.FullAmount AS [TURNOVER],
                        IIF(t.FullAmount <> t.Amount, t.Amount, NULL) AS [SOURCESUM],
                        t.Vat AS [SUM]
                    WHERE t.Paid IS NOT NULL
                    FOR XML PATH('ROW'), ROOT('CHECKTAX'), TYPE
                ),
                (
                    SELECT
                        l.Position AS [@ROWNUM],
                        l.ItemNo AS [CODE],
                        i.[Tariff No_] AS [UKTZED],
                        i.[Description] AS [NAME],
                        2009 AS [UNITCD],
                        N'шт' AS [UNITNM],
                        CAST(l.Pieces AS decimal(15, 3)) AS [AMOUNT],
                        l.UnitPrice AS [PRICE],
                        N'А' AS [LETTERS],
                        l.FullAmount AS [COST],
                        NULLIF(l.FullAmount - l.Amount, 0) AS [DISCOUNTSUM]
                    FROM #Line AS l
                    INNER JOIN nav.[Item] AS i ON i.[No_] = l.ItemNo
                    WHERE l.RegisterNo = h.RegisterNo AND l.DocumentNo = h.DocumentNo
                    ORDER BY l.Position
                    FOR XML PATH('ROW'), ROOT('CHECKBODY'), TYPE
                )
            FOR XML PATH('CHECK')
        )
    FROM #Head AS h
    INNER JOIN
        (VALUES ('open', 100, NULL), ('sale', 0, 0), ('return', 0, 1), ('cancel', 0, 5), ('close', 101, NULL))
        AS k (Kind, DocType, DocSubtype) ON k.Kind = h.Kind
    LEFT JOIN #Total AS t ON t.RegisterNo = h.RegisterNo AND t.DocumentNo = h.DocumentNo
    -- The receipt that something comes back from, or that is taken back.
    OUTER APPLY
        (
            SELECT TOP (1) o.FiscalNo
            FROM #Head AS o
            WHERE o.VisitId = h.VisitId AND o.Kind = 'sale' AND o.DocumentNo < h.DocumentNo
            ORDER BY o.DocumentNo DESC
        ) AS s;

    -- What a Z report says about the sales of a shift, and then the same about what came back.
    SELECT
        p.RegisterNo,
        p.Day,
        p.IsReturn,
        (
            SELECT
                p.Paid AS [SUM],
                NULLIF(p.Amount - p.Paid, 0) AS [RNDSUM],
                IIF(p.Amount <> p.Paid, p.Amount, NULL) AS [NORNDSUM],
                p.Receipts AS [ORDERSCNT],
                (
                    SELECT
                        ROW_NUMBER() OVER (ORDER BY f.Code) AS [@ROWNUM],
                        f.Code AS [PAYFORMCD],
                        f.Name AS [PAYFORMNM],
                        f.Amount AS [SUM]
                    FROM (VALUES (0, N'ГОТІВКА', p.Cash), (1, N'БАНКІВСЬКА КАРТКА', p.Card)) AS f (Code, Name, Amount)
                    WHERE f.Amount > 0
                    ORDER BY f.Code
                    FOR XML PATH('ROW'), ROOT('PAYFORMS'), TYPE
                ),
                (
                    SELECT
                        1 AS [@ROWNUM],
                        0 AS [TYPE],
                        N'ПДВ' AS [NAME],
                        N'А' AS [LETTER],
                        '20.00' AS [PRC],
                        p.FullAmount AS [TURNOVER],
                        IIF(p.FullAmount <> p.Amount, p.Amount, NULL) AS [SOURCESUM],
                        p.Vat AS [SUM]
                    FOR XML PATH('ROW'), ROOT('TAXES'), TYPE
                )
            FOR XML PATH(''), TYPE
        ) AS Content
    INTO #Part
    FROM
        (
            SELECT
                t.RegisterNo, t.Day, t.IsReturn, COUNT(*) AS Receipts, SUM(t.FullAmount) AS FullAmount,
                SUM(t.Amount) AS Amount, SUM(t.Paid) AS Paid, SUM(IIF(t.PaysByCard = 1, t.Paid, 0)) AS Card,
                SUM(IIF(t.PaysByCard = 0, t.Paid, 0)) AS Cash, SUM(t.Vat) AS Vat
            FROM #Total AS t
            WHERE
                NOT EXISTS
                    (
                        SELECT 1
                        FROM #Document AS c
                        WHERE c.RegisterNo = t.RegisterNo AND c.DocumentNo = t.DocumentNo + 1 AND c.Kind = 'cancel'
                    )
            GROUP BY t.RegisterNo, t.Day, t.IsReturn
        ) AS p;

    INSERT INTO #Xml (RegisterNo, DocumentNo, Content)
    SELECT
        h.RegisterNo,
        h.DocumentNo,
        (
            SELECT
                h.Uid AS [ZREPHEAD/UID],
                h.CompanyNo AS [ZREPHEAD/TIN],
                h.VatNo AS [ZREPHEAD/IPN],
                h.CompanyName AS [ZREPHEAD/ORGNM],
                h.StoreName AS [ZREPHEAD/POINTNM],
                h.Address AS [ZREPHEAD/POINTADDR],
                h.IssuedOn AS [ZREPHEAD/ORDERDATE],
                h.IssuedAt AS [ZREPHEAD/ORDERTIME],
                h.DocumentNo AS [ZREPHEAD/ORDERNUM],
                h.DeskNo AS [ZREPHEAD/CASHDESKNUM],
                h.RegisterNo AS [ZREPHEAD/CASHREGISTERNUM],
                h.Cashier AS [ZREPHEAD/CASHIER],
                1 AS [ZREPHEAD/VER],
                h.FiscalNo AS [ZREPHEAD/ORDERTAXNUM],
                s.Content AS [ZREPREALIZ],
                r.Content AS [ZREPRETURN]
            FOR XML PATH('ZREP')
        )
    FROM #Head AS h
    LEFT JOIN #Part AS s ON s.RegisterNo = h.RegisterNo AND s.Day = h.Day AND s.IsReturn = 0
    LEFT JOIN #Part AS r ON r.RegisterNo = h.RegisterNo AND r.Day = h.Day AND r.IsReturn = 1
    WHERE h.Kind = 'Z report';

    -- The collation is there for its code page: it makes the text windows-1251.
    INSERT INTO sim.TillPackage (RegisterNo, Day, LastNo, IsLate, Content)
    SELECT
        d.RegisterNo,
        d.Day,
        MAX(d.DocumentNo),
        d.IsLate,
        CAST(CAST(CONCAT(
            N'<?xml version="1.0" encoding="windows-1251"?><Documents>',
            STRING_AGG(x.Content, N'') WITHIN GROUP (ORDER BY x.DocumentNo),
            N'</Documents>'
        ) COLLATE Cyrillic_General_CI_AS AS varchar(max)) AS varbinary(max))
    FROM #Document AS d
    INNER JOIN #Xml AS x ON x.RegisterNo = d.RegisterNo AND x.DocumentNo = d.DocumentNo
    GROUP BY d.RegisterNo, d.Day, d.IsLate
    ORDER BY d.Day, d.RegisterNo, d.IsLate;
END;
GO
