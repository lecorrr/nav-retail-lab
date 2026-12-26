-- Tax invoices for the days' sales in the stores. The law asks for one on every sale with VAT. For people who buy in a
-- store a company may make one a day for all of them, and one more for goods that are free of VAT.
CREATE SCHEMA vat;
GO

-- Who the company is to the tax service: its number in the register of companies, and that as a payer of VAT.
CREATE TABLE dbo.[Lab Retail$Company Information]
(
    [timestamp]                    timestamp        NOT NULL,
    [Primary Key]                  nvarchar(10)     NOT NULL,  -- blank: there is one record
    [Name]                         nvarchar(100)    NOT NULL,
    [VAT Registration No_]         nvarchar(20)     NOT NULL,
    [Registration No_]             nvarchar(20)     NOT NULL,
    CONSTRAINT [Lab Retail$Company Information$0] PRIMARY KEY CLUSTERED ([Primary Key])
);
GO

CREATE SYNONYM nav.[Company Information] FOR dbo.[Lab Retail$Company Information];
GO

-- What the form asks for besides. One row.
CREATE TABLE vat.Signer
(
    OnlyRow        int            NOT NULL CONSTRAINT DF_Signer_OnlyRow DEFAULT (1),
    TaxOfficeCode  int            NOT NULL,  -- four digits: the region and the office in it
    Name           nvarchar(100)  NOT NULL,
    PersonalTaxNo  nvarchar(10)   NOT NULL,
    CONSTRAINT PK_Signer PRIMARY KEY CLUSTERED (OnlyRow),
    CONSTRAINT CK_Signer_OnlyRow CHECK (OnlyRow = 1),
    CONSTRAINT CK_Signer_TaxOfficeCode CHECK (TaxOfficeCode BETWEEN 100 AND 9999),
    CONSTRAINT CK_Signer_Name CHECK (Name <> N''),
    CONSTRAINT CK_Signer_PersonalTaxNo CHECK (PersonalTaxNo LIKE REPLICATE(N'[0-9]', 10))
);

-- A unit of measure as the form has it, with its number in the state classifier.
CREATE TABLE vat.Unit
(
    UnitOfMeasureCode  nvarchar(10)  NOT NULL,
    Name               nvarchar(10)  NOT NULL,
    ClassifierCode     nvarchar(4)   NOT NULL,
    CONSTRAINT PK_Unit PRIMARY KEY CLUSTERED (UnitOfMeasureCode),
    CONSTRAINT CK_Unit_ClassifierCode CHECK (ClassifierCode LIKE N'[0-9][0-9][0-9][0-9]')
);

INSERT INTO vat.Unit (UnitOfMeasureCode, Name, ClassifierCode)
VALUES (N'ШТ', N'шт', N'2009');

-- Why goods of a VAT posting group are sold without VAT: the benefit's code in the tax service's list, and the article
-- of the law.
CREATE TABLE vat.Exemption
(
    VatProdPostingGroup  nvarchar(20)   NOT NULL,
    BenefitCode          int            NOT NULL,
    LegalBasis           nvarchar(250)  NOT NULL,
    CONSTRAINT PK_Exemption PRIMARY KEY CLUSTERED (VatProdPostingGroup),
    CONSTRAINT CK_Exemption_BenefitCode CHECK (BenefitCode BETWEEN 1 AND 99999999),
    CONSTRAINT CK_Exemption_LegalBasis CHECK (LegalBasis <> N'')
);

-- An invoice is made once and never changed. Its number follows from its day: 12310 for 31 December, and 12311 for the
-- goods without VAT. So it keeps its number when a database that was restored makes it again, and the tax service does
-- not register the same number twice for a day.
CREATE TABLE vat.Invoice
(
    InvoiceId  int   IDENTITY (1, 1) NOT NULL,
    Day        date  NOT NULL,
    IsExempt   bit   NOT NULL,  -- 1 for the goods without VAT
    InvoiceNo  AS MONTH(Day) * 1000 + DAY(Day) * 10 + CAST(IsExempt AS int),
    MadeOn     date  NOT NULL,  -- goes into the file, so that it is the same file whenever it is written again
    CONSTRAINT PK_Invoice PRIMARY KEY CLUSTERED (InvoiceId),
    CONSTRAINT UQ_Invoice_Day UNIQUE (Day, IsExempt)
);

CREATE TABLE vat.InvoiceLine
(
    InvoiceId    int              NOT NULL,
    Position     int              NOT NULL,
    ItemNo       nvarchar(20)     NOT NULL,
    Description  nvarchar(100)    NOT NULL,
    TariffNo     nvarchar(10)     NOT NULL,
    IsImported   bit              NOT NULL,
    UnitName     nvarchar(10)     NOT NULL,
    UnitCode     nvarchar(4)      NOT NULL,
    Quantity     decimal(15, 3)   NOT NULL,
    UnitPrice    decimal(28, 12)  NOT NULL,  -- without VAT, and so exact that the quantity times it is the base
    RateCode     int              NOT NULL,  -- the VAT rate, or 903 for goods without VAT
    BenefitCode  int              NULL,      -- null for goods with VAT
    Amount       decimal(19, 2)   NOT NULL,  -- with VAT, what the customers paid
    BaseAmount   decimal(19, 2)   NOT NULL,  -- what the VAT is reckoned from
    VatAmount    decimal(19, 6)   NOT NULL,
    CONSTRAINT PK_InvoiceLine PRIMARY KEY CLUSTERED (InvoiceId, Position),
    CONSTRAINT FK_InvoiceLine_Invoice FOREIGN KEY (InvoiceId) REFERENCES vat.Invoice (InvoiceId),
    -- The form has room for 99,999 lines.
    CONSTRAINT CK_InvoiceLine_Position CHECK (Position BETWEEN 1 AND 99999),
    CONSTRAINT CK_InvoiceLine_Quantity CHECK (Quantity > 0),
    CONSTRAINT CK_InvoiceLine_RateCode CHECK
        ((RateCode IN (7, 14, 20) AND BenefitCode IS NULL) OR (RateCode = 903 AND BenefitCode IS NOT NULL)),
    CONSTRAINT CK_InvoiceLine_VatAmount CHECK
        (VatAmount = CASE WHEN RateCode = 903 THEN 0 ELSE BaseAmount * RateCode / 100 END)
);
GO

-- For the accountant: tax invoices, and the exchange with BAS.
CREATE ROLE Accountant;
GO
GRANT EXECUTE ON SCHEMA::vat TO Accountant;
GO
