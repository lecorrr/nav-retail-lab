-- What the tills in the stores send: every receipt and every Z report, with the numbers that the tills gave them. The
-- tax service has the same documents. Nothing here is ever changed, because a till takes back a mistake with another
-- document.
CREATE SCHEMA till;
GO

-- Two fields of Navision's that a tax invoice needs: the item's code in the customs tariff, and where it was made.
ALTER TABLE dbo.[Lab Retail$Item] ADD
    [Tariff No_] nvarchar(20) NOT NULL
    CONSTRAINT [Lab Retail$Item$Tariff No_] DEFAULT (N''),
    [Country_Region of Origin Code] nvarchar(10) NOT NULL
    CONSTRAINT [Lab Retail$Item$Country_Region of Origin Code] DEFAULT (N'');
ALTER TABLE dbo.[Lab Retail$Item] DROP CONSTRAINT
    [Lab Retail$Item$Tariff No_],
    [Lab Retail$Item$Country_Region of Origin Code];
GO

CREATE TABLE till.Register
(
    RegisterNo    bigint        NOT NULL,  -- given by the tax service
    LocationCode  nvarchar(10)  NOT NULL,
    DeskNo        int           NOT NULL,  -- which till in the store
    OpenedOn      date          NOT NULL,  -- documents are expected from this day on
    LastNoBefore  int           NOT NULL CONSTRAINT DF_Register_LastNoBefore DEFAULT (0),  -- its last one before that
    ClosedOn      date          NULL,      -- null while the till is in use
    CONSTRAINT PK_Register PRIMARY KEY CLUSTERED (RegisterNo),
    CONSTRAINT CK_Register_DeskNo CHECK (DeskNo > 0),
    CONSTRAINT CK_Register_LastNoBefore CHECK (LastNoBefore >= 0),
    CONSTRAINT CK_Register_ClosedOn CHECK (ClosedOn >= OpenedOn)
);

CREATE UNIQUE NONCLUSTERED INDEX UX_Register_LocationCode ON till.Register (LocationCode, DeskNo)
WHERE ClosedOn IS NULL;

-- A till numbers everything it issues, one after the other: receipts, Z reports, and notes such as that a shift was
-- opened. So a number that is missing is a document that has not come. "cancel" takes back the receipt just before it.
CREATE TABLE till.Document
(
    RegisterNo   bigint        NOT NULL,
    DocumentNo   int           NOT NULL,
    Kind         varchar(10)   NOT NULL,
    IssuedAt     datetime2(0)  NOT NULL,  -- by the clock of the till, in Kyiv time
    ContentHash  binary(32)    NOT NULL,  -- of the whole document, to know it again
    TakenAt      datetime2(0)  NOT NULL CONSTRAINT DF_Document_TakenAt DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT PK_Document PRIMARY KEY CLUSTERED (RegisterNo, DocumentNo),
    CONSTRAINT FK_Document_Register FOREIGN KEY (RegisterNo) REFERENCES till.Register (RegisterNo),
    CONSTRAINT CK_Document_DocumentNo CHECK (DocumentNo > 0),
    CONSTRAINT CK_Document_Kind CHECK (Kind IN ('receipt', 'cancel', 'Z report', 'note'))
);

CREATE NONCLUSTERED INDEX IX_Document_IssuedAt ON till.Document (IssuedAt) INCLUDE (Kind);

-- Amounts are positive here and in the lines, for goods that were sold and for goods that came back.
CREATE TABLE till.Receipt
(
    RegisterNo   bigint          NOT NULL,
    DocumentNo   int             NOT NULL,
    IsReturn     bit             NOT NULL,
    SoldOn       date            NOT NULL,  -- for a return, the day of the sale
    Amount       decimal(19, 2)  NOT NULL,  -- with VAT
    Rounding     decimal(19, 2)  NOT NULL,  -- what was added because there are no small coins
    CashAmount   decimal(19, 2)  NOT NULL,
    CardAmount   decimal(19, 2)  NOT NULL,
    CONSTRAINT PK_Receipt PRIMARY KEY CLUSTERED (RegisterNo, DocumentNo),
    CONSTRAINT FK_Receipt_Document
        FOREIGN KEY (RegisterNo, DocumentNo) REFERENCES till.Document (RegisterNo, DocumentNo),
    CONSTRAINT CK_Receipt_Amount CHECK (Amount >= 0 AND CashAmount >= 0 AND CardAmount >= 0),
    CONSTRAINT CK_Receipt_Rounding CHECK (Rounding BETWEEN -0.5 AND 0.5),
    CONSTRAINT CK_Receipt_Paid CHECK (CashAmount + CardAmount = Amount + Rounding)
);

CREATE TABLE till.ReceiptLine
(
    RegisterNo  bigint          NOT NULL,
    DocumentNo  int             NOT NULL,
    Position    int             NOT NULL,
    ItemNo      nvarchar(20)    NOT NULL,
    Quantity    decimal(15, 3)  NOT NULL,
    Amount      decimal(19, 2)  NOT NULL,  -- with VAT and less the discount
    VatRate     decimal(5, 2)   NOT NULL,  -- 0 for goods without VAT as well
    CONSTRAINT PK_ReceiptLine PRIMARY KEY CLUSTERED (RegisterNo, DocumentNo, Position),
    CONSTRAINT FK_ReceiptLine_Receipt
        FOREIGN KEY (RegisterNo, DocumentNo) REFERENCES till.Receipt (RegisterNo, DocumentNo),
    CONSTRAINT CK_ReceiptLine_Quantity CHECK (Quantity > 0),
    CONSTRAINT CK_ReceiptLine_Amount CHECK (Amount >= 0),
    CONSTRAINT CK_ReceiptLine_VatRate CHECK (VatRate IN (0, 7, 14, 20))
);

-- What the till says about a whole shift when it is closed. It covers the receipts since the Z report before.
CREATE TABLE till.ZReport
(
    RegisterNo       bigint          NOT NULL,
    DocumentNo       int             NOT NULL,
    SalesCount       int             NOT NULL,
    SalesAmount      decimal(19, 2)  NOT NULL,
    SalesRounding    decimal(19, 2)  NOT NULL,
    SalesVat         decimal(19, 2)  NOT NULL,
    ReturnsCount     int             NOT NULL,
    ReturnsAmount    decimal(19, 2)  NOT NULL,
    ReturnsRounding  decimal(19, 2)  NOT NULL,
    ReturnsVat       decimal(19, 2)  NOT NULL,
    CONSTRAINT PK_ZReport PRIMARY KEY CLUSTERED (RegisterNo, DocumentNo),
    CONSTRAINT FK_ZReport_Document
        FOREIGN KEY (RegisterNo, DocumentNo) REFERENCES till.Document (RegisterNo, DocumentNo)
);
GO

-- For the program that sends the documents from the stores.
CREATE ROLE Till;
GO
