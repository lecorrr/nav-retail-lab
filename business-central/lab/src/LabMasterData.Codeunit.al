namespace Lecorrr.Lab;

using Microsoft.Foundation.NoSeries;
using Microsoft.Foundation.UOM;
using Microsoft.Inventory.Item;
using Microsoft.Inventory.Location;
using Microsoft.Inventory.Setup;
using Microsoft.Inventory.Transfer;

/// <summary>
/// Business Central's demo company knows nothing of the chain in SQL Server. This gives it the stores, the routes and
/// the items that a proposal is about.
/// </summary>
codeunit 50120 "Lab Master Data"
{
    /// <summary>
    /// Adds what is missing and brings the names up to date.
    /// </summary>
    /// <param name="masterData">The JSON document that sim.ExportMasterData returns.</param>
    procedure Load(masterData: Text)
    var
        Document: JsonObject;
        Element: JsonToken;
    begin
        Document.ReadFrom(masterData);
        foreach Element in Document.GetArray('locations') do
            LoadLocation(Element.AsObject());
        foreach Element in Document.GetArray('routes') do
            LoadRoute(Element.AsObject());
        foreach Element in Document.GetArray('items') do
            LoadItem(Element.AsObject());
        NumberTransferOrders(CopyStr(Document.GetText('nextTransferOrderNo'), 1, 20));
    end;

    local procedure LoadLocation(Values: JsonObject)
    var
        Location: Record Location;
        LocationCode: Code[10];
    begin
        LocationCode := CopyStr(Values.GetText('code'), 1, MaxStrLen(LocationCode));
        if not Location.Get(LocationCode) then begin
            Location.Code := LocationCode;
            Location.Insert(true);
        end;
        Location.Validate(Name, CopyStr(Values.GetText('name'), 1, MaxStrLen(Location.Name)));
        Location.Validate("Use As In-Transit", Values.GetBoolean('isInTransit'));
        Location.Modify(true);
    end;

    local procedure LoadRoute(Values: JsonObject)
    var
        TransferRoute: Record "Transfer Route";
        FromCode, ToCode : Code[10];
    begin
        FromCode := CopyStr(Values.GetText('from'), 1, MaxStrLen(FromCode));
        ToCode := CopyStr(Values.GetText('to'), 1, MaxStrLen(ToCode));
        if not TransferRoute.Get(FromCode, ToCode) then begin
            TransferRoute.Validate("Transfer-from Code", FromCode);
            TransferRoute.Validate("Transfer-to Code", ToCode);
            TransferRoute.Insert(true);
        end;
        TransferRoute.Validate("In-Transit Code", CopyStr(Values.GetText('through'), 1, MaxStrLen(TransferRoute."In-Transit Code")));
        TransferRoute.Modify(true);
    end;

    local procedure LoadItem(Values: JsonObject)
    var
        Item: Record Item;
        UnitOfMeasure: Record "Unit of Measure";
        ItemNo: Code[20];
        UnitCode: Code[10];
    begin
        ItemNo := CopyStr(Values.GetText('no'), 1, MaxStrLen(ItemNo));
        UnitCode := CopyStr(Values.GetText('unit'), 1, MaxStrLen(UnitCode));
        if not UnitOfMeasure.Get(UnitCode) then begin
            UnitOfMeasure.Code := UnitCode;
            UnitOfMeasure.Insert(true);
        end;
        if not Item.Get(ItemNo) then begin
            Item."No." := ItemNo;
            Item.Insert(true);
        end;
        Item.Validate(Description, CopyStr(Values.GetText('description'), 1, MaxStrLen(Item.Description)));
        Item.Validate("Base Unit of Measure", UnitCode);
        Item.Modify(true);
    end;

    /// <summary>
    /// A new demo company would start with numbers that the tables in SQL Server have already. The next order gets this
    /// number, or a higher one if this one is used here.
    /// </summary>
    local procedure NumberTransferOrders(NextNo: Code[20])
    var
        InventorySetup: Record "Inventory Setup";
        NoSeries: Record "No. Series";
        NoSeriesLine: Record "No. Series Line";
    begin
        if not NoSeries.Get('LAB-TO') then begin
            NoSeries.Code := 'LAB-TO';
            NoSeries.Validate("Default Nos.", true);
            NoSeries.Insert(true);
            NoSeriesLine."Series Code" := NoSeries.Code;
            NoSeriesLine."Line No." := 10000;
            NoSeriesLine.Insert(true);
            InventorySetup.Get();
            InventorySetup.Validate("Transfer Order Nos.", NoSeries.Code);
            InventorySetup.Modify(true);
        end;
        NoSeriesLine.Get(NoSeries.Code, 10000);
        if NoSeriesLine."Last No. Used" < NextNo then begin
            NoSeriesLine."Last No. Used" := '';
            NoSeriesLine.Validate("Starting No.", NextNo);
            NoSeriesLine.Modify(true);
        end;
    end;
}
