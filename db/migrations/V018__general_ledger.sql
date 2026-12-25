-- The general ledger, as far as goods are concerned. Navision keeps the value of the stock twice: item by item in the
-- value entries, and in total on the inventory accounts. A batch job carries it from the first to the second, by the
-- accounts in two setup tables. The tables follow the conventions explained in V001.

CREATE TABLE dbo.[Lab Retail$G_L Account]
(
    [timestamp]                    timestamp        NOT NULL,
    [No_]                          nvarchar(20)     NOT NULL,
    [Name]                         nvarchar(100)    NOT NULL,
    [Blocked]                      tinyint          NOT NULL,
    CONSTRAINT [Lab Retail$G_L Account$0] PRIMARY KEY CLUSTERED ([No_])
);

CREATE TABLE dbo.[Lab Retail$G_L Entry]
(
    [timestamp]                    timestamp        NOT NULL,
    [Entry No_]                    int              NOT NULL,
    [G_L Account No_]              nvarchar(20)     NOT NULL,
    [Posting Date]                 datetime         NOT NULL,
    [Document No_]                 nvarchar(20)     NOT NULL,
    [Description]                  nvarchar(100)    NOT NULL,
    [Amount]                       decimal(38, 20)  NOT NULL,  -- above zero in debit, below in credit
    [Global Dimension 1 Code]      nvarchar(20)     NOT NULL,
    [User ID]                      nvarchar(50)     NOT NULL,
    [Source Code]                  nvarchar(10)     NOT NULL,
    [System-Created Entry]         tinyint          NOT NULL,
    [VAT Amount]                   decimal(38, 20)  NOT NULL,
    [Debit Amount]                 decimal(38, 20)  NOT NULL,
    [Credit Amount]                decimal(38, 20)  NOT NULL,
    [Additional-Currency Amount]   decimal(38, 20)  NOT NULL,
    [Add_-Currency Debit Amount]   decimal(38, 20)  NOT NULL,
    [Add_-Currency Credit Amount]  decimal(38, 20)  NOT NULL,
    CONSTRAINT [Lab Retail$G_L Entry$0] PRIMARY KEY CLUSTERED ([Entry No_])
);

-- The account of the goods, by where they are and what kind they are.
CREATE TABLE dbo.[Lab Retail$Inventory Posting Setup]
(
    [timestamp]                    timestamp        NOT NULL,
    [Location Code]                nvarchar(10)     NOT NULL,
    [Invt_ Posting Group Code]     nvarchar(20)     NOT NULL,
    [Inventory Account]            nvarchar(20)     NOT NULL,
    CONSTRAINT [Lab Retail$Inventory Posting Setup$0]
        PRIMARY KEY CLUSTERED ([Location Code], [Invt_ Posting Group Code])
);

-- The other side of the same posting, by whom the goods came from or went to.
CREATE TABLE dbo.[Lab Retail$General Posting Setup]
(
    [timestamp]                    timestamp        NOT NULL,
    [Gen_ Bus_ Posting Group]      nvarchar(20)     NOT NULL,
    [Gen_ Prod_ Posting Group]     nvarchar(20)     NOT NULL,
    [COGS Account]                 nvarchar(20)     NOT NULL,
    [Inventory Adjmt_ Account]     nvarchar(20)     NOT NULL,
    [Direct Cost Applied Account]  nvarchar(20)     NOT NULL,
    CONSTRAINT [Lab Retail$General Posting Setup$0]
        PRIMARY KEY CLUSTERED ([Gen_ Bus_ Posting Group], [Gen_ Prod_ Posting Group])
);

-- The value entries whose cost waits for the batch job.
CREATE TABLE dbo.[Lab Retail$Post Value Entry to G_L]
(
    [timestamp]                    timestamp        NOT NULL,
    [Value Entry No_]              int              NOT NULL,
    [Item No_]                     nvarchar(20)     NOT NULL,
    [Posting Date]                 datetime         NOT NULL,
    CONSTRAINT [Lab Retail$Post Value Entry to G_L$0] PRIMARY KEY CLUSTERED ([Value Entry No_])
);

-- Which value entries stand behind an entry in the general ledger.
CREATE TABLE dbo.[Lab Retail$G_L - Item Ledger Relation]
(
    [timestamp]                    timestamp        NOT NULL,
    [G_L Entry No_]                int              NOT NULL,
    [Value Entry No_]              int              NOT NULL,
    CONSTRAINT [Lab Retail$G_L - Item Ledger Relation$0]
        PRIMARY KEY CLUSTERED ([G_L Entry No_], [Value Entry No_])
);

CREATE UNIQUE NONCLUSTERED INDEX [$1] ON dbo.[Lab Retail$G_L Entry]
([G_L Account No_], [Posting Date], [Entry No_]);

CREATE UNIQUE NONCLUSTERED INDEX [$1] ON dbo.[Lab Retail$G_L - Item Ledger Relation]
([Value Entry No_], [G_L Entry No_]);
GO

-- The balance of an account on any day.
CREATE VIEW dbo.[Lab Retail$G_L Entry$VSIFT$1]
WITH SCHEMABINDING
AS
SELECT
    [G_L Account No_],
    [Posting Date],
    COUNT_BIG(*) AS [$Cnt],
    SUM([Amount]) AS [SUM$Amount],
    SUM([Debit Amount]) AS [SUM$Debit Amount],
    SUM([Credit Amount]) AS [SUM$Credit Amount],
    SUM([Additional-Currency Amount]) AS [SUM$Additional-Currency Amount],
    SUM([Add_-Currency Debit Amount]) AS [SUM$Add_-Currency Debit Amount],
    SUM([Add_-Currency Credit Amount]) AS [SUM$Add_-Currency Credit Amount],
    SUM([VAT Amount]) AS [SUM$VAT Amount]
FROM dbo.[Lab Retail$G_L Entry]
GROUP BY [G_L Account No_], [Posting Date];
GO

CREATE UNIQUE CLUSTERED INDEX [VSIFTIDX] ON dbo.[Lab Retail$G_L Entry$VSIFT$1] ([G_L Account No_], [Posting Date]);
GO

CREATE SYNONYM nav.[G_L Account] FOR dbo.[Lab Retail$G_L Account];
CREATE SYNONYM nav.[G_L Entry] FOR dbo.[Lab Retail$G_L Entry];
CREATE SYNONYM nav.[Inventory Posting Setup] FOR dbo.[Lab Retail$Inventory Posting Setup];
CREATE SYNONYM nav.[General Posting Setup] FOR dbo.[Lab Retail$General Posting Setup];
CREATE SYNONYM nav.[Post Value Entry to G_L] FOR dbo.[Lab Retail$Post Value Entry to G_L];
CREATE SYNONYM nav.[G_L - Item Ledger Relation] FOR dbo.[Lab Retail$G_L - Item Ledger Relation];
GO

CREATE VIEW nav.[G_L Entry Totals]
AS
SELECT
    [G_L Account No_],
    [Posting Date],
    [SUM$Amount] AS [Amount]
FROM dbo.[Lab Retail$G_L Entry$VSIFT$1] WITH (NOEXPAND);
GO

-- Of how many weeks the general ledger has the cost. None of a company that was loaded before.
ALTER TABLE sim.LoadedCompany ADD WeeksInLedger int NOT NULL CONSTRAINT DF_LoadedCompany_WeeksInLedger DEFAULT (0);
GO

-- One more of the totals that are kept anyway: how much of the cost the general ledger has.
ALTER VIEW nav.[Value Entry Totals]
AS
SELECT
    [Item No_],
    [Posting Date],
    [Item Ledger Entry Type],
    [Location Code],
    [Variant Code],
    [SUM$Item Ledger Entry Quantity] AS [Quantity],
    [SUM$Cost Amount (Actual)] AS [Cost Amount],
    [SUM$Sales Amount (Actual)] AS [Sales Amount],
    [SUM$Cost Posted to G_L] AS [Cost Posted]
FROM dbo.[Lab Retail$Value Entry$VSIFT$3] WITH (NOEXPAND);
GO
