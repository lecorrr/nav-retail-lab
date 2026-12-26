-- What the stores sold, and whether everything has come. A till numbers its documents one after the other, so nobody
-- has to guess: a number that is missing is a document that has not come.

-- The receipts that were not taken back, with the amounts of a return below zero.
CREATE OR ALTER VIEW till.ValidReceipt
AS
SELECT
    g.LocationCode,
    CAST(d.IssuedAt AS date) AS Day,
    d.IssuedAt,
    r.RegisterNo,
    r.DocumentNo,
    r.IsReturn,
    r.SoldOn,
    CAST(s.Sign * r.Amount AS decimal(19, 2)) AS Amount,
    CAST(s.Sign * r.Rounding AS decimal(19, 2)) AS Rounding,
    CAST(s.Sign * r.CashAmount AS decimal(19, 2)) AS CashAmount,
    CAST(s.Sign * r.CardAmount AS decimal(19, 2)) AS CardAmount
FROM till.Receipt AS r
INNER JOIN till.Document AS d ON d.RegisterNo = r.RegisterNo AND d.DocumentNo = r.DocumentNo
INNER JOIN till.Register AS g ON g.RegisterNo = r.RegisterNo
CROSS APPLY (SELECT IIF(r.IsReturn = 1, -1, 1) AS Sign) AS s
WHERE
    NOT EXISTS
        (
            SELECT 1
            FROM till.Document AS c
            WHERE c.RegisterNo = r.RegisterNo AND c.DocumentNo = r.DocumentNo + 1 AND c.Kind = 'cancel'
        );
GO

-- What went over the counter: every line of these receipts.
CREATE OR ALTER VIEW till.SoldLine
AS
SELECT
    r.LocationCode,
    r.Day,
    r.SoldOn,
    l.ItemNo,
    l.VatRate,
    CAST(IIF(r.IsReturn = 1, -l.Quantity, l.Quantity) AS decimal(15, 3)) AS Quantity,
    CAST(IIF(r.IsReturn = 1, -l.Amount, l.Amount) AS decimal(19, 2)) AS Amount
FROM till.ValidReceipt AS r
INNER JOIN till.ReceiptLine AS l ON l.RegisterNo = r.RegisterNo AND l.DocumentNo = r.DocumentNo;
GO

-- Numbers that are missing between two documents of a till, or before the first one.
CREATE OR ALTER VIEW till.MissingNumbers
AS
SELECT
    RegisterNo,
    PreviousNo + 1 AS FirstNo,
    DocumentNo - 1 AS LastNo,
    CAST(PreviousAt AS date) AS FirstDay,
    CAST(IssuedAt AS date) AS LastDay
FROM
    (
        SELECT
            d.RegisterNo,
            d.DocumentNo,
            d.IssuedAt,
            LAG(d.DocumentNo, 1, g.LastNoBefore) OVER (PARTITION BY d.RegisterNo ORDER BY d.DocumentNo) AS PreviousNo,
            LAG(d.IssuedAt, 1, CAST(g.OpenedOn AS datetime2(0)))
                OVER (PARTITION BY d.RegisterNo ORDER BY d.DocumentNo) AS PreviousAt
        FROM till.Document AS d
        INNER JOIN till.Register AS g ON g.RegisterNo = d.RegisterNo
    ) AS n
WHERE DocumentNo > PreviousNo + 1;
GO

-- The shifts that were closed in a period or on the day after it, with what the till says in its Z report and what its
-- receipts make.
CREATE OR ALTER FUNCTION till.Shift
(
    @FirstDay  date,
    @LastDay   date
)
RETURNS TABLE
AS
RETURN
(
    SELECT
        z.RegisterNo,
        z.DocumentNo,
        COALESCE(r.FirstDay, CAST(i.IssuedAt AS date)) AS FirstDay,
        CAST(i.IssuedAt AS date) AS LastDay,
        z.SalesCount,
        z.SalesAmount,
        z.SalesRounding,
        z.SalesVat,
        z.ReturnsCount,
        z.ReturnsAmount,
        z.ReturnsRounding,
        z.ReturnsVat,
        COALESCE(r.SalesCount, 0) AS SalesCountHere,
        COALESCE(r.SalesAmount, 0) AS SalesAmountHere,
        COALESCE(r.ReturnsCount, 0) AS ReturnsCountHere,
        COALESCE(r.ReturnsAmount, 0) AS ReturnsAmountHere
    FROM till.ZReport AS z
    INNER JOIN till.Document AS i ON i.RegisterNo = z.RegisterNo AND i.DocumentNo = z.DocumentNo
    INNER JOIN
        (
            SELECT
                p.RegisterNo,
                p.DocumentNo,
                LAG(p.DocumentNo, 1, g.LastNoBefore) OVER (PARTITION BY p.RegisterNo ORDER BY p.DocumentNo) AS No
            FROM till.ZReport AS p
            INNER JOIN till.Register AS g ON g.RegisterNo = p.RegisterNo
        ) AS previous ON previous.RegisterNo = z.RegisterNo AND previous.DocumentNo = z.DocumentNo
    OUTER APPLY
        (
            SELECT
                MIN(v.Day) AS FirstDay,
                SUM(IIF(v.IsReturn = 0, 1, 0)) AS SalesCount,
                SUM(IIF(v.IsReturn = 0, v.Amount, 0)) AS SalesAmount,
                SUM(IIF(v.IsReturn = 1, 1, 0)) AS ReturnsCount,
                SUM(IIF(v.IsReturn = 1, -v.Amount, 0)) AS ReturnsAmount
            FROM till.ValidReceipt AS v
            WHERE v.RegisterNo = z.RegisterNo AND v.DocumentNo > previous.No AND v.DocumentNo < z.DocumentNo
        ) AS r
    WHERE i.IssuedAt >= @FirstDay AND i.IssuedAt < DATEADD(DAY, 2, @LastDay)
);
GO

-- Every till on every day of a period, and why its documents of that day cannot be counted on yet. No problem means
-- that all of them are here and agree with each other. A till that did not work that day has none either: the next
-- document shows that no number is missing.
CREATE OR ALTER FUNCTION till.DayOfRegister
(
    @FirstDay  date,
    @LastDay   date
)
RETURNS TABLE
AS
RETURN
(
    WITH Expected AS
    (
        SELECT g.RegisterNo, g.LocationCode, g.DeskNo, x.Day
        FROM till.Register AS g
        INNER JOIN util.Number AS n ON n.N <= DATEDIFF(DAY, @FirstDay, @LastDay) + 1
        CROSS APPLY (SELECT DATEADD(DAY, n.N - 1, @FirstDay) AS Day) AS x
        WHERE x.Day >= g.OpenedOn AND (g.ClosedOn IS NULL OR x.Day <= g.ClosedOn)
    ),
    Known AS
    (
        SELECT
            RegisterNo,
            MAX(CAST(IssuedAt AS date)) AS LastDay,
            MAX(CASE WHEN Kind = 'Z report' THEN DocumentNo ELSE 0 END) AS LastZReportNo
        FROM till.Document
        GROUP BY RegisterNo
    ),
    OpenShift AS
    (
        SELECT k.RegisterNo, CAST(MIN(d.IssuedAt) AS date) AS FirstDay
        FROM Known AS k
        INNER JOIN till.Document AS d
            ON d.RegisterNo = k.RegisterNo AND d.DocumentNo > k.LastZReportNo AND d.Kind = 'receipt'
        GROUP BY k.RegisterNo
    ),
    Missing AS
    (
        SELECT e.RegisterNo, e.Day, MIN(m.FirstNo) AS FirstNo
        FROM till.MissingNumbers AS m
        INNER JOIN Expected AS e ON e.RegisterNo = m.RegisterNo AND e.Day BETWEEN m.FirstDay AND m.LastDay
        GROUP BY e.RegisterNo, e.Day
    ),
    Wrong AS
    (
        SELECT e.RegisterNo, e.Day, MIN(s.DocumentNo) AS DocumentNo
        FROM till.Shift(@FirstDay, @LastDay) AS s
        INNER JOIN Expected AS e ON e.RegisterNo = s.RegisterNo AND e.Day BETWEEN s.FirstDay AND s.LastDay
        WHERE
            s.SalesCount <> s.SalesCountHere
            OR s.SalesAmount <> s.SalesAmountHere
            OR s.ReturnsCount <> s.ReturnsCountHere
            OR s.ReturnsAmount <> s.ReturnsAmountHere
        GROUP BY e.RegisterNo, e.Day
    )
    SELECT
        e.RegisterNo,
        e.LocationCode,
        e.DeskNo,
        e.Day,
        CASE
            WHEN m.FirstNo IS NOT NULL THEN CONCAT(N'documents are missing from number ', m.FirstNo, N' on')
            WHEN k.RegisterNo IS NULL THEN N'nothing has come yet'
            WHEN k.LastDay < e.Day THEN CONCAT(N'nothing has come since ', k.LastDay)
            WHEN o.FirstDay <= e.Day THEN N'the shift has no Z report yet'
            WHEN w.DocumentNo IS NOT NULL THEN CONCAT(N'Z report ', w.DocumentNo, N' does not agree with its receipts')
        END AS Problem
    FROM Expected AS e
    LEFT JOIN Known AS k ON k.RegisterNo = e.RegisterNo
    LEFT JOIN OpenShift AS o ON o.RegisterNo = e.RegisterNo
    LEFT JOIN Missing AS m ON m.RegisterNo = e.RegisterNo AND m.Day = e.Day
    LEFT JOIN Wrong AS w ON w.RegisterNo = e.RegisterNo AND w.Day = e.Day
);
GO
