-- How the margin of a period differs from that of an earlier one, and what made the difference. It is worked out for
-- every item in every place, to the kopeck, and added up from there. So the three views agree in every column:
--
--   price             the pieces sold now, times what a piece brings in more than before
--   cost              the same pieces, times what a piece costs less than before
--   quantity          pieces sold more or fewer, at the earlier margin of a piece
--   new, gone goods   what the whole chain sold in one of the two periods only
--
-- A place that did not sell an item before is compared with the average of the chain.
CREATE OR ALTER PROCEDURE rpt.MarginChange
    @FromDate        date,
    @ToDate          date,
    @LocationCode    nvarchar(10) = NULL,
    @By              varchar(10) = 'category',  -- or store, or item
    @BeforeFromDate  date = NULL,  -- without a period to compare with it is the one right before: whole months for
    @BeforeToDate    date = NULL   -- whole months, otherwise as many days
AS
BEGIN
    SET NOCOUNT ON;

    IF @BeforeFromDate IS NULL AND @BeforeToDate IS NULL
    BEGIN
        SET @BeforeToDate = DATEADD(DAY, -1, @FromDate);
        SET @BeforeFromDate = IIF(
            DAY(@FromDate) = 1 AND @ToDate = EOMONTH(@ToDate),
            DATEADD(MONTH, DATEDIFF(MONTH, @ToDate, @FromDate) - 1, @FromDate),
            DATEADD(DAY, DATEDIFF(DAY, @ToDate, @FromDate), @BeforeToDate)
        );
    END;
    IF NOT (@FromDate <= @ToDate AND @BeforeFromDate <= @BeforeToDate) OR @FromDate IS NULL OR @ToDate IS NULL
        OR @BeforeFromDate IS NULL OR @BeforeToDate IS NULL
    BEGIN;
        THROW 52002, 'Give a period whose first day is not after its last.', 1;
    END;
    IF @By IS NULL OR @By NOT IN ('category', 'store', 'item')
    BEGIN;
        THROW 52007, 'Show it by category, by store or by item.', 1;
    END;

    WITH Sold AS
    (
        SELECT
            t.[Location Code] AS LocationCode,
            t.[Item No_] AS ItemNo,
            CAST(-SUM(p.IsBefore * t.[Quantity]) AS decimal(19, 5)) AS QtyBefore,
            CAST(SUM(p.IsBefore * t.[Sales Amount]) AS decimal(19, 2)) AS SalesBefore,
            CAST(-SUM(p.IsBefore * t.[Cost Amount]) AS decimal(19, 2)) AS CostBefore,
            CAST(-SUM(p.IsNow * t.[Quantity]) AS decimal(19, 5)) AS QtyNow,
            CAST(SUM(p.IsNow * t.[Sales Amount]) AS decimal(19, 2)) AS SalesNow,
            CAST(-SUM(p.IsNow * t.[Cost Amount]) AS decimal(19, 2)) AS CostNow
        FROM nav.[Value Entry Totals] AS t
        CROSS APPLY
            (
                SELECT
                    IIF(
                        t.[Posting Date] >= @BeforeFromDate AND t.[Posting Date] < DATEADD(DAY, 1, @BeforeToDate), 1, 0
                    ) AS IsBefore,
                    IIF(t.[Posting Date] >= @FromDate AND t.[Posting Date] < DATEADD(DAY, 1, @ToDate), 1, 0) AS IsNow
            ) AS p
        WHERE t.[Item Ledger Entry Type] = 1 AND p.IsBefore + p.IsNow > 0
        GROUP BY t.[Location Code], t.[Item No_]
    ),
    Chain AS
    (
        SELECT
            LocationCode, ItemNo, QtyBefore, SalesBefore, CostBefore, QtyNow, SalesNow, CostNow,
            SUM(QtyBefore) OVER (PARTITION BY ItemNo) AS ChainQtyBefore,
            SUM(SalesBefore) OVER (PARTITION BY ItemNo) AS ChainSalesBefore,
            SUM(CostBefore) OVER (PARTITION BY ItemNo) AS ChainCostBefore,
            SUM(QtyNow) OVER (PARTITION BY ItemNo) AS ChainQtyNow
        FROM Sold
    ),
    Effect AS
    (
        SELECT
            c.LocationCode,
            c.ItemNo,
            c.SalesBefore,
            c.SalesBefore - c.CostBefore AS MarginBefore,
            c.SalesNow,
            c.SalesNow - c.CostNow AS MarginNow,
            CAST(IIF(k.Kind = 'both', c.SalesNow - c.QtyNow * b.UnitPrice, 0) AS decimal(19, 2)) AS PriceEffect,
            CAST(IIF(k.Kind = 'both', c.QtyNow * b.UnitCost - c.CostNow, 0) AS decimal(19, 2)) AS CostEffect,
            IIF(k.Kind = 'new', d.MarginChange, 0) AS NewGoods,
            IIF(k.Kind = 'gone', d.MarginChange, 0) AS GoneGoods
        FROM Chain AS c
        CROSS APPLY (SELECT c.SalesNow - c.CostNow - c.SalesBefore + c.CostBefore AS MarginChange) AS d
        CROSS APPLY
            (
                SELECT
                    CASE WHEN c.ChainQtyBefore <= 0 THEN 'new' WHEN c.ChainQtyNow <= 0 THEN 'gone' ELSE 'both' END
                        AS Kind
            ) AS k
        CROSS APPLY
            (
                SELECT
                    IIF(c.QtyBefore > 0, c.SalesBefore, c.ChainSalesBefore)
                    / NULLIF(IIF(c.QtyBefore > 0, c.QtyBefore, c.ChainQtyBefore), 0) AS UnitPrice,
                    IIF(c.QtyBefore > 0, c.CostBefore, c.ChainCostBefore)
                    / NULLIF(IIF(c.QtyBefore > 0, c.QtyBefore, c.ChainQtyBefore), 0) AS UnitCost
            ) AS b
    ),
    Report AS
    (
        SELECT
            g.Code,
            MAX(g.Name) AS Name,
            SUM(e.SalesBefore) AS SalesBefore,
            SUM(e.MarginBefore) AS MarginBefore,
            SUM(e.SalesNow) AS SalesNow,
            SUM(e.MarginNow) AS MarginNow,
            SUM(e.PriceEffect) AS PriceEffect,
            SUM(e.CostEffect) AS CostEffect,
            SUM(e.NewGoods) AS NewGoods,
            SUM(e.GoneGoods) AS GoneGoods
        FROM Effect AS e
        LEFT JOIN nav.[Item] AS i ON i.[No_] = e.ItemNo
        LEFT JOIN nav.[Item Category] AS c ON c.[Code] = i.[Item Category Code]
        LEFT JOIN nav.[Location] AS l ON l.[Code] = e.LocationCode
        CROSS APPLY
            (
                SELECT
                    CASE @By
                        WHEN 'category' THEN i.[Item Category Code] WHEN 'store' THEN e.LocationCode ELSE e.ItemNo
                    END AS Code,
                    CASE @By
                        WHEN 'category' THEN c.[Description] WHEN 'store' THEN l.[Name] ELSE i.[Description]
                    END AS Name
            ) AS g
        WHERE @LocationCode IS NULL OR e.LocationCode = @LocationCode
        GROUP BY g.Code
    )
    SELECT
        r.Code,
        r.Name,
        r.SalesBefore,
        r.MarginBefore,
        CAST(100 * r.MarginBefore / NULLIF(r.SalesBefore, 0) AS decimal(9, 1)) AS MarginPercentBefore,
        r.SalesNow,
        r.MarginNow,
        CAST(100 * r.MarginNow / NULLIF(r.SalesNow, 0) AS decimal(9, 1)) AS MarginPercentNow,
        r.MarginNow - r.MarginBefore AS Change,
        r.PriceEffect,
        r.CostEffect,
        -- What is left, so that rounding never leaves a kopeck over.
        r.MarginNow - r.MarginBefore - r.PriceEffect - r.CostEffect - r.NewGoods - r.GoneGoods AS QuantityEffect,
        r.NewGoods,
        r.GoneGoods
    FROM Report AS r
    ORDER BY r.MarginNow - r.MarginBefore, r.Code
    OPTION (RECOMPILE, MAXDOP 4);
END;
GO
