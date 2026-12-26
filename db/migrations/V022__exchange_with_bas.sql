-- The exchange with BAS, the accountants' program. Both sides number their messages, and each says in every message
-- which was the last one it took from the other. What the other side has not confirmed is sent again. So a message may
-- get lost, come twice or come late, and nothing is missing or there twice in the end. It is the way that programs of
-- the BAS family exchange data among themselves.
CREATE SCHEMA bas;
GO

-- How far the exchange has come. One row.
CREATE TABLE bas.Exchange
(
    OnlyRow            int               NOT NULL CONSTRAINT DF_Exchange_OnlyRow DEFAULT (1),
    BeginsOn           date              NOT NULL,  -- BAS has the books up to the day before from somewhere else
    LastSentNo         bigint            NOT NULL CONSTRAINT DF_Exchange_LastSentNo DEFAULT (0),
    ConfirmedNo        bigint            NOT NULL CONSTRAINT DF_Exchange_ConfirmedNo DEFAULT (0),  -- the last BAS took
    LastTakenNo        bigint            NOT NULL CONSTRAINT DF_Exchange_LastTakenNo DEFAULT (0),  -- of those from BAS
    -- Messages after this one say everything there is, until BAS has taken one of them.
    EverythingAfterNo  bigint            NOT NULL CONSTRAINT DF_Exchange_EverythingAfterNo DEFAULT (0),
    LastValueEntryNo   int               NOT NULL CONSTRAINT DF_Exchange_LastValueEntryNo DEFAULT (0),
    RecoveryFork       uniqueidentifier  NULL,  -- SQL Server gives a database another one when it restores it
    CONSTRAINT PK_Exchange PRIMARY KEY CLUSTERED (OnlyRow),
    CONSTRAINT CK_Exchange_OnlyRow CHECK (OnlyRow = 1),
    CONSTRAINT CK_Exchange_Numbers CHECK
    (
        ConfirmedNo >= 0 AND LastSentNo >= ConfirmedNo AND LastTakenNo >= 0
        AND EverythingAfterNo BETWEEN 0 AND LastSentNo AND LastValueEntryNo >= 0
    )
);

-- Everything that BAS has to know, as it was when somebody last looked, and how far each piece has got.
CREATE TABLE bas.Document
(
    Kind            varchar(20)    NOT NULL,
    DocumentKey     nvarchar(40)   NOT NULL,
    Day             date           NULL,      -- in the books. Null for a store or a vendor
    Content         nvarchar(max)  NOT NULL,  -- an XML element
    ChangedAt       datetime2(0)   NOT NULL CONSTRAINT DF_Document_ChangedAt DEFAULT (SYSUTCDATETIME()),
    FirstSentIn     bigint         NULL,      -- the first message with this content
    IsConfirmed     bit            NOT NULL CONSTRAINT DF_Document_IsConfirmed DEFAULT (0),
    RefusedBecause  nvarchar(250)  NULL,
    CONSTRAINT PK_Document PRIMARY KEY CLUSTERED (Kind, DocumentKey),
    CONSTRAINT CK_Document_Kind CHECK (Kind IN ('Store', 'Vendor', 'GoodsReceived', 'RetailSales')),
    CONSTRAINT CK_Document_IsConfirmed CHECK (IsConfirmed = 0 OR FirstSentIn IS NOT NULL),
    CONSTRAINT CK_Document_RefusedBecause CHECK
        (RefusedBecause IS NULL OR (FirstSentIn IS NOT NULL AND IsConfirmed = 0))
);
GO

GRANT EXECUTE ON SCHEMA::bas TO Accountant;
GO
