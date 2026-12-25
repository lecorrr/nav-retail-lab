-- Turns the waiting journal lines into item ledger and value entries, one of each per line. Entry
-- numbers go on from the last one in the ledger, in journal order. The cost waits for sim.PostInventoryCost
-- to take it into the general ledger.
CREATE OR ALTER PROCEDURE sim.PostJournal
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @LastEntryNo int = COALESCE((SELECT MAX([Entry No_]) FROM nav.[Item Ledger Entry]), 0);

    INSERT INTO nav.[Item Ledger Entry]
    (
        [Entry No_], [Item No_], [Posting Date], [Entry Type], [Source No_], [Document No_], [Description],
        [Location Code], [Quantity], [Remaining Quantity], [Invoiced Quantity], [Applies-to Entry], [Open],
        [Global Dimension 1 Code], [Global Dimension 2 Code], [Positive], [Source Type], [Drop Shipment],
        [Document Date], [External Document No_], [Document Type], [Document Line No_], [Order Type], [Order No_],
        [Order Line No_], [Dimension Set ID], [Variant Code], [Qty_ per Unit of Measure], [Unit of Measure Code],
        [Item Category Code], [Completely Invoiced], [Last Invoice Date]
    )
    SELECT
        @LastEntryNo + ROW_NUMBER() OVER (ORDER BY j.JournalLineId),
        j.ItemNo,
        j.PostingDate,
        j.EntryType,
        j.SourceNo,
        j.DocumentNo,
        N'',
        j.LocationCode,
        j.Quantity,
        0,  -- sim.SettleOpenEntries works out what is left at the end
        j.Quantity,
        0,
        0,
        CASE WHEN j.LocationCode IN (N'CENTRAL', N'TRANSIT') THEN N'' ELSE j.LocationCode END,
        N'',
        CASE WHEN j.Quantity > 0 THEN 1 ELSE 0 END,
        j.SourceType,
        0,
        j.PostingDate,
        j.ExternalDocumentNo,
        j.DocumentType,
        j.DocumentLineNo,
        CASE WHEN j.EntryType = 4 THEN 2 ELSE 0 END,
        j.OrderNo,
        CASE WHEN j.EntryType = 4 THEN j.DocumentLineNo ELSE 0 END,
        0,
        N'',
        1,
        N'ШТ',
        w.CategoryCode,
        1,
        j.PostingDate
    FROM sim.JournalLine AS j
    INNER JOIN sim.WarehouseItem AS w ON w.ItemNo = j.ItemNo;

    INSERT INTO nav.[Value Entry]
    (
        [Entry No_], [Item No_], [Posting Date], [Item Ledger Entry Type], [Source No_], [Document No_],
        [Description], [Location Code], [Inventory Posting Group], [Item Ledger Entry No_], [Valued Quantity],
        [Item Ledger Entry Quantity], [Invoiced Quantity], [Cost per Unit], [Sales Amount (Actual)],
        [Discount Amount], [User ID], [Source Code], [Global Dimension 1 Code], [Global Dimension 2 Code],
        [Source Type], [Cost Amount (Actual)], [Cost Posted to G_L], [Drop Shipment], [Gen_ Bus_ Posting Group],
        [Gen_ Prod_ Posting Group], [Document Date], [External Document No_], [Document Type], [Document Line No_],
        [Order Type], [Order No_], [Order Line No_], [Expected Cost], [Item Charge No_], [Inventoriable],
        [Valuation Date], [Entry Type], [Variance Type], [Purchase Amount (Actual)], [Sales Amount (Expected)],
        [Cost Amount (Expected)], [Cost Amount (Non-Invtbl_)], [Expected Cost Posted to G_L], [Dimension Set ID],
        [Variant Code]
    )
    SELECT
        @LastEntryNo + ROW_NUMBER() OVER (ORDER BY j.JournalLineId),
        j.ItemNo,
        j.PostingDate,
        j.EntryType,
        j.SourceNo,
        j.DocumentNo,
        N'',
        j.LocationCode,
        N'RESALE',
        @LastEntryNo + ROW_NUMBER() OVER (ORDER BY j.JournalLineId),
        j.Quantity,
        j.Quantity,
        j.Quantity,
        ROUND(j.CostAmount / j.Quantity, 5),
        j.SalesAmount,
        -j.DiscountAmount,
        N'LAB',
        CASE j.EntryType WHEN 0 THEN N'PURCHASES' WHEN 1 THEN N'SALES' ELSE N'TRANSFER' END,
        CASE WHEN j.LocationCode IN (N'CENTRAL', N'TRANSIT') THEN N'' ELSE j.LocationCode END,
        N'',
        j.SourceType,
        j.CostAmount,
        0,
        0,
        CASE WHEN j.EntryType = 4 THEN N'' ELSE N'DOMESTIC' END,
        N'RETAIL',
        j.PostingDate,
        j.ExternalDocumentNo,
        j.DocumentType,
        j.DocumentLineNo,
        CASE WHEN j.EntryType = 4 THEN 2 ELSE 0 END,
        j.OrderNo,
        CASE WHEN j.EntryType = 4 THEN j.DocumentLineNo ELSE 0 END,
        0,
        N'',
        1,
        j.PostingDate,
        0,
        0,
        j.PurchaseAmount,
        0,
        0,
        0,
        0,
        0,
        N''
    FROM sim.JournalLine AS j;

    INSERT INTO nav.[Post Value Entry to G_L] ([Value Entry No_], [Item No_], [Posting Date])
    SELECT [Entry No_], [Item No_], [Posting Date]
    FROM nav.[Value Entry]
    WHERE [Entry No_] > @LastEntryNo AND [Cost Amount (Actual)] <> 0;

    TRUNCATE TABLE sim.JournalLine;
END;
GO
