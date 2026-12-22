-- The made-up chain behind the ledgers: 40 stores, one warehouse, eight categories of children's
-- goods. sim.LoadCompany plays its trade week by week; the same scale and seed give the same company.
CREATE SCHEMA sim;
GO

CREATE TABLE sim.Scale
(
    Name           varchar(10)  NOT NULL,
    Stores         int          NOT NULL,
    Items          int          NOT NULL,
    ItemsPerStore  int          NOT NULL,
    Weeks          int          NOT NULL,
    CONSTRAINT PK_Scale PRIMARY KEY CLUSTERED (Name),
    CONSTRAINT CK_Scale_Stores CHECK (Stores BETWEEN 1 AND 40),
    CONSTRAINT CK_Scale_Items CHECK (Items BETWEEN 1 AND 10000),
    CONSTRAINT CK_Scale_ItemsPerStore CHECK (ItemsPerStore BETWEEN 1 AND Items),
    CONSTRAINT CK_Scale_Weeks CHECK (Weeks BETWEEN 1 AND 520)
);

INSERT INTO sim.Scale (Name, Stores, Items, ItemsPerStore, Weeks)
VALUES
    ('tiny', 3, 60, 40, 12),
    ('small', 10, 600, 300, 52),
    ('full', 40, 6000, 1000, 104);

CREATE TABLE sim.Store
(
    StoreNo  int            NOT NULL,
    City     nvarchar(30)   NOT NULL,
    Weight   decimal(4, 2)  NOT NULL,
    CONSTRAINT PK_Store PRIMARY KEY CLUSTERED (StoreNo),
    CONSTRAINT CK_Store_Weight CHECK (Weight > 0)
);

INSERT INTO sim.Store (StoreNo, City, Weight)
VALUES
    (1, N'Київ', 1.80), (2, N'Одеса', 1.60), (3, N'Львів', 1.40), (4, N'Дніпро', 1.35), (5, N'Харків', 1.30),
    (6, N'Київ', 1.65), (7, N'Одеса', 1.25), (8, N'Вінниця', 1.10), (9, N'Київ', 1.50), (10, N'Запоріжжя', 0.95),
    (11, N'Львів', 1.15), (12, N'Дніпро', 1.10), (13, N'Київ', 1.40), (14, N'Полтава', 0.90), (15, N'Черкаси', 0.85),
    (16, N'Хмельницький', 0.95), (17, N'Одеса', 1.05), (18, N'Харків', 0.95), (19, N'Київ', 1.30),
    (20, N'Житомир', 0.80), (21, N'Рівне', 0.80), (22, N'Івано-Франківськ', 0.90), (23, N'Тернопіль', 0.75),
    (24, N'Луцьк', 0.75), (25, N'Київ', 1.20), (26, N'Чернігів', 0.70), (27, N'Миколаїв', 0.80),
    (28, N'Кривий Ріг', 0.85), (29, N'Вінниця', 0.80), (30, N'Львів', 0.95), (31, N'Дніпро', 0.90),
    (32, N'Київ', 1.10), (33, N'Суми', 0.65), (34, N'Чернівці', 0.75), (35, N'Ужгород', 0.70),
    (36, N'Кропивницький', 0.65), (37, N'Харків', 0.80), (38, N'Одеса', 0.90), (39, N'Запоріжжя', 0.70),
    (40, N'Київ', 0.95);

-- ShareFrom and ShareTo split items over the categories (0 to 100). CostShare is the purchase cost
-- as a part of the price without VAT; WeeklyMean is what an average store sells of one item a week.
CREATE TABLE sim.Category
(
    Code         nvarchar(20)   NOT NULL,
    CategoryNo   int            NOT NULL,
    Description  nvarchar(100)  NOT NULL,
    ShareFrom    int            NOT NULL,
    ShareTo      int            NOT NULL,
    MinPrice     decimal(9, 2)  NOT NULL,
    MaxPrice     decimal(9, 2)  NOT NULL,
    CostShare    decimal(4, 2)  NOT NULL,
    WeeklyMean   decimal(6, 2)  NOT NULL,
    PackSize     int            NOT NULL,
    CONSTRAINT PK_Category PRIMARY KEY CLUSTERED (Code),
    CONSTRAINT UQ_Category_CategoryNo UNIQUE (CategoryNo),
    CONSTRAINT CK_Category_Share CHECK (ShareFrom >= 0 AND ShareFrom < ShareTo AND ShareTo <= 100),
    CONSTRAINT CK_Category_Price CHECK (MinPrice > 0 AND MinPrice < MaxPrice),
    CONSTRAINT CK_Category_CostShare CHECK (CostShare > 0 AND CostShare < 1),
    CONSTRAINT CK_Category_PackSize CHECK (PackSize > 0)
);

INSERT INTO sim.Category
    (Code, CategoryNo, Description, ShareFrom, ShareTo, MinPrice, MaxPrice, CostShare, WeeklyMean, PackSize)
VALUES
    (N'TOYS', 1, N'Іграшки', 0, 30, 150, 3500, 0.58, 0.90, 2),
    (N'CLOTHES', 2, N'Одяг', 30, 55, 250, 2200, 0.50, 0.60, 3),
    (N'SHOES', 3, N'Взуття', 55, 65, 600, 3200, 0.55, 0.35, 1),
    (N'DIAPERS', 4, N'Підгузки', 65, 68, 250, 1200, 0.85, 6.00, 4),
    (N'FOOD', 5, N'Дитяче харчування', 68, 80, 35, 650, 0.80, 7.50, 6),
    (N'CARE', 6, N'Догляд і гігієна', 80, 88, 60, 700, 0.65, 2.00, 6),
    (N'STROLLERS', 7, N'Візочки та автокрісла', 88, 92, 3500, 32000, 0.72, 0.08, 1),
    (N'SCHOOL', 8, N'Школа і творчість', 92, 100, 25, 900, 0.55, 1.20, 5);

-- How far demand is above or below its yearly average, by month.
CREATE TABLE sim.Season
(
    CategoryCode  nvarchar(20)   NOT NULL,
    MonthNo       int            NOT NULL,
    Factor        decimal(4, 2)  NOT NULL,
    CONSTRAINT PK_Season PRIMARY KEY CLUSTERED (CategoryCode, MonthNo),
    CONSTRAINT FK_Season_Category FOREIGN KEY (CategoryCode) REFERENCES sim.Category (Code),
    CONSTRAINT CK_Season_MonthNo CHECK (MonthNo BETWEEN 1 AND 12),
    CONSTRAINT CK_Season_Factor CHECK (Factor > 0)
);

INSERT INTO sim.Season (CategoryCode, MonthNo, Factor)
SELECT s.CategoryCode, m.MonthNo, m.Factor
FROM
    (VALUES
        (N'TOYS', 0.80, 0.80, 0.90, 0.90, 1.00, 1.10, 0.90, 0.90, 0.90, 1.00, 1.30, 2.40),
        (N'CLOTHES', 0.80, 0.70, 1.10, 1.20, 1.10, 0.90, 0.80, 1.20, 1.30, 1.20, 1.10, 1.00),
        (N'SHOES', 0.60, 0.70, 1.30, 1.30, 1.10, 0.80, 0.70, 1.20, 1.40, 1.30, 1.00, 0.80),
        (N'DIAPERS', 1.00, 1.00, 1.00, 1.00, 1.00, 1.00, 1.00, 1.00, 1.00, 1.00, 1.00, 1.00),
        (N'FOOD', 1.00, 1.00, 1.00, 1.00, 1.00, 0.95, 0.95, 0.95, 1.00, 1.05, 1.05, 1.05),
        (N'CARE', 0.95, 0.95, 1.00, 1.00, 1.05, 1.10, 1.10, 1.05, 1.00, 0.95, 0.95, 0.95),
        (N'STROLLERS', 0.60, 0.80, 1.30, 1.50, 1.40, 1.20, 1.00, 1.00, 0.90, 0.80, 0.70, 0.60),
        (N'SCHOOL', 0.80, 0.70, 0.80, 0.70, 0.70, 0.60, 1.30, 3.50, 1.60, 0.80, 0.80, 0.90)
    ) AS s (CategoryCode, M01, M02, M03, M04, M05, M06, M07, M08, M09, M10, M11, M12)
CROSS APPLY
    (VALUES
        (1, s.M01), (2, s.M02), (3, s.M03), (4, s.M04), (5, s.M05), (6, s.M06),
        (7, s.M07), (8, s.M08), (9, s.M09), (10, s.M10), (11, s.M11), (12, s.M12)
    ) AS m (MonthNo, Factor);

-- What was loaded. One row at most.
CREATE TABLE sim.LoadedCompany
(
    OnlyRow      int           NOT NULL CONSTRAINT DF_LoadedCompany_OnlyRow DEFAULT (1),
    ScaleName    varchar(10)   NOT NULL,
    Seed         int           NOT NULL,
    FirstMonday  date          NOT NULL,
    LastDate     date          NOT NULL,
    StartedAt    datetime2(0)  NOT NULL CONSTRAINT DF_LoadedCompany_StartedAt DEFAULT (SYSUTCDATETIME()),
    FinishedAt   datetime2(0)  NULL,  -- null until every week is posted
    CONSTRAINT PK_LoadedCompany PRIMARY KEY CLUSTERED (OnlyRow),
    CONSTRAINT CK_LoadedCompany_OnlyRow CHECK (OnlyRow = 1),
    CONSTRAINT FK_LoadedCompany_Scale FOREIGN KEY (ScaleName) REFERENCES sim.Scale (Name)
);

-- The warehouse's stock of each item, and what the item costs and sells for.
CREATE TABLE sim.WarehouseItem
(
    ItemNo           nvarchar(20)    NOT NULL,
    CategoryCode     nvarchar(20)    NOT NULL,
    VendorNo         nvarchar(20)    NOT NULL,
    UnitPrice        decimal(9, 2)   NOT NULL,  -- with VAT
    BaseCost         decimal(9, 2)   NOT NULL,  -- without VAT, in the first week
    PackSize         int             NOT NULL,
    Popularity       decimal(9, 4)   NOT NULL,
    ChainWeeklyMean  decimal(12, 4)  NOT NULL,
    Stock            int             NOT NULL,
    StockValue       decimal(19, 2)  NOT NULL,
    CONSTRAINT PK_WarehouseItem PRIMARY KEY CLUSTERED (ItemNo),
    CONSTRAINT FK_WarehouseItem_Category FOREIGN KEY (CategoryCode) REFERENCES sim.Category (Code),
    CONSTRAINT CK_WarehouseItem_Stock CHECK (Stock > 0 OR (Stock = 0 AND StockValue = 0))
);

-- Each store's stock of the items it carries. No stock means no value left either.
CREATE TABLE sim.StoreItem
(
    LocationCode  nvarchar(10)    NOT NULL,
    ItemNo        nvarchar(20)    NOT NULL,
    WeeklyMean    decimal(12, 4)  NOT NULL,
    ReorderPoint  int             NOT NULL,
    OrderUpTo     int             NOT NULL,
    Stock         int             NOT NULL,
    StockValue    decimal(19, 2)  NOT NULL,
    CONSTRAINT PK_StoreItem PRIMARY KEY CLUSTERED (LocationCode, ItemNo),
    CONSTRAINT FK_StoreItem_WarehouseItem FOREIGN KEY (ItemNo) REFERENCES sim.WarehouseItem (ItemNo),
    CONSTRAINT CK_StoreItem_OrderUpTo CHECK (OrderUpTo > ReorderPoint AND ReorderPoint >= 0),
    CONSTRAINT CK_StoreItem_Stock CHECK (Stock > 0 OR (Stock = 0 AND StockValue = 0))
);

-- Goods movements waiting to be posted, like Navision's item journal. sim.PostJournal turns them
-- into ledger entries and empties the table.
CREATE TABLE sim.JournalLine
(
    JournalLineId   int             IDENTITY (1, 1) NOT NULL,
    PostingDate     date            NOT NULL,
    EntryType       int             NOT NULL,  -- 0 purchase, 1 sale, 4 transfer
    DocumentType    int             NOT NULL,  -- 2 sales invoice, 5 purchase receipt, 9 and 10 transfer
    DocumentNo      nvarchar(20)    NOT NULL,
    DocumentLineNo  int             NOT NULL,
    OrderNo         nvarchar(20)    NOT NULL,
    SourceType      int             NOT NULL,  -- 0 none, 1 customer, 2 vendor
    SourceNo        nvarchar(20)    NOT NULL,
    LocationCode    nvarchar(10)    NOT NULL,
    ItemNo          nvarchar(20)    NOT NULL,
    Quantity        int             NOT NULL,
    CostAmount      decimal(19, 2)  NOT NULL,
    SalesAmount     decimal(19, 2)  NOT NULL,
    DiscountAmount  decimal(19, 2)  NOT NULL,
    PurchaseAmount  decimal(19, 2)  NOT NULL,
    CONSTRAINT PK_JournalLine PRIMARY KEY CLUSTERED (JournalLineId),
    CONSTRAINT CK_JournalLine_EntryType CHECK (EntryType IN (0, 1, 4)),
    CONSTRAINT CK_JournalLine_Quantity CHECK (Quantity <> 0)
);
GO
