-- What the tax service wants to know about the goods and about the company. The company's numbers are those of the tax
-- service's own examples. A company that was loaded by an older version gets the same.
CREATE OR ALTER PROCEDURE sim.AddTaxData
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    -- One tariff code for each category, and two vendors of five who sell what is made in Ukraine.
    UPDATE i
    SET i.[Tariff No_] = c.TariffNo, i.[Country_Region of Origin Code] = o.CountryCode
    FROM nav.[Item] AS i
    INNER JOIN
        (
            VALUES
                (N'TOYS', N'9503009500'), (N'CLOTHES', N'6111209000'), (N'SHOES', N'6404199000'),
                (N'DIAPERS', N'9619008100'), (N'FOOD', N'1901100000'), (N'CARE', N'3401300000'),
                (N'STROLLERS', N'8715001000'), (N'SCHOOL', N'3213100000')
        ) AS c (CategoryCode, TariffNo) ON c.CategoryCode = i.[Item Category Code]
    CROSS APPLY
        (
            SELECT CHOOSE(
                -- V0102 is the second vendor of the first category.
                1 + (CAST(SUBSTRING(i.[Vendor No_], 2, 2) AS int) + CAST(SUBSTRING(i.[Vendor No_], 4, 2) AS int)) % 5,
                N'UA', N'CN', N'UA', N'PL', N'TR'
            ) AS CountryCode
        ) AS o
    WHERE i.[Tariff No_] = N'';

    IF EXISTS (SELECT 1 FROM sim.LoadedCompany) AND NOT EXISTS (SELECT 1 FROM nav.[Company Information])
    BEGIN
        INSERT INTO nav.[Company Information] ([Primary Key], [Name], [VAT Registration No_], [Registration No_])
        VALUES (N'', N'ТОВ "ЛАБ РІТЕЙЛ"', N'123456789012', N'12345678');

        INSERT INTO vat.Signer (TaxOfficeCode, Name, PersonalTaxNo)
        VALUES (2655, N'Іваненко Марія Петрівна', N'1234567890');
    END;
END;
GO
