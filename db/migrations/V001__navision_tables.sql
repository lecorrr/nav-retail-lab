-- One Navision company, "Lab Retail", as Navision keeps it in SQL Server: a table per company and
-- table name, a timestamp (rowversion) column first, every column NOT NULL and no defaults. Dots,
-- slashes and similar characters in a field name become underscores: "No." is stored as [No_].
--
-- Navision keeps no foreign keys or check constraints in SQL, because its own code enforces them.
-- The tables below follow that; ops.CheckLedgers looks for what the missing constraints let through.
--
-- Each table holds the fields this lab reads and the fields its keys need. Names, types and lengths are
-- those of Microsoft's base application, version 15. docs/navision-notes.md explains the conventions.

CREATE TABLE dbo.[Lab Retail$Location]
(
    [timestamp]                    timestamp        NOT NULL,
    [Code]                         nvarchar(10)     NOT NULL,
    [Name]                         nvarchar(100)    NOT NULL,
    [City]                         nvarchar(30)     NOT NULL,
    [Country_Region Code]          nvarchar(10)     NOT NULL,
    [Use As In-Transit]            tinyint          NOT NULL,
    CONSTRAINT [Lab Retail$Location$0] PRIMARY KEY CLUSTERED ([Code])
);

CREATE TABLE dbo.[Lab Retail$Vendor]
(
    [timestamp]                    timestamp        NOT NULL,
    [No_]                          nvarchar(20)     NOT NULL,
    [Name]                         nvarchar(100)    NOT NULL,
    [Search Name]                  nvarchar(100)    NOT NULL,
    [Vendor Posting Group]         nvarchar(20)     NOT NULL,
    [Currency Code]                nvarchar(10)     NOT NULL,
    [Country_Region Code]          nvarchar(10)     NOT NULL,
    [Blocked]                      int              NOT NULL,
    CONSTRAINT [Lab Retail$Vendor$0] PRIMARY KEY CLUSTERED ([No_])
);

CREATE TABLE dbo.[Lab Retail$Item Category]
(
    [timestamp]                    timestamp        NOT NULL,
    [Code]                         nvarchar(20)     NOT NULL,
    [Parent Category]              nvarchar(20)     NOT NULL,
    [Description]                  nvarchar(100)    NOT NULL,
    [Indentation]                  int              NOT NULL,
    [Presentation Order]           int              NOT NULL,
    [Has Children]                 tinyint          NOT NULL,
    CONSTRAINT [Lab Retail$Item Category$0] PRIMARY KEY CLUSTERED ([Code])
);

CREATE TABLE dbo.[Lab Retail$Item]
(
    [timestamp]                    timestamp        NOT NULL,
    [No_]                          nvarchar(20)     NOT NULL,
    [Description]                  nvarchar(100)    NOT NULL,
    [Search Description]           nvarchar(100)    NOT NULL,
    [Base Unit of Measure]         nvarchar(10)     NOT NULL,
    [Type]                         int              NOT NULL,
    [Inventory Posting Group]      nvarchar(20)     NOT NULL,
    [Unit Price]                   decimal(38, 20)  NOT NULL,
    [Costing Method]               int              NOT NULL,
    [Unit Cost]                    decimal(38, 20)  NOT NULL,
    [Last Direct Cost]             decimal(38, 20)  NOT NULL,
    [Vendor No_]                   nvarchar(20)     NOT NULL,
    [Vendor Item No_]              nvarchar(50)     NOT NULL,
    [Blocked]                      tinyint          NOT NULL,
    [Last Date Modified]           datetime         NOT NULL,
    [Price Includes VAT]           tinyint          NOT NULL,
    [Gen_ Prod_ Posting Group]     nvarchar(20)     NOT NULL,
    [VAT Prod_ Posting Group]      nvarchar(20)     NOT NULL,
    [Order Multiple]               decimal(38, 20)  NOT NULL,
    [Item Category Code]           nvarchar(20)     NOT NULL,
    CONSTRAINT [Lab Retail$Item$0] PRIMARY KEY CLUSTERED ([No_])
);

CREATE TABLE dbo.[Lab Retail$Stockkeeping Unit]
(
    [timestamp]                    timestamp        NOT NULL,
    [Item No_]                     nvarchar(20)     NOT NULL,
    [Variant Code]                 nvarchar(10)     NOT NULL,
    [Location Code]                nvarchar(10)     NOT NULL,
    [Vendor No_]                   nvarchar(20)     NOT NULL,
    [Reorder Point]                decimal(38, 20)  NOT NULL,
    [Maximum Inventory]            decimal(38, 20)  NOT NULL,
    [Last Date Modified]           datetime         NOT NULL,
    [Safety Stock Quantity]        decimal(38, 20)  NOT NULL,
    [Order Multiple]               decimal(38, 20)  NOT NULL,
    [Replenishment System]         int              NOT NULL,
    [Reordering Policy]            int              NOT NULL,
    [Transfer-from Code]           nvarchar(10)     NOT NULL,
    CONSTRAINT [Lab Retail$Stockkeeping Unit$0] PRIMARY KEY CLUSTERED ([Location Code], [Item No_], [Variant Code])
);

CREATE TABLE dbo.[Lab Retail$Transfer Header]
(
    [timestamp]                    timestamp        NOT NULL,
    [No_]                          nvarchar(20)     NOT NULL,
    [Transfer-from Code]           nvarchar(10)     NOT NULL,
    [Transfer-to Code]             nvarchar(10)     NOT NULL,
    [Posting Date]                 datetime         NOT NULL,
    [Shipment Date]                datetime         NOT NULL,
    [Receipt Date]                 datetime         NOT NULL,
    [Status]                       int              NOT NULL,
    [In-Transit Code]              nvarchar(10)     NOT NULL,
    [Last Shipment No_]            nvarchar(20)     NOT NULL,
    CONSTRAINT [Lab Retail$Transfer Header$0] PRIMARY KEY CLUSTERED ([No_])
);

CREATE TABLE dbo.[Lab Retail$Transfer Line]
(
    [timestamp]                    timestamp        NOT NULL,
    [Document No_]                 nvarchar(20)     NOT NULL,
    [Line No_]                     int              NOT NULL,
    [Item No_]                     nvarchar(20)     NOT NULL,
    [Quantity]                     decimal(38, 20)  NOT NULL,
    [Quantity Shipped]             decimal(38, 20)  NOT NULL,
    [Quantity Received]            decimal(38, 20)  NOT NULL,
    [Status]                       int              NOT NULL,
    [Description]                  nvarchar(100)    NOT NULL,
    [Outstanding Qty_ (Base)]      decimal(38, 20)  NOT NULL,
    [Unit of Measure Code]         nvarchar(10)     NOT NULL,
    [Variant Code]                 nvarchar(10)     NOT NULL,
    [In-Transit Code]              nvarchar(10)     NOT NULL,
    [Qty_ in Transit (Base)]       decimal(38, 20)  NOT NULL,
    [Transfer-from Code]           nvarchar(10)     NOT NULL,
    [Transfer-to Code]             nvarchar(10)     NOT NULL,
    [Shipment Date]                datetime         NOT NULL,
    [Receipt Date]                 datetime         NOT NULL,
    [Derived From Line No_]        int              NOT NULL,
    CONSTRAINT [Lab Retail$Transfer Line$0] PRIMARY KEY CLUSTERED ([Document No_], [Line No_])
);

CREATE TABLE dbo.[Lab Retail$Item Ledger Entry]
(
    [timestamp]                    timestamp        NOT NULL,
    [Entry No_]                    int              NOT NULL,
    [Item No_]                     nvarchar(20)     NOT NULL,
    [Posting Date]                 datetime         NOT NULL,
    [Entry Type]                   int              NOT NULL,
    [Source No_]                   nvarchar(20)     NOT NULL,
    [Document No_]                 nvarchar(20)     NOT NULL,
    [Description]                  nvarchar(100)    NOT NULL,
    [Location Code]                nvarchar(10)     NOT NULL,
    [Quantity]                     decimal(38, 20)  NOT NULL,
    [Remaining Quantity]           decimal(38, 20)  NOT NULL,
    [Invoiced Quantity]            decimal(38, 20)  NOT NULL,
    [Applies-to Entry]             int              NOT NULL,
    [Open]                         tinyint          NOT NULL,
    [Global Dimension 1 Code]      nvarchar(20)     NOT NULL,
    [Global Dimension 2 Code]      nvarchar(20)     NOT NULL,
    [Positive]                     tinyint          NOT NULL,
    [Source Type]                  int              NOT NULL,
    [Drop Shipment]                tinyint          NOT NULL,
    [Document Date]                datetime         NOT NULL,
    [External Document No_]        nvarchar(35)     NOT NULL,
    [Document Type]                int              NOT NULL,
    [Document Line No_]            int              NOT NULL,
    [Order Type]                   int              NOT NULL,
    [Order No_]                    nvarchar(20)     NOT NULL,
    [Order Line No_]               int              NOT NULL,
    [Dimension Set ID]             int              NOT NULL,
    [Variant Code]                 nvarchar(10)     NOT NULL,
    [Qty_ per Unit of Measure]     decimal(38, 20)  NOT NULL,
    [Unit of Measure Code]         nvarchar(10)     NOT NULL,
    [Item Category Code]           nvarchar(20)     NOT NULL,
    [Completely Invoiced]          tinyint          NOT NULL,
    [Last Invoice Date]            datetime         NOT NULL,
    CONSTRAINT [Lab Retail$Item Ledger Entry$0] PRIMARY KEY CLUSTERED ([Entry No_])
);

CREATE TABLE dbo.[Lab Retail$Value Entry]
(
    [timestamp]                    timestamp        NOT NULL,
    [Entry No_]                    int              NOT NULL,
    [Item No_]                     nvarchar(20)     NOT NULL,
    [Posting Date]                 datetime         NOT NULL,
    [Item Ledger Entry Type]       int              NOT NULL,
    [Source No_]                   nvarchar(20)     NOT NULL,
    [Document No_]                 nvarchar(20)     NOT NULL,
    [Description]                  nvarchar(100)    NOT NULL,
    [Location Code]                nvarchar(10)     NOT NULL,
    [Inventory Posting Group]      nvarchar(20)     NOT NULL,
    [Item Ledger Entry No_]        int              NOT NULL,
    [Valued Quantity]              decimal(38, 20)  NOT NULL,
    [Item Ledger Entry Quantity]   decimal(38, 20)  NOT NULL,
    [Invoiced Quantity]            decimal(38, 20)  NOT NULL,
    [Cost per Unit]                decimal(38, 20)  NOT NULL,
    [Sales Amount (Actual)]        decimal(38, 20)  NOT NULL,
    [Discount Amount]              decimal(38, 20)  NOT NULL,
    [User ID]                      nvarchar(50)     NOT NULL,
    [Source Code]                  nvarchar(10)     NOT NULL,
    [Global Dimension 1 Code]      nvarchar(20)     NOT NULL,
    [Global Dimension 2 Code]      nvarchar(20)     NOT NULL,
    [Source Type]                  int              NOT NULL,
    [Cost Amount (Actual)]         decimal(38, 20)  NOT NULL,
    [Cost Posted to G_L]           decimal(38, 20)  NOT NULL,
    [Drop Shipment]                tinyint          NOT NULL,
    [Gen_ Bus_ Posting Group]      nvarchar(20)     NOT NULL,
    [Gen_ Prod_ Posting Group]     nvarchar(20)     NOT NULL,
    [Document Date]                datetime         NOT NULL,
    [External Document No_]        nvarchar(35)     NOT NULL,
    [Document Type]                int              NOT NULL,
    [Document Line No_]            int              NOT NULL,
    [Order Type]                   int              NOT NULL,
    [Order No_]                    nvarchar(20)     NOT NULL,
    [Order Line No_]               int              NOT NULL,
    [Expected Cost]                tinyint          NOT NULL,
    [Item Charge No_]              nvarchar(20)     NOT NULL,
    [Inventoriable]                tinyint          NOT NULL,
    [Valuation Date]               datetime         NOT NULL,
    [Entry Type]                   int              NOT NULL,
    [Variance Type]                int              NOT NULL,
    [Purchase Amount (Actual)]     decimal(38, 20)  NOT NULL,
    [Sales Amount (Expected)]      decimal(38, 20)  NOT NULL,
    [Cost Amount (Expected)]       decimal(38, 20)  NOT NULL,
    [Cost Amount (Non-Invtbl_)]    decimal(38, 20)  NOT NULL,
    [Expected Cost Posted to G_L]  decimal(38, 20)  NOT NULL,
    [Dimension Set ID]             int              NOT NULL,
    [Variant Code]                 nvarchar(10)     NOT NULL,
    CONSTRAINT [Lab Retail$Value Entry$0] PRIMARY KEY CLUSTERED ([Entry No_])
);
