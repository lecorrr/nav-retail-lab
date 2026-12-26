-- What the program in a store calls with the documents of one of its tills. The package is an XML file with documents
-- as the tax service defines them (check01.xsd and zrep01.xsd), one after the other:
--
-- <?xml version="1.0" encoding="windows-1251"?>
-- <Documents><CHECK>...</CHECK><CHECK>...</CHECK><ZREP>...</ZREP></Documents>
--
-- Documents may come in any order, in any number of packages, and as often as the program likes. Each is stored once.
-- A package is stored as a whole or not at all.
CREATE OR ALTER PROCEDURE till.TakeDocuments
    @Package  varbinary(max),
    @New      int = NULL OUTPUT,  -- documents that were not here yet
    @Known    int = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @Xml xml = CONVERT(xml, @Package);
    DECLARE @RegisterNo bigint, @LastRegisterNo bigint, @Lock nvarchar(50), @LockResult int, @Problem nvarchar(400);

    CREATE TABLE #Document
    (
        RegisterNo   bigint         NOT NULL,
        DocumentNo   int            NOT NULL,
        Kind         varchar(10)    COLLATE DATABASE_DEFAULT NULL,  -- null for what a shop does not issue
        IsReturn     bit            NOT NULL,
        IssuedAt     datetime2(0)   NOT NULL,
        SoldOn       date           NULL,
        Content      xml            NOT NULL,
        ContentHash  binary(32)     NOT NULL
    );

    INSERT INTO #Document (RegisterNo, DocumentNo, Kind, IsReturn, IssuedAt, SoldOn, Content, ContentHash)
    SELECT
        h.RegisterNo,
        h.DocumentNo,
        CASE
            WHEN h.Element = 'ZREP' THEN 'Z report'
            WHEN h.DocType = 0 AND h.DocSubtype IN (0, 1) THEN 'receipt'
            WHEN h.DocType = 0 AND h.DocSubtype = 5 THEN 'cancel'
            WHEN h.DocType = 0 AND h.DocSubtype IN (2, 3, 4) THEN 'note'  -- cash put into the till or taken out
            WHEN h.DocType BETWEEN 100 AND 103 THEN 'note'  -- a shift, or work without a connection, begins or ends
        END,
        CASE WHEN h.DocType = 0 AND h.DocSubtype = 1 THEN 1 ELSE 0 END,
        DATETIME2FROMPARTS
        (
            SUBSTRING(h.OrderDate, 5, 4), SUBSTRING(h.OrderDate, 3, 2), SUBSTRING(h.OrderDate, 1, 2),
            SUBSTRING(h.OrderTime, 1, 2), SUBSTRING(h.OrderTime, 3, 2), SUBSTRING(h.OrderTime, 5, 2), 0, 0
        ),
        DATEFROMPARTS(SUBSTRING(h.SaleDate, 5, 4), SUBSTRING(h.SaleDate, 3, 2), SUBSTRING(h.SaleDate, 1, 2)),
        h.Content,
        HASHBYTES('SHA2_256', CAST(h.Content AS nvarchar(max)))
    FROM @Xml.nodes('/Documents/*') AS d (Doc)
    CROSS APPLY
        (
            SELECT
                d.Doc.value('local-name(.)', 'varchar(10)') AS Element,
                d.Doc.value('(*[1]/CASHREGISTERNUM/text())[1]', 'bigint') AS RegisterNo,
                d.Doc.value('(*[1]/ORDERNUM/text())[1]', 'int') AS DocumentNo,
                d.Doc.value('(*[1]/ORDERDATE/text())[1]', 'char(8)') AS OrderDate,
                d.Doc.value('(*[1]/ORDERTIME/text())[1]', 'char(6)') AS OrderTime,
                d.Doc.value('(CHECKHEAD/DOCTYPE/text())[1]', 'int') AS DocType,
                COALESCE(d.Doc.value('(CHECKHEAD/DOCSUBTYPE/text())[1]', 'int'), 0) AS DocSubtype,
                d.Doc.value('(CHECKHEAD/ORDERRETDATE/text())[1]', 'char(8)') AS SaleDate,
                d.Doc.query('.') AS Content
        ) AS h;

    SELECT @RegisterNo = MIN(RegisterNo), @LastRegisterNo = MAX(RegisterNo) FROM #Document;

    IF @RegisterNo IS NULL OR @RegisterNo <> @LastRegisterNo
    BEGIN;
        THROW 59001, 'A package has the documents of one till, and at least one.', 1;
    END;
    IF NOT EXISTS (SELECT 1 FROM till.Register WHERE RegisterNo = @RegisterNo)
    BEGIN
        SET @Problem = CONCAT(N'There is no till with the number ', @RegisterNo, N' in till.Register.');
        THROW 59002, @Problem, 1;
    END;

    SELECT TOP (1) @Problem = CONCAT(
        N'Document ', DocumentNo, N' of till ', @RegisterNo,
        IIF(Kind IS NULL, N' is of a kind that no shop issues.', N' is a return without the day of the sale.')
    )
    FROM #Document
    WHERE Kind IS NULL OR (IsReturn = 1 AND SoldOn IS NULL)
    ORDER BY DocumentNo;
    IF @Problem IS NOT NULL
    BEGIN;
        THROW 59003, @Problem, 1;
    END;

    BEGIN TRANSACTION;

    -- The same package may come over two connections at once, when a till does not get an answer.
    SET @Lock = CONCAT(N'till.TakeDocuments ', @RegisterNo);
    EXEC @LockResult = sys.sp_getapplock
        @Resource = @Lock, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 30000;
    IF @LockResult < 0
    BEGIN;
        THROW 59004, 'Another package from this till is being stored. Send this one again.', 1;
    END;

    -- A till never uses a number twice. If one seems to, one of the two documents is not what it says.
    SELECT TOP (1) @Problem = CONCAT(
        N'Document ', d.DocumentNo, N' of till ', @RegisterNo, N' has come before, and said something else.'
    )
    FROM #Document AS d
    WHERE
        EXISTS
            (
                SELECT 1
                FROM till.Document AS k
                WHERE k.RegisterNo = d.RegisterNo AND k.DocumentNo = d.DocumentNo AND k.ContentHash <> d.ContentHash
            )
        OR EXISTS (SELECT 1 FROM #Document AS o WHERE o.DocumentNo = d.DocumentNo AND o.ContentHash <> d.ContentHash)
    ORDER BY d.DocumentNo;
    IF @Problem IS NOT NULL
    BEGIN;
        THROW 59005, @Problem, 1;
    END;

    SET @Known = (SELECT COUNT(*) FROM #Document);

    DELETE FROM d
    FROM
        (
            SELECT DocumentNo, ROW_NUMBER() OVER (PARTITION BY DocumentNo ORDER BY DocumentNo) AS Place
            FROM #Document
        ) AS d
    WHERE
        d.Place > 1
        OR EXISTS (SELECT 1 FROM till.Document AS k WHERE k.RegisterNo = @RegisterNo AND k.DocumentNo = d.DocumentNo);

    INSERT INTO till.Document (RegisterNo, DocumentNo, Kind, IssuedAt, ContentHash)
    SELECT RegisterNo, DocumentNo, Kind, IssuedAt, ContentHash
    FROM #Document;
    SELECT @New = @@ROWCOUNT, @Known -= @@ROWCOUNT;

    SELECT
        d.DocumentNo,
        r.Line.value('@ROWNUM', 'int') AS Position,
        r.Line.value('(CODE/text())[1]', 'nvarchar(20)') AS ItemNo,
        r.Line.value('(AMOUNT/text())[1]', 'decimal(15, 3)') AS Quantity,
        r.Line.value('(COST/text())[1]', 'decimal(19, 2)')
        - COALESCE(r.Line.value('(DISCOUNTSUM/text())[1]', 'decimal(19, 2)'), 0) AS Amount,
        COALESCE(r.Line.value('(LETTERS/text())[1]', 'nvarchar(15)'), N'') AS TaxLetters
    INTO #Line
    FROM #Document AS d
    CROSS APPLY d.Content.nodes('/CHECK/CHECKBODY/ROW') AS r (Line)
    WHERE d.Kind = 'receipt';

    SELECT
        d.DocumentNo,
        r.Tax.value('(LETTER/text())[1]', 'nvarchar(1)') AS TaxLetter,
        r.Tax.value('(PRC/text())[1]', 'decimal(5, 2)') AS VatRate
    INTO #Tax
    FROM #Document AS d
    CROSS APPLY d.Content.nodes('/CHECK/CHECKTAX/ROW[TYPE = 0]') AS r (Tax)
    WHERE d.Kind = 'receipt';

    SELECT
        d.DocumentNo,
        r.Pay.value('(PAYFORMCD/text())[1]', 'int') AS PaymentCode,
        r.Pay.value('(SUM/text())[1]', 'decimal(19, 2)') AS Amount
    INTO #Payment
    FROM #Document AS d
    CROSS APPLY d.Content.nodes('/CHECK/CHECKPAY/ROW') AS r (Pay)
    WHERE d.Kind = 'receipt';

    -- SUM is what the customer paid, and NORNDSUM what the goods cost. The second is only there when they differ.
    SELECT
        d.DocumentNo,
        d.IsReturn,
        COALESCE(d.SoldOn, CAST(d.IssuedAt AS date)) AS SoldOn,
        t.Amount,
        t.Paid - t.Amount AS Rounding,
        COALESCE(p.Cash, 0) AS CashAmount,
        COALESCE(p.Card, 0) AS CardAmount
    INTO #Receipt
    FROM #Document AS d
    CROSS APPLY
        (
            SELECT
                d.Content.value('(/CHECK/CHECKTOTAL/SUM/text())[1]', 'decimal(19, 2)') AS Paid,
                d.Content.value(
                    '(/CHECK/CHECKTOTAL/NORNDSUM/text(), /CHECK/CHECKTOTAL/SUM/text())[1]', 'decimal(19, 2)'
                ) AS Amount
        ) AS t
    OUTER APPLY
        (
            SELECT
                SUM(CASE WHEN p.PaymentCode = 0 THEN p.Amount ELSE 0 END) AS Cash,
                SUM(CASE WHEN p.PaymentCode = 0 THEN 0 ELSE p.Amount END) AS Card
            FROM #Payment AS p
            WHERE p.DocumentNo = d.DocumentNo
        ) AS p
    WHERE d.Kind = 'receipt';

    SELECT TOP (1) @Problem = CONCAT(
        N'Receipt ', r.DocumentNo, N' of till ', @RegisterNo, N' does not add up: its lines make ', l.Amount,
        N', its total is ', r.Amount, N', and ', r.CashAmount + r.CardAmount, N' was paid.'
    )
    FROM #Receipt AS r
    CROSS APPLY (SELECT COALESCE(SUM(l.Amount), 0) AS Amount FROM #Line AS l WHERE l.DocumentNo = r.DocumentNo) AS l
    WHERE l.Amount <> r.Amount OR r.CashAmount + r.CardAmount <> r.Amount + r.Rounding
    ORDER BY r.DocumentNo;
    IF @Problem IS NOT NULL
    BEGIN;
        THROW 59006, @Problem, 1;
    END;

    INSERT INTO till.Receipt (RegisterNo, DocumentNo, IsReturn, SoldOn, Amount, Rounding, CashAmount, CardAmount)
    SELECT @RegisterNo, DocumentNo, IsReturn, SoldOn, Amount, Rounding, CashAmount, CardAmount
    FROM #Receipt;

    INSERT INTO till.ReceiptLine (RegisterNo, DocumentNo, Position, ItemNo, Quantity, Amount, VatRate)
    SELECT @RegisterNo, l.DocumentNo, l.Position, l.ItemNo, l.Quantity, l.Amount, COALESCE(t.VatRate, 0)
    FROM #Line AS l
    OUTER APPLY
        (
            SELECT TOP (1) t.VatRate
            FROM #Tax AS t
            WHERE t.DocumentNo = l.DocumentNo AND CHARINDEX(t.TaxLetter, l.TaxLetters) > 0
            ORDER BY t.TaxLetter
        ) AS t;

    WITH Part AS
    (
        SELECT
            d.DocumentNo,
            r.Part.value('local-name(.)', 'varchar(10)') AS Element,
            r.Part.value('(ORDERSCNT/text())[1]', 'int') AS Receipts,
            r.Part.value('(SUM/text())[1]', 'decimal(19, 2)') AS Paid,
            r.Part.value('(NORNDSUM/text(), SUM/text())[1]', 'decimal(19, 2)') AS Amount,
            v.Vat
        FROM #Document AS d
        CROSS APPLY d.Content.nodes('/ZREP/ZREPREALIZ, /ZREP/ZREPRETURN') AS r (Part)
        OUTER APPLY
            (
                SELECT SUM(x.Tax.value('(SUM/text())[1]', 'decimal(19, 2)')) AS Vat
                FROM r.Part.nodes('TAXES/ROW[TYPE = 0]') AS x (Tax)
            ) AS v
        WHERE d.Kind = 'Z report'
    )
    INSERT INTO till.ZReport
    (
        RegisterNo, DocumentNo, SalesCount, SalesAmount, SalesRounding, SalesVat, ReturnsCount, ReturnsAmount,
        ReturnsRounding, ReturnsVat
    )
    SELECT
        @RegisterNo,
        d.DocumentNo,
        COALESCE(s.Receipts, 0), COALESCE(s.Amount, 0), COALESCE(s.Paid - s.Amount, 0), COALESCE(s.Vat, 0),
        COALESCE(b.Receipts, 0), COALESCE(b.Amount, 0), COALESCE(b.Paid - b.Amount, 0), COALESCE(b.Vat, 0)
    FROM #Document AS d
    LEFT JOIN Part AS s ON s.DocumentNo = d.DocumentNo AND s.Element = 'ZREPREALIZ'
    LEFT JOIN Part AS b ON b.DocumentNo = d.DocumentNo AND b.Element = 'ZREPRETURN'
    WHERE d.Kind = 'Z report';

    COMMIT TRANSACTION;
END;
GO

GRANT EXECUTE ON till.TakeDocuments TO Till;
GO
