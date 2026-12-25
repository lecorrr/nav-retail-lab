-- What the web shop shows: the price of each item, and how many pieces can be ordered from each place. Every change
-- gives a row a new version, and by the versions the shop knows what is new for it.
CREATE TABLE web.OfferedPrice
(
    ItemNo               nvarchar(20)    NOT NULL,
    UnitPrice            decimal(19, 5)  NOT NULL,  -- with VAT, before the discount
    LineDiscountPercent  decimal(9, 5)   NOT NULL,
    Price                decimal(19, 2)  NOT NULL,  -- what one piece costs
    IsForSale            bit             NOT NULL,  -- 0 when the item is blocked or gone
    Version              rowversion      NOT NULL,
    CONSTRAINT PK_OfferedPrice PRIMARY KEY CLUSTERED (ItemNo),
    CONSTRAINT CK_OfferedPrice_UnitPrice CHECK (UnitPrice > 0),
    CONSTRAINT CK_OfferedPrice_LineDiscountPercent CHECK (LineDiscountPercent BETWEEN 0 AND 100),
    CONSTRAINT CK_OfferedPrice_Price CHECK (Price >= 0)
);

CREATE NONCLUSTERED INDEX IX_OfferedPrice_Version ON web.OfferedPrice (Version);

CREATE TABLE web.OfferedStock
(
    LocationCode  nvarchar(10)  NOT NULL,
    ItemNo        nvarchar(20)  NOT NULL,
    VariantCode   nvarchar(10)  NOT NULL,
    AvailableQty  int           NOT NULL,
    Version       rowversion    NOT NULL,
    CONSTRAINT PK_OfferedStock PRIMARY KEY CLUSTERED (LocationCode, ItemNo, VariantCode),
    CONSTRAINT FK_OfferedStock_ServingLocation
        FOREIGN KEY (LocationCode) REFERENCES web.ServingLocation (LocationCode),
    CONSTRAINT CK_OfferedStock_AvailableQty CHECK (AvailableQty >= 0)
);

CREATE NONCLUSTERED INDEX IX_OfferedStock_Version ON web.OfferedStock (Version);
GO
