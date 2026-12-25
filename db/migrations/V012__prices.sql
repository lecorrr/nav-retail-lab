-- Prices as Navision keeps them: a line for each price and each discount, with a period and with whom it is for:
-- everybody, a group of customers or one of them. The tables follow the conventions explained in V001, with the fields
-- that this code reads and those of the keys.
--
-- Every store sells to a customer that has the store's own code, and with it the prices of that store. The web shop has
-- a customer too.

CREATE TABLE dbo.[Lab Retail$Customer Price Group]
(
    [timestamp]                    timestamp        NOT NULL,
    [Code]                         nvarchar(10)     NOT NULL,
    [Description]                  nvarchar(100)    NOT NULL,
    CONSTRAINT [Lab Retail$Customer Price Group$0] PRIMARY KEY CLUSTERED ([Code])
);

CREATE TABLE dbo.[Lab Retail$Customer Discount Group]
(
    [timestamp]                    timestamp        NOT NULL,
    [Code]                         nvarchar(20)     NOT NULL,
    [Description]                  nvarchar(100)    NOT NULL,
    CONSTRAINT [Lab Retail$Customer Discount Group$0] PRIMARY KEY CLUSTERED ([Code])
);

CREATE TABLE dbo.[Lab Retail$Item Discount Group]
(
    [timestamp]                    timestamp        NOT NULL,
    [Code]                         nvarchar(20)     NOT NULL,
    [Description]                  nvarchar(100)    NOT NULL,
    CONSTRAINT [Lab Retail$Item Discount Group$0] PRIMARY KEY CLUSTERED ([Code])
);

CREATE TABLE dbo.[Lab Retail$VAT Posting Setup]
(
    [timestamp]                    timestamp        NOT NULL,
    [VAT Bus_ Posting Group]       nvarchar(20)     NOT NULL,
    [VAT Prod_ Posting Group]      nvarchar(20)     NOT NULL,
    [VAT _]                        decimal(38, 20)  NOT NULL,
    CONSTRAINT [Lab Retail$VAT Posting Setup$0]
        PRIMARY KEY CLUSTERED ([VAT Bus_ Posting Group], [VAT Prod_ Posting Group])
);

CREATE TABLE dbo.[Lab Retail$Customer]
(
    [timestamp]                    timestamp        NOT NULL,
    [No_]                          nvarchar(20)     NOT NULL,
    [Name]                         nvarchar(100)    NOT NULL,
    [Customer Price Group]         nvarchar(10)     NOT NULL,
    [Customer Disc_ Group]         nvarchar(20)     NOT NULL,
    [VAT Bus_ Posting Group]       nvarchar(20)     NOT NULL,
    [Allow Line Disc_]             tinyint          NOT NULL,
    CONSTRAINT [Lab Retail$Customer$0] PRIMARY KEY CLUSTERED ([No_])
);

CREATE TABLE dbo.[Lab Retail$Sales Price]
(
    [timestamp]                    timestamp        NOT NULL,
    [Item No_]                     nvarchar(20)     NOT NULL,
    [Sales Type]                   int              NOT NULL,  -- 0 customer, 1 price group, 2 everybody, 3 campaign
    [Sales Code]                   nvarchar(20)     NOT NULL,
    [Starting Date]                datetime         NOT NULL,
    [Currency Code]                nvarchar(10)     NOT NULL,
    [Variant Code]                 nvarchar(10)     NOT NULL,
    [Unit of Measure Code]         nvarchar(10)     NOT NULL,
    [Minimum Quantity]             decimal(38, 20)  NOT NULL,
    [Unit Price]                   decimal(38, 20)  NOT NULL,
    [Price Includes VAT]           tinyint          NOT NULL,
    [Ending Date]                  datetime         NOT NULL,
    [Allow Line Disc_]             tinyint          NOT NULL,
    CONSTRAINT [Lab Retail$Sales Price$0] PRIMARY KEY CLUSTERED
    (
        [Item No_], [Sales Type], [Sales Code], [Starting Date], [Currency Code], [Variant Code],
        [Unit of Measure Code], [Minimum Quantity]
    )
);

CREATE TABLE dbo.[Lab Retail$Sales Line Discount]
(
    [timestamp]                    timestamp        NOT NULL,
    [Type]                         int              NOT NULL,  -- 0 item, 1 item discount group
    [Code]                         nvarchar(20)     NOT NULL,
    [Sales Type]                   int              NOT NULL,  -- 0 customer, 1 discount group, 2 everybody, 3 campaign
    [Sales Code]                   nvarchar(20)     NOT NULL,
    [Starting Date]                datetime         NOT NULL,
    [Currency Code]                nvarchar(10)     NOT NULL,
    [Variant Code]                 nvarchar(10)     NOT NULL,
    [Unit of Measure Code]         nvarchar(10)     NOT NULL,
    [Minimum Quantity]             decimal(38, 20)  NOT NULL,
    [Line Discount _]              decimal(38, 20)  NOT NULL,
    [Ending Date]                  datetime         NOT NULL,
    CONSTRAINT [Lab Retail$Sales Line Discount$0] PRIMARY KEY CLUSTERED
    (
        [Type], [Code], [Sales Type], [Sales Code], [Starting Date], [Currency Code], [Variant Code],
        [Unit of Measure Code], [Minimum Quantity]
    )
);

-- The items that are there get an empty code. The default goes again, because Navision's tables have none.
ALTER TABLE dbo.[Lab Retail$Item] ADD [Item Disc_ Group] nvarchar(20) NOT NULL
CONSTRAINT [Lab Retail$Item$Item Disc_ Group] DEFAULT (N'');
ALTER TABLE dbo.[Lab Retail$Item] DROP CONSTRAINT [Lab Retail$Item$Item Disc_ Group];
GO

CREATE SYNONYM nav.[Customer Price Group] FOR dbo.[Lab Retail$Customer Price Group];
CREATE SYNONYM nav.[Customer Discount Group] FOR dbo.[Lab Retail$Customer Discount Group];
CREATE SYNONYM nav.[Item Discount Group] FOR dbo.[Lab Retail$Item Discount Group];
CREATE SYNONYM nav.[VAT Posting Setup] FOR dbo.[Lab Retail$VAT Posting Setup];
CREATE SYNONYM nav.[Customer] FOR dbo.[Lab Retail$Customer];
CREATE SYNONYM nav.[Sales Price] FOR dbo.[Lab Retail$Sales Price];
CREATE SYNONYM nav.[Sales Line Discount] FOR dbo.[Lab Retail$Sales Line Discount];
GO

-- For the rule that says what something costs. Reports and web orders use the same one.
CREATE SCHEMA price;
GO
