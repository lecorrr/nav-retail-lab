namespace Lecorrr.Lab;

using Microsoft.Finance.VAT.Setup;
using Microsoft.Inventory.Item;
using Microsoft.Sales.Document;
using Microsoft.Sales.Pricing;

/// <summary>
/// Asks Business Central's own code what something costs. A test compares its answers with those of price.BestPrice in
/// SQL Server. The code is codeunit 7000, which has come down from Navision with its tables of prices and discounts.
/// </summary>
codeunit 50123 "Lab Prices"
{
    var
        VATPostingSetup: Record "VAT Posting Setup";

    /// <summary>
    /// Puts the items and their price lists into the tables, answers the questions, and takes everything out again.
    /// </summary>
    /// <param name="priceLists">A JSON object with the arrays items, prices, discounts and questions.</param>
    /// <returns>A JSON array with the unit price, the discount and the line amount for every question.</returns>
    procedure Calculate(priceLists: Text) Answers: Text
    var
        Document: JsonObject;
        AllAnswers: JsonArray;
        Element: JsonToken;
    begin
        VATPostingSetup.SetFilter("VAT Bus. Posting Group", '<>%1', '');
        VATPostingSetup.SetRange("VAT Calculation Type", VATPostingSetup."VAT Calculation Type"::"Normal VAT");
        VATPostingSetup.FindFirst();

        Document.ReadFrom(priceLists);
        foreach Element in Document.GetArray('items') do
            AddItem(Element.AsObject());
        foreach Element in Document.GetArray('prices') do
            AddPrice(Element.AsObject());
        foreach Element in Document.GetArray('discounts') do
            AddDiscount(Element.AsObject());
        foreach Element in Document.GetArray('questions') do
            AllAnswers.Add(Answer(Element.AsObject()));
        foreach Element in Document.GetArray('items') do
            RemoveItem(Element.AsObject());
        AllAnswers.WriteTo(Answers);
    end;

    local procedure AddItem(Values: JsonObject)
    var
        Item: Record Item;
    begin
        Item."No." := Code20(Values, 'no');
        Item."Unit Price" := Values.GetDecimal('unitPrice');
        Item."Item Disc. Group" := Code20(Values, 'discountGroup');
        Item."Price Includes VAT" := true;
        Item."VAT Bus. Posting Gr. (Price)" := VATPostingSetup."VAT Bus. Posting Group";
        Item."VAT Prod. Posting Group" := VATPostingSetup."VAT Prod. Posting Group";
        Item.Insert();
    end;

    local procedure AddPrice(Values: JsonObject)
    var
        SalesPrice: Record "Sales Price";
    begin
        SalesPrice."Item No." := Code20(Values, 'itemNo');
        SalesPrice."Sales Type" := Enum::"Sales Price Type".FromInteger(Values.GetInteger('salesType'));
        SalesPrice."Sales Code" := Code20(Values, 'salesCode');
        SalesPrice."Starting Date" := Values.GetDate('startingDate', true);
        SalesPrice."Ending Date" := Values.GetDate('endingDate', true);
        SalesPrice."Variant Code" := Code10(Values, 'variantCode');
        SalesPrice."Unit of Measure Code" := Code10(Values, 'unitCode');
        SalesPrice."Currency Code" := Code10(Values, 'currencyCode');
        SalesPrice."Minimum Quantity" := Values.GetDecimal('minimumQuantity');
        SalesPrice."Unit Price" := Values.GetDecimal('unitPrice');
        SalesPrice."Allow Line Disc." := Values.GetBoolean('takesDiscount');
        SalesPrice."Price Includes VAT" := true;
        SalesPrice."VAT Bus. Posting Gr. (Price)" := VATPostingSetup."VAT Bus. Posting Group";
        SalesPrice.Insert();
    end;

    local procedure AddDiscount(Values: JsonObject)
    var
        SalesLineDiscount: Record "Sales Line Discount";
    begin
        SalesLineDiscount.Type := Enum::"Sales Line Discount Type".FromInteger(Values.GetInteger('type'));
        SalesLineDiscount.Code := Code20(Values, 'code');
        SalesLineDiscount."Sales Type" := Values.GetInteger('salesType');
        SalesLineDiscount."Sales Code" := Code20(Values, 'salesCode');
        SalesLineDiscount."Starting Date" := Values.GetDate('startingDate', true);
        SalesLineDiscount."Ending Date" := Values.GetDate('endingDate', true);
        SalesLineDiscount."Variant Code" := Code10(Values, 'variantCode');
        SalesLineDiscount."Unit of Measure Code" := Code10(Values, 'unitCode');
        SalesLineDiscount."Currency Code" := Code10(Values, 'currencyCode');
        SalesLineDiscount."Minimum Quantity" := Values.GetDecimal('minimumQuantity');
        SalesLineDiscount."Line Discount %" := Values.GetDecimal('percent');
        SalesLineDiscount.Insert();
    end;

    /// <summary>
    /// Fills a sales line and lets the base application work out its price and its amount. The line is never saved.
    /// </summary>
    local procedure Answer(Question: JsonObject) Found: JsonObject
    var
        SalesHeader: Record "Sales Header";
        SalesLine: Record "Sales Line";
        SalesPriceCalcMgt: Codeunit "Sales Price Calc. Mgt.";
    begin
        SalesHeader."Document Type" := SalesHeader."Document Type"::Order;
        SalesHeader."No." := 'LAB';
        SalesHeader."Order Date" := Question.GetDate('date');
        SalesHeader."Bill-to Customer No." := Code20(Question, 'customerNo');
        SalesHeader."Prices Including VAT" := true;

        SalesLine."Document Type" := SalesHeader."Document Type";
        SalesLine."Document No." := SalesHeader."No.";
        SalesLine.Type := SalesLine.Type::Item;
        SalesLine."No." := Code20(Question, 'itemNo');
        SalesLine."Variant Code" := Code10(Question, 'variantCode');
        SalesLine."Unit of Measure Code" := Code10(Question, 'unitCode');
        SalesLine."Qty. per Unit of Measure" := 1;
        SalesLine.Quantity := Question.GetDecimal('quantity');
        SalesLine."Customer Price Group" := Code10(Question, 'priceGroup');
        SalesLine."Customer Disc. Group" := Code20(Question, 'discountGroup');
        SalesLine."Allow Line Disc." := Question.GetBoolean('takesDiscount');
        SalesLine."VAT Bus. Posting Group" := VATPostingSetup."VAT Bus. Posting Group";
        SalesLine."VAT Prod. Posting Group" := VATPostingSetup."VAT Prod. Posting Group";
        SalesLine."VAT %" := VATPostingSetup."VAT %";

        SalesPriceCalcMgt.FindSalesLineLineDisc(SalesHeader, SalesLine);
        SalesPriceCalcMgt.FindSalesLinePrice(SalesHeader, SalesLine, 0);
        SalesLine.SetSalesHeader(SalesHeader);
        SalesLine.ValidateLineDiscountPercent(false);

        Found.Add('unitPrice', SalesLine."Unit Price");
        Found.Add('percent', SalesLine."Line Discount %");
        Found.Add('lineAmount', SalesLine."Line Amount");
    end;

    local procedure RemoveItem(Values: JsonObject)
    var
        Item: Record Item;
        SalesPrice: Record "Sales Price";
        SalesLineDiscount: Record "Sales Line Discount";
    begin
        Item.Get(Code20(Values, 'no'));
        SalesPrice.SetRange("Item No.", Item."No.");
        SalesPrice.DeleteAll();
        SalesLineDiscount.SetRange(Type, SalesLineDiscount.Type::Item);
        SalesLineDiscount.SetRange(Code, Item."No.");
        SalesLineDiscount.DeleteAll();
        if Item."Item Disc. Group" <> '' then begin
            SalesLineDiscount.SetRange(Type, SalesLineDiscount.Type::"Item Disc. Group");
            SalesLineDiscount.SetRange(Code, Item."Item Disc. Group");
            SalesLineDiscount.DeleteAll();
        end;
        Item.Delete();
    end;

    local procedure Code20(Values: JsonObject; Name: Text): Code[20]
    begin
        exit(CopyStr(Values.GetText(Name), 1, 20));
    end;

    local procedure Code10(Values: JsonObject; Name: Text): Code[10]
    begin
        exit(CopyStr(Values.GetText(Name), 1, 10));
    end;
}
