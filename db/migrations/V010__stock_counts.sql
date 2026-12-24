-- Stock counts: what people found on the shelves, beside what the ledger says. The app in stocktaking/ works with these
-- tables through the procedures of the schema, and has no other rights.
CREATE SCHEMA cnt;
GO

CREATE TABLE cnt.StockCount
(
    StockCountId  int           IDENTITY (1, 1) NOT NULL,
    LocationCode  nvarchar(10)  NOT NULL,
    Status        varchar(10)   NOT NULL CONSTRAINT DF_StockCount_Status DEFAULT ('Open'),
    StartedAt     datetime2(0)  NOT NULL CONSTRAINT DF_StockCount_StartedAt DEFAULT (SYSUTCDATETIME()),
    StartedBy     nvarchar(50)  NOT NULL,
    EndedAt       datetime2(0)  NULL,  -- null while it is open
    EndedBy       nvarchar(50)  NULL,
    CONSTRAINT PK_StockCount PRIMARY KEY CLUSTERED (StockCountId),
    CONSTRAINT CK_StockCount_Status CHECK (Status IN ('Open', 'Closed', 'Cancelled')),
    CONSTRAINT CK_StockCount_StartedBy CHECK (StartedBy <> N''),
    CONSTRAINT CK_StockCount_Ended CHECK
    (
        (Status = 'Open' AND EndedAt IS NULL AND EndedBy IS NULL)
        OR (Status <> 'Open' AND EndedAt IS NOT NULL AND EndedBy IS NOT NULL AND EndedBy <> N'')
    )
);

CREATE UNIQUE NONCLUSTERED INDEX UX_StockCount_OneOpenPerLocation ON cnt.StockCount (LocationCode)
WHERE Status = 'Open';

-- Every scan as it came in. Nothing here is changed or deleted: a mistake is taken back by a scan with a negative
-- quantity, and a recount only leaves older scans out of the sum.
CREATE TABLE cnt.Scan
(
    StockCountId   int               NOT NULL,
    ScanNo         int               IDENTITY (1, 1) NOT NULL,
    ScanId         uniqueidentifier  NOT NULL,  -- the app's own, so that a scan sent twice is stored once
    ItemNo         nvarchar(20)      NOT NULL,
    VariantCode    nvarchar(10)      NOT NULL,
    Quantity       int               NOT NULL,  -- 0 says that somebody looked and found none
    Shelf          nvarchar(20)      NOT NULL,
    CountedBy      nvarchar(50)      NOT NULL,
    ScannedAt      datetime2(0)      NOT NULL,  -- by the clock of the computer that scanned
    ReceivedAt     datetime2(0)      NOT NULL CONSTRAINT DF_Scan_ReceivedAt DEFAULT (SYSUTCDATETIME()),
    -- What the app had last heard from the server when it scanned: the ledger's newest entry and the newest recount. A
    -- scan can arrive hours late, and these say what it could not have known.
    LedgerEntryNo  int               NOT NULL,
    RecountNo      int               NOT NULL,
    CONSTRAINT PK_Scan PRIMARY KEY CLUSTERED (StockCountId, ScanNo),
    CONSTRAINT FK_Scan_StockCount FOREIGN KEY (StockCountId) REFERENCES cnt.StockCount (StockCountId),
    CONSTRAINT CK_Scan_Quantity CHECK (Quantity BETWEEN -9999 AND 9999),
    CONSTRAINT CK_Scan_CountedBy CHECK (CountedBy <> N''),
    CONSTRAINT CK_Scan_LedgerEntryNo CHECK (LedgerEntryNo >= 0),
    CONSTRAINT CK_Scan_RecountNo CHECK (RecountNo >= 0)
);

-- cnt.RecordScans leaves out what is stored already, and this makes sure of it. The option IGNORE_DUP_KEY would do the
-- same with less code, but it locks the ranges between the ids, and apps that send at the same moment block each other.
CREATE UNIQUE NONCLUSTERED INDEX UX_Scan_ScanId ON cnt.Scan (StockCountId, ScanId);

-- An item to count again. The scans before it no longer count, whenever they arrive.
CREATE TABLE cnt.Recount
(
    StockCountId  int           NOT NULL,
    RecountNo     int           IDENTITY (1, 1) NOT NULL,
    ItemNo        nvarchar(20)  NOT NULL,
    VariantCode   nvarchar(10)  NOT NULL,
    AskedAt       datetime2(0)  NOT NULL CONSTRAINT DF_Recount_AskedAt DEFAULT (SYSUTCDATETIME()),
    AskedBy       nvarchar(50)  NOT NULL,
    CONSTRAINT PK_Recount PRIMARY KEY CLUSTERED (StockCountId, RecountNo),
    CONSTRAINT FK_Recount_StockCount FOREIGN KEY (StockCountId) REFERENCES cnt.StockCount (StockCountId),
    CONSTRAINT CK_Recount_AskedBy CHECK (AskedBy <> N'')
);

-- The result, written once, when the count is closed: every item that was counted or that the ledger has in stock.
CREATE TABLE cnt.StockCountLine
(
    StockCountId   int             NOT NULL,
    ItemNo         nvarchar(20)    NOT NULL,
    VariantCode    nvarchar(10)    NOT NULL,
    BookQty        decimal(19, 5)  NOT NULL,
    CountedQty     int             NOT NULL,
    WasScanned     bit             NOT NULL,  -- 0: nobody found it, and closing the count took that for none left
    UnitCost       decimal(19, 5)  NOT NULL,
    DifferenceQty  AS (CAST(CountedQty - BookQty AS decimal(19, 5))) PERSISTED,
    CONSTRAINT PK_StockCountLine PRIMARY KEY CLUSTERED (StockCountId, ItemNo, VariantCode),
    CONSTRAINT FK_StockCountLine_StockCount FOREIGN KEY (StockCountId) REFERENCES cnt.StockCount (StockCountId),
    CONSTRAINT CK_StockCountLine_CountedQty CHECK (CountedQty >= 0),
    CONSTRAINT CK_StockCountLine_WasScanned CHECK (WasScanned = 1 OR CountedQty = 0)
);
GO

-- Whoever counts does not get to see what the books say. The supervisor may do everything, and the counter what
-- R__14_cnt_count.sql grants procedure by procedure.
CREATE ROLE StockCounter;
CREATE ROLE StockCountSupervisor;
GO
GRANT EXECUTE ON SCHEMA::cnt TO StockCountSupervisor;
GO
