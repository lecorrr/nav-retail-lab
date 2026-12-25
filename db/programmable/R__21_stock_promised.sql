-- Goods that are still in stock and already belong to somebody. Everything that gives goods away asks here, so nothing
-- is given away twice.
--
-- Whoever promises more does it under a lock with the name of this view: web orders share it, and a proposal that is
-- being released has it for itself.
CREATE OR ALTER VIEW stock.Promised
AS
-- Transfer orders that have not been shipped yet.
SELECT
    [Transfer-from Code] AS LocationCode,
    [Item No_] AS ItemNo,
    [Variant Code] AS VariantCode,
    CAST([Outstanding Qty_ (Base)] AS decimal(19, 5)) AS Quantity
FROM nav.[Transfer Line]
WHERE [Derived From Line No_] = 0 AND [Outstanding Qty_ (Base)] > 0
UNION ALL
-- Released proposals. Once their transfer orders exist, those take over.
SELECT l.SourceCode, l.ItemNo, l.VariantCode, l.AllocatedQty
FROM repl.ProposalLine AS l
INNER JOIN repl.Proposal AS p ON p.ProposalId = l.ProposalId
WHERE p.Status = 'Released' AND l.AllocatedQty > 0
UNION ALL
-- Web orders, less what has gone out, until their last day is over. Nothing has to run for the goods to be free again.
SELECT o.LocationCode, l.ItemNo, l.VariantCode, l.Quantity - l.PostedQty
FROM web.WebOrder AS o
INNER JOIN web.WebOrderLine AS l ON l.WebOrderId = o.WebOrderId
WHERE
    o.Status = 'Open'
    AND l.Quantity > l.PostedQty
    AND o.LastDay >= (SELECT CAST(t.Moment AS date) FROM util.LocalTime(SYSUTCDATETIME()) AS t);
GO
