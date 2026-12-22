-- Tables of the lab's own code follow SQL Server's habits, not Navision's: real types, named
-- constraints, foreign keys. Navision's tables are only read; nothing here writes to them.
CREATE SCHEMA util;
GO
CREATE SCHEMA repl;
GO

-- 1, 2, 3 ... for turning a quantity into rows.
CREATE TABLE util.Number
(
    N  int  NOT NULL,
    CONSTRAINT PK_Number PRIMARY KEY CLUSTERED (N)
);

INSERT INTO util.Number (N)
SELECT 1 + a.D + 10 * b.D + 100 * c.D + 1000 * d.D
FROM (VALUES (0), (1), (2), (3), (4), (5), (6), (7), (8), (9)) AS a (D)
CROSS JOIN (VALUES (0), (1), (2), (3), (4), (5), (6), (7), (8), (9)) AS b (D)
CROSS JOIN (VALUES (0), (1), (2), (3), (4), (5), (6), (7), (8), (9)) AS c (D)
CROSS JOIN (VALUES (0), (1), (2), (3), (4), (5), (6), (7), (8), (9)) AS d (D);
GO

-- A replenishment proposal: what to send from the warehouse to the stores, as of one day.
CREATE TABLE repl.Proposal
(
    ProposalId    int            IDENTITY (1, 1) NOT NULL,
    AsOfDate      date           NOT NULL,
    HistoryDays   int            NOT NULL,
    LeadTimeDays  int            NOT NULL,
    ReviewDays    int            NOT NULL,
    SafetyDays    int            NOT NULL,
    Status        varchar(10)    NOT NULL CONSTRAINT DF_Proposal_Status DEFAULT ('Draft'),
    CreatedAt     datetime2(0)   NOT NULL CONSTRAINT DF_Proposal_CreatedAt DEFAULT (SYSUTCDATETIME()),
    CreatedBy     nvarchar(128)  NOT NULL CONSTRAINT DF_Proposal_CreatedBy DEFAULT (ORIGINAL_LOGIN()),
    CONSTRAINT PK_Proposal PRIMARY KEY CLUSTERED (ProposalId),
    CONSTRAINT CK_Proposal_Status CHECK (Status IN ('Draft', 'Released', 'Cancelled')),
    CONSTRAINT CK_Proposal_HistoryDays CHECK (HistoryDays BETWEEN 7 AND 365),
    CONSTRAINT CK_Proposal_LeadTimeDays CHECK (LeadTimeDays BETWEEN 0 AND 60),
    CONSTRAINT CK_Proposal_ReviewDays CHECK (ReviewDays BETWEEN 1 AND 60),
    CONSTRAINT CK_Proposal_SafetyDays CHECK (SafetyDays BETWEEN 0 AND 60)
);

-- A day has one draft at most. Calculating it again cancels the draft before it.
CREATE UNIQUE NONCLUSTERED INDEX UX_Proposal_OneDraftADay ON repl.Proposal (AsOfDate) WHERE Status = 'Draft';

-- One line per store and item that needs goods. Everything the quantity was worked out from is kept
-- beside it, so a planner can see why a line asks for what it asks.
CREATE TABLE repl.ProposalLine
(
    ProposalId    int             NOT NULL,
    LocationCode  nvarchar(10)    NOT NULL,
    ItemNo        nvarchar(20)    NOT NULL,
    VariantCode   nvarchar(10)    NOT NULL,
    SourceCode    nvarchar(10)    NOT NULL,
    SoldQty       decimal(19, 5)  NOT NULL,
    DaysInStock   int             NOT NULL,
    DailyDemand   decimal(19, 5)  NOT NULL,
    OnHandQty     decimal(19, 5)  NOT NULL,
    IncomingQty   decimal(19, 5)  NOT NULL,
    TargetQty     decimal(19, 5)  NOT NULL,
    PackSize      decimal(19, 5)  NOT NULL,
    NeededQty     decimal(19, 5)  NOT NULL,
    AllocatedQty  decimal(19, 5)  NOT NULL,
    CONSTRAINT PK_ProposalLine PRIMARY KEY CLUSTERED (ProposalId, LocationCode, ItemNo, VariantCode),
    CONSTRAINT FK_ProposalLine_Proposal FOREIGN KEY (ProposalId) REFERENCES repl.Proposal (ProposalId),
    CONSTRAINT CK_ProposalLine_PackSize CHECK (PackSize > 0),
    CONSTRAINT CK_ProposalLine_NeededQty CHECK (NeededQty > 0 AND NeededQty % PackSize = 0),
    CONSTRAINT CK_ProposalLine_AllocatedQty
        CHECK (AllocatedQty >= 0 AND AllocatedQty <= NeededQty AND AllocatedQty % PackSize = 0)
);
GO
