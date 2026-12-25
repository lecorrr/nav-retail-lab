-- A number between 0 and 1, never 0 or 1 itself, that depends only on the arguments. NEWID() and RAND()
-- would give another company on every load.
CREATE OR ALTER FUNCTION sim.Uniform
(
    @Seed     int,
    @Purpose  varchar(20),
    @Key      nvarchar(60)
)
RETURNS TABLE
AS
RETURN
(
    SELECT (CAST(CAST(SUBSTRING(h.Digest, 1, 4) AS bigint) AS float) + 0.5) / 4294967296.0 AS U
    FROM (SELECT HASHBYTES('SHA2_256', CONCAT(@Seed, N'|', @Purpose, N'|', @Key)) AS Digest) AS h
);
GO

-- The bar code of an item: 20 for use inside the company, zeros, the item's six digits, and a digit that checks the
-- other twelve (EAN-13).
CREATE OR ALTER FUNCTION sim.BarCode
(
    @ItemNo  nvarchar(20)
)
RETURNS TABLE
AS
RETURN
(
    SELECT CONCAT(N'200000', @ItemNo, (10 - SUM(d.Digit * d.Weight) % 10) % 10) AS BarCode
    FROM
        (
            SELECT
                CAST(SUBSTRING(CONCAT(N'200000', @ItemNo), N, 1) AS int) AS Digit,
                IIF(N % 2 = 0, 3, 1) AS Weight
            FROM util.Number
            WHERE N <= 12
        ) AS d
);
GO

-- Units asked for when @Mean are asked for on average: the Poisson distribution, inverted at @U.
-- Above a mean of 2 a rounded logistic curve with the same mean and spread is close enough.
CREATE OR ALTER FUNCTION sim.Units
(
    @Mean  float,
    @U     float
)
RETURNS TABLE
AS
RETURN
(
    SELECT
        CASE
            WHEN @Mean <= 0 THEN 0
            WHEN @Mean > 2 THEN
                CASE WHEN c.Rounded < 0 THEN 0 ELSE CAST(c.Rounded AS int) END
            WHEN @U < p.P0 THEN 0
            WHEN @U < p.P0 * (1 + @Mean) THEN 1
            WHEN @U < p.P0 * (1 + @Mean * (1 + @Mean / 2)) THEN 2
            WHEN @U < p.P0 * (1 + @Mean * (1 + @Mean / 2 * (1 + @Mean / 3))) THEN 3
            WHEN @U < p.P0 * (1 + @Mean * (1 + @Mean / 2 * (1 + @Mean / 3 * (1 + @Mean / 4)))) THEN 4
            WHEN @U < p.P0 * (1 + @Mean * (1 + @Mean / 2 * (1 + @Mean / 3 * (1 + @Mean / 4 * (1 + @Mean / 5))))) THEN 5
            ELSE 6
        END AS Units
    FROM (SELECT EXP(-@Mean) AS P0) AS p
    CROSS JOIN
        (SELECT FLOOR(@Mean + 0.5513 * SQRT(ABS(@Mean)) * LOG(@U / (1 - @U)) + 0.5) AS Rounded) AS c
);
GO

-- What an item is on promotion for in a week, or 0. In any week 8% of the items are, at 10% to 30% off. The sales are
-- posted at this discount, and the price lists have it too.
CREATE OR ALTER FUNCTION sim.Promotion
(
    @Seed    int,
    @WeekNo  int,
    @ItemNo  nvarchar(20)
)
RETURNS TABLE
AS
RETURN
(
    SELECT CASE WHEN p.U < 0.08 THEN 0.10 + 0.05 * FLOOR(p.U / 0.016) ELSE 0 END AS Discount
    FROM sim.Uniform(@Seed, 'promotion', CONCAT(@WeekNo, N'|', @ItemNo)) AS p
);
GO

-- What a sale brings in and what the discount cost, to the kopeck and without the VAT that the price
-- includes. The parameters are decimals for a reason: in float, half a kopeck goes up or down by chance.
CREATE OR ALTER FUNCTION sim.SaleAmounts
(
    @Units      int,
    @UnitPrice  decimal(9, 2),
    @Discount   decimal(3, 2)
)
RETURNS TABLE
AS
RETURN
(
    SELECT
        CAST(@Units * @UnitPrice * (1 - @Discount) / 1.2 AS decimal(19, 2)) AS SalesAmount,
        CAST(@Units * @UnitPrice * @Discount / 1.2 AS decimal(19, 2)) AS DiscountAmount
);
GO
