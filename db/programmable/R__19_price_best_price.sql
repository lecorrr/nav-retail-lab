-- What something costs: the rule of Navision's codeunit 7000, for as many items at once as the caller likes.
--
-- 1. Of the discounts that are valid, the largest.
-- 2. Of the prices that are valid, the one that is lowest after this discount. A price can say that it takes none.
-- 3. Without a price line, the price on the item card.
--
-- A line for the variant that is sold goes before the lines for all variants, whatever it says.
--
-- Navision also has prices for campaigns, in other currencies, for other units and without VAT. This chain uses none of
-- them. Such lines are left out here, and rpt.PriceProblems lists them. So is a price of zero, which Navision takes or
-- not, depending on the order of the lines.

-- Every price line of an item, and whether it counts for this customer, day and quantity, or why not.
CREATE OR ALTER FUNCTION price.PriceLines
(
    @ItemNo       nvarchar(20),
    @VariantCode  nvarchar(10),
    @Quantity     decimal(15, 5),
    @CustomerNo   nvarchar(20),
    @OnDate       date
)
RETURNS TABLE
AS
RETURN
(
    SELECT
        p.[Sales Type] AS SalesType,
        p.[Sales Code] AS SalesCode,
        p.[Variant Code] AS VariantCode,
        p.[Unit of Measure Code] AS UnitCode,
        CAST(p.[Minimum Quantity] AS decimal(15, 5)) AS MinimumQty,
        CAST(p.[Starting Date] AS date) AS StartingDate,
        NULLIF(CAST(p.[Ending Date] AS date), '17530101') AS EndingDate,  -- null: it has no end
        CAST(p.[Unit Price] AS decimal(18, 5)) AS UnitPrice,
        p.[Allow Line Disc_] AS TakesDiscount,
        CASE
            WHEN p.[Sales Type] = 3 THEN 'campaign'
            WHEN p.[Currency Code] <> N'' THEN 'other currency'
            WHEN p.[Price Includes VAT] = 0 THEN 'without VAT'
            WHEN p.[Unit of Measure Code] NOT IN (N'', i.[Base Unit of Measure]) THEN 'other unit'
            WHEN p.[Unit Price] <= 0 THEN 'no price'
            WHEN p.[Variant Code] NOT IN (N'', @VariantCode) THEN 'other variant'
            WHEN NOT
                (
                    p.[Sales Type] = 2
                    OR (p.[Sales Type] = 1 AND p.[Sales Code] = c.[Customer Price Group] AND p.[Sales Code] <> N'')
                    OR (p.[Sales Type] = 0 AND p.[Sales Code] = c.[No_])
                )
                THEN 'other customers'
            WHEN p.[Starting Date] > @OnDate THEN 'not yet'
            WHEN p.[Ending Date] <> '17530101' AND p.[Ending Date] < @OnDate THEN 'over'
            WHEN p.[Minimum Quantity] > @Quantity THEN 'too few'
            ELSE 'valid'
        END AS Verdict
    FROM nav.[Sales Price] AS p
    INNER JOIN nav.[Item] AS i ON i.[No_] = p.[Item No_]
    INNER JOIN nav.[Customer] AS c ON c.[No_] = @CustomerNo
    WHERE p.[Item No_] = @ItemNo
);
GO

-- The same for discounts, which can be for an item or for its discount group.
CREATE OR ALTER FUNCTION price.DiscountLines
(
    @ItemNo             nvarchar(20),
    @VariantCode        nvarchar(10),
    @Quantity           decimal(15, 5),
    @CustomerNo         nvarchar(20),
    @DiscountGroupCode  nvarchar(20),  -- of a card. Null for the group that the customer himself is in
    @OnDate             date
)
RETURNS TABLE
AS
RETURN
(
    SELECT
        d.[Type] AS GoodsType,
        d.[Code] AS GoodsCode,
        d.[Sales Type] AS SalesType,
        d.[Sales Code] AS SalesCode,
        d.[Variant Code] AS VariantCode,
        d.[Unit of Measure Code] AS UnitCode,
        CAST(d.[Minimum Quantity] AS decimal(15, 5)) AS MinimumQty,
        CAST(d.[Starting Date] AS date) AS StartingDate,
        NULLIF(CAST(d.[Ending Date] AS date), '17530101') AS EndingDate,
        CAST(d.[Line Discount _] AS decimal(9, 5)) AS LineDiscountPercent,
        CASE
            WHEN d.[Sales Type] = 3 THEN 'campaign'
            WHEN d.[Currency Code] <> N'' THEN 'other currency'
            WHEN d.[Unit of Measure Code] NOT IN (N'', i.[Base Unit of Measure]) THEN 'other unit'
            WHEN d.[Line Discount _] NOT BETWEEN 0 AND 100 THEN 'no discount'
            WHEN d.[Variant Code] NOT IN (N'', @VariantCode) THEN 'other variant'
            WHEN NOT
                (
                    d.[Sales Type] = 2
                    OR (d.[Sales Type] = 1 AND d.[Sales Code] = g.Code AND d.[Sales Code] <> N'')
                    OR (d.[Sales Type] = 0 AND d.[Sales Code] = c.[No_])
                )
                THEN 'other customers'
            WHEN d.[Starting Date] > @OnDate THEN 'not yet'
            WHEN d.[Ending Date] <> '17530101' AND d.[Ending Date] < @OnDate THEN 'over'
            WHEN d.[Minimum Quantity] > @Quantity THEN 'too few'
            ELSE 'valid'
        END AS Verdict
    FROM nav.[Item] AS i
    INNER JOIN nav.[Customer] AS c ON c.[No_] = @CustomerNo
    CROSS APPLY (SELECT COALESCE(@DiscountGroupCode, c.[Customer Disc_ Group]) AS Code) AS g
    CROSS APPLY (VALUES (0, i.[No_]), (1, i.[Item Disc_ Group])) AS goods (Type, Code)
    INNER JOIN nav.[Sales Line Discount] AS d ON d.[Type] = goods.Type AND d.[Code] = goods.Code
    WHERE i.[No_] = @ItemNo AND goods.Code <> N''
);
GO

-- The price of an item for a customer, a day and a quantity. One row, or none if there is no such item or customer.
CREATE OR ALTER FUNCTION price.BestPrice
(
    @ItemNo             nvarchar(20),
    @VariantCode        nvarchar(10),
    @Quantity           decimal(15, 5),
    @CustomerNo         nvarchar(20),
    @DiscountGroupCode  nvarchar(20),  -- of a card. Null for the group that the customer himself is in
    @OnDate             date
)
RETURNS TABLE
AS
RETURN
(
    SELECT
        best.UnitPrice,
        best.LineDiscountPercent,
        -- What one piece costs, as on a price tag.
        CAST(one.Amount - ROUND(one.Amount * best.LineDiscountPercent / 100, 2) AS decimal(19, 2)) AS Price,
        -- Navision takes the discount from the whole line and rounds once, so three pieces can cost a kopeck more or
        -- less than three times one.
        CAST(whole.Amount - ROUND(whole.Amount * best.LineDiscountPercent / 100, 2) AS decimal(19, 2)) AS LineAmount,
        -- The last day on which both lines are valid, or null.
        CASE
            WHEN p.EndingDate <= d.EndingDate OR d.EndingDate IS NULL THEN p.EndingDate
            ELSE d.EndingDate
        END AS LastDay,
        -- The keys of the two lines. Null: there is none, and the price is that of the item card.
        p.SalesType AS PriceSalesType,
        p.SalesCode AS PriceSalesCode,
        p.StartingDate AS PriceStartingDate,
        p.VariantCode AS PriceVariantCode,
        p.UnitCode AS PriceUnitCode,
        p.MinimumQty AS PriceMinimumQty,
        d.GoodsType AS DiscountGoodsType,
        d.SalesType AS DiscountSalesType,
        d.SalesCode AS DiscountSalesCode,
        d.StartingDate AS DiscountStartingDate,
        d.VariantCode AS DiscountVariantCode,
        d.UnitCode AS DiscountUnitCode,
        d.MinimumQty AS DiscountMinimumQty
    FROM nav.[Item] AS i
    INNER JOIN nav.[Customer] AS c ON c.[No_] = @CustomerNo
    OUTER APPLY
        (
            SELECT TOP (1)
                l.GoodsType, l.SalesType, l.SalesCode, l.StartingDate, l.EndingDate, l.VariantCode, l.UnitCode,
                l.MinimumQty, l.LineDiscountPercent
            FROM price.DiscountLines(@ItemNo, @VariantCode, @Quantity, @CustomerNo, @DiscountGroupCode, @OnDate) AS l
            WHERE l.Verdict = 'valid'
            ORDER BY
                IIF(l.VariantCode = N'', 1, 0) ASC, l.LineDiscountPercent DESC, l.GoodsType ASC, l.SalesType ASC,
                l.SalesCode ASC, l.StartingDate ASC, l.UnitCode ASC, l.MinimumQty ASC
        ) AS f
    OUTER APPLY
        (
            SELECT TOP (1)
                l.SalesType, l.SalesCode, l.StartingDate, l.EndingDate, l.VariantCode, l.UnitCode, l.MinimumQty,
                l.UnitPrice, l.TakesDiscount
            FROM price.PriceLines(@ItemNo, @VariantCode, @Quantity, @CustomerNo, @OnDate) AS l
            WHERE l.Verdict = 'valid'
            ORDER BY
                IIF(l.VariantCode = N'', 1, 0) ASC,
                l.UnitPrice * (100 - IIF(l.TakesDiscount = 1, COALESCE(f.LineDiscountPercent, 0), 0)) ASC,
                l.SalesType ASC, l.SalesCode ASC, l.StartingDate ASC, l.UnitCode ASC, l.MinimumQty ASC
        ) AS p
    -- The discount is lost when the price that has won takes none. The customer's own switch counts for the item card
    -- only.
    OUTER APPLY
        (
            SELECT
                f.GoodsType, f.SalesType, f.SalesCode, f.StartingDate, f.EndingDate, f.VariantCode, f.UnitCode,
                f.MinimumQty, f.LineDiscountPercent
            WHERE f.GoodsType IS NOT NULL AND COALESCE(p.TakesDiscount, c.[Allow Line Disc_]) = 1
        ) AS d
    CROSS APPLY
        (
            SELECT
                COALESCE(p.UnitPrice, CAST(i.[Unit Price] AS decimal(18, 5))) AS UnitPrice,
                COALESCE(d.LineDiscountPercent, 0) AS LineDiscountPercent
        ) AS best
    CROSS APPLY (SELECT ROUND(best.UnitPrice, 2) AS Amount) AS one
    CROSS APPLY (SELECT ROUND(best.UnitPrice * @Quantity, 2) AS Amount) AS whole
    WHERE i.[No_] = @ItemNo
);
GO

-- For whom a line is, in words.
CREATE OR ALTER FUNCTION price.ForWhom
(
    @SalesType  int,
    @SalesCode  nvarchar(20)
)
RETURNS TABLE
AS
RETURN
(
    SELECT
        CASE @SalesType
            WHEN 0 THEN CONCAT(N'customer ', @SalesCode)
            WHEN 1 THEN CONCAT(N'group ', @SalesCode)
            WHEN 2 THEN N'everybody'
            ELSE CONCAT(N'campaign ', @SalesCode)
        END AS Name
);
GO
