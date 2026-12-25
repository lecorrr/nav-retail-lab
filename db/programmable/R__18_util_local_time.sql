-- A moment of the server's clock, which is set to UTC, on the clocks of the stores, which are in Kyiv. The two have
-- different dates from midnight until two in the morning, and until three in summer. A promotion that ends on Sunday
-- would go on into Monday.
CREATE OR ALTER FUNCTION util.LocalTime
(
    @Utc  datetime2(0)
)
RETURNS TABLE
AS
RETURN
(
    SELECT CAST(@Utc AT TIME ZONE 'UTC' AT TIME ZONE 'FLE Standard Time' AS datetime2(0)) AS Moment
);
GO
