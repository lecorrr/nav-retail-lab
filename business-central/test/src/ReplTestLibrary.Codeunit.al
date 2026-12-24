namespace Lecorrr.Replenishment.Test;

using Lecorrr.Replenishment;
using Microsoft.Inventory.Item;
using Microsoft.Inventory.Location;
using Microsoft.Inventory.Transfer;

/// <summary>
/// Warehouses, stores and proposals for the tests.
/// </summary>
codeunit 50130 "Repl. Test Library"
{
    var
        LibraryInventory: Codeunit "Library - Inventory";
        LibraryWarehouse: Codeunit "Library - Warehouse";

    procedure CreateItem(): Code[20]
    var
        Item: Record Item;
    begin
        exit(LibraryInventory.CreateItem(Item));
    end;

    procedure CreateLocation(): Code[10]
    var
        Location: Record Location;
    begin
        exit(LibraryWarehouse.CreateLocationWithInventoryPostingSetup(Location));
    end;

    procedure CreateInTransitLocation(): Code[10]
    var
        Location: Record Location;
    begin
        LibraryWarehouse.CreateInTransitLocation(Location);
        exit(Location.Code);
    end;

    /// <summary>
    /// A location with a transfer route from the warehouse.
    /// </summary>
    procedure CreateStore(WarehouseCode: Code[10]): Code[10]
    var
        TransferRoute: Record "Transfer Route";
        StoreCode: Code[10];
    begin
        StoreCode := CreateLocation();
        LibraryWarehouse.CreateAndUpdateTransferRoute(
            TransferRoute, WarehouseCode, StoreCode, CreateInTransitLocation(), '', '');
        exit(StoreCode);
    end;

    procedure CreateProposal(): Integer
    var
        ReplProposalHeader: Record "Repl. Proposal Header";
        ProposalNo: Integer;
    begin
        if ReplProposalHeader.FindLast() then
            ProposalNo := ReplProposalHeader."No.";
        ReplProposalHeader.Init();
        ReplProposalHeader.Validate("No.", ProposalNo + 1);
        ReplProposalHeader.Validate("As of Date", WorkDate());
        ReplProposalHeader.Insert(true);
        exit(ReplProposalHeader."No.");
    end;

    procedure AddLine(ProposalNo: Integer; FromCode: Code[10]; ToCode: Code[10]; ItemNo: Code[20]; Quantity: Decimal)
    begin
        AddLine(ProposalNo, FromCode, ToCode, ItemNo, '', Quantity);
    end;

    procedure AddLine(ProposalNo: Integer; FromCode: Code[10]; ToCode: Code[10]; ItemNo: Code[20]; VariantCode: Code[10]; Quantity: Decimal)
    var
        ReplProposalLine: Record "Repl. Proposal Line";
        LineNo: Integer;
    begin
        ReplProposalLine.SetRange("Proposal No.", ProposalNo);
        if ReplProposalLine.FindLast() then
            LineNo := ReplProposalLine."Line No.";
        ReplProposalLine.Init();
        ReplProposalLine.Validate("Proposal No.", ProposalNo);
        ReplProposalLine.Validate("Line No.", LineNo + 1);
        ReplProposalLine.Validate("Transfer-from Code", FromCode);
        ReplProposalLine.Validate("Transfer-to Code", ToCode);
        ReplProposalLine.Validate("Item No.", ItemNo);
        ReplProposalLine.Validate("Variant Code", VariantCode);
        ReplProposalLine.Validate(Quantity, Quantity);
        ReplProposalLine.Insert(true);
    end;
}
