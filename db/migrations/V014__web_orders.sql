-- Orders from the web shop, and the goods that are kept for them until the customer has them. Navision does not know of
-- these reservations: nothing here writes to its tables.
CREATE SCHEMA web;
GO
-- What is promised of the goods in stock, and to whom.
CREATE SCHEMA stock;
GO

-- Where goods for web orders may come from. A place without a row serves none.
CREATE TABLE web.ServingLocation
(
    LocationCode  nvarchar(10)  NOT NULL,
    TakesOrders   bit           NOT NULL,  -- 0 stops new orders, for a store that is closed or being counted
    -- Pieces of each item that are never promised. In a store the last one may be in somebody's basket already.
    KeepBackQty   int           NOT NULL,
    KeepDays      int           NOT NULL,  -- how many days after the order the goods are kept
    CONSTRAINT PK_ServingLocation PRIMARY KEY CLUSTERED (LocationCode),
    CONSTRAINT CK_ServingLocation_KeepBackQty CHECK (KeepBackQty BETWEEN 0 AND 100),
    CONSTRAINT CK_ServingLocation_KeepDays CHECK (KeepDays BETWEEN 0 AND 30)
);

CREATE TABLE web.WebOrder
(
    WebOrderId         int            IDENTITY (1, 1) NOT NULL,
    -- The shop's own number, in capitals. Navision has it as External Document No. when the goods go out.
    OrderNo            nvarchar(35)   NOT NULL,
    CustomerNo         nvarchar(20)   NOT NULL,
    DiscountGroupCode  nvarchar(20)   NOT NULL,  -- empty, unless the customer has a card
    LocationCode       nvarchar(10)   NOT NULL,
    Status             varchar(10)    NOT NULL CONSTRAINT DF_WebOrder_Status DEFAULT ('Open'),
    LastDay            date           NOT NULL,  -- the goods are kept until the end of this day, in Kyiv
    PlacedAt           datetime2(0)   NOT NULL CONSTRAINT DF_WebOrder_PlacedAt DEFAULT (SYSUTCDATETIME()),
    LedgerEntryNo      int            NOT NULL,  -- the ledger's newest entry then. The goods leave in later ones
    EndedAt            datetime2(0)   NULL,  -- null while it is open
    Reason             nvarchar(100)  NOT NULL CONSTRAINT DF_WebOrder_Reason DEFAULT (N''),  -- why it was cancelled
    CONSTRAINT PK_WebOrder PRIMARY KEY CLUSTERED (WebOrderId),
    CONSTRAINT FK_WebOrder_ServingLocation
        FOREIGN KEY (LocationCode) REFERENCES web.ServingLocation (LocationCode),
    CONSTRAINT CK_WebOrder_OrderNo CHECK (OrderNo <> N'' AND OrderNo = UPPER(OrderNo)),
    CONSTRAINT CK_WebOrder_Status CHECK (Status IN ('Open', 'Done', 'Cancelled', 'Expired')),
    CONSTRAINT CK_WebOrder_LedgerEntryNo CHECK (LedgerEntryNo >= 0),
    CONSTRAINT CK_WebOrder_EndedAt CHECK
        ((Status = 'Open' AND EndedAt IS NULL) OR (Status <> 'Open' AND EndedAt IS NOT NULL)),
    CONSTRAINT CK_WebOrder_Reason CHECK (Reason = N'' OR Status = 'Cancelled')
);

CREATE UNIQUE NONCLUSTERED INDEX UX_WebOrder_OrderNo ON web.WebOrder (OrderNo);
CREATE NONCLUSTERED INDEX IX_WebOrder_LocationCode ON web.WebOrder (LocationCode, Status) INCLUDE (LastDay);

CREATE TABLE web.WebOrderLine
(
    WebOrderId           int             NOT NULL,
    ItemNo               nvarchar(20)    NOT NULL,
    VariantCode          nvarchar(10)    NOT NULL,
    Quantity             int             NOT NULL,
    UnitPrice            decimal(19, 5)  NOT NULL,  -- with VAT, before the discount
    LineDiscountPercent  decimal(9, 5)   NOT NULL,
    LineAmount           decimal(19, 2)  NOT NULL,  -- with VAT, what the customer agreed to pay
    -- What the ledger says has gone out. The rest is still reserved.
    PostedQty            int             NOT NULL CONSTRAINT DF_WebOrderLine_PostedQty DEFAULT (0),
    CONSTRAINT PK_WebOrderLine PRIMARY KEY CLUSTERED (WebOrderId, ItemNo, VariantCode),
    CONSTRAINT FK_WebOrderLine_WebOrder FOREIGN KEY (WebOrderId) REFERENCES web.WebOrder (WebOrderId),
    CONSTRAINT CK_WebOrderLine_Quantity CHECK (Quantity BETWEEN 1 AND 999),
    CONSTRAINT CK_WebOrderLine_UnitPrice CHECK (UnitPrice > 0),
    CONSTRAINT CK_WebOrderLine_LineDiscountPercent CHECK (LineDiscountPercent BETWEEN 0 AND 100),
    CONSTRAINT CK_WebOrderLine_LineAmount CHECK (LineAmount >= 0),
    CONSTRAINT CK_WebOrderLine_PostedQty CHECK (PostedQty BETWEEN 0 AND Quantity)
);

CREATE NONCLUSTERED INDEX IX_WebOrderLine_ItemNo ON web.WebOrderLine (ItemNo, VariantCode)
INCLUDE (Quantity, PostedQty);
GO

-- The web shop itself. R__22_web_orders.sql grants what it may do, procedure by procedure.
CREATE ROLE WebShop;
GO
