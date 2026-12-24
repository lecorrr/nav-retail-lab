namespace Lecorrr.Replenishment.Test;

using Lecorrr.Replenishment;
using Microsoft.Inventory.Item;
using Microsoft.Inventory.Ledger;
using Microsoft.Inventory.Location;
using Microsoft.Inventory.Transfer;
using System.TestLibraries.Utilities;

/// <summary>
/// What becomes of a proposal: orders, or a list of everything that stands in the way.
/// </summary>
codeunit 50131 "Repl. Transfer Order Tests"
{
    Subtype = Test;
    TestPermissions = Disabled;

    var
        Assert: Codeunit "Library Assert";
        LibraryInventory: Codeunit "Library - Inventory";
        LibraryWarehouse: Codeunit "Library - Warehouse";
        ReplTestLibrary: Codeunit "Repl. Test Library";
        ReplCreateTransferOrders: Codeunit "Repl. Create Transfer Orders";
        OrderNoShown: Code[20];

    [Test]
    procedure EachStoreGetsOneOrder()
    var
        TransferHeader: Record "Transfer Header";
        TransferRoute: Record "Transfer Route";
        WarehouseCode, FirstStoreCode, SecondStoreCode : Code[10];
        ItemNo: Code[20];
        ProposalNo: Integer;
    begin
        // [GIVEN] Two items for one store and one of them for another
        WarehouseCode := ReplTestLibrary.CreateLocation();
        FirstStoreCode := ReplTestLibrary.CreateStore(WarehouseCode);
        SecondStoreCode := ReplTestLibrary.CreateStore(WarehouseCode);
        ItemNo := ReplTestLibrary.CreateItem();
        ProposalNo := ReplTestLibrary.CreateProposal();
        ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, FirstStoreCode, ItemNo, 5);
        ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, SecondStoreCode, ItemNo, 3);
        ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, FirstStoreCode, ReplTestLibrary.CreateItem(), 2);

        // [WHEN]
        ReplCreateTransferOrders.Create(ProposalNo);

        // [THEN] Each store has one order, on the route from the warehouse
        TransferHeader.SetRange("Repl. Proposal No.", ProposalNo);
        Assert.RecordCount(TransferHeader, 2);
        TransferHeader.SetRange("Transfer-to Code", FirstStoreCode);
        TransferHeader.FindFirst();
        TransferHeader.TestField("Transfer-from Code", WarehouseCode);
        TransferRoute.Get(WarehouseCode, FirstStoreCode);
        TransferHeader.TestField("In-Transit Code", TransferRoute."In-Transit Code");
        Assert.AreEqual(2, CountLines(TransferHeader), 'Lines of the first order');
        TransferHeader.SetRange("Transfer-to Code", SecondStoreCode);
        TransferHeader.FindFirst();
        Assert.AreEqual(1, CountLines(TransferHeader), 'Lines of the second order');
    end;

    [Test]
    procedure ALineTakesItsGoodsAlong()
    var
        ItemVariant: Record "Item Variant";
        ReplProposalLine: Record "Repl. Proposal Line";
        TransferLine: Record "Transfer Line";
        WarehouseCode, StoreCode : Code[10];
        ItemNo: Code[20];
        ProposalNo: Integer;
    begin
        // [GIVEN] The same item without a variant and with one
        WarehouseCode := ReplTestLibrary.CreateLocation();
        StoreCode := ReplTestLibrary.CreateStore(WarehouseCode);
        ItemNo := ReplTestLibrary.CreateItem();
        LibraryInventory.CreateItemVariant(ItemVariant, ItemNo);
        ProposalNo := ReplTestLibrary.CreateProposal();
        ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, StoreCode, ItemNo, 5);
        ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, StoreCode, ItemNo, ItemVariant.Code, 2.5);

        // [WHEN]
        ReplCreateTransferOrders.Create(ProposalNo);

        // [THEN] Every line of the proposal knows its order, and the order has the same goods
        ReplProposalLine.SetRange("Proposal No.", ProposalNo);
        ReplProposalLine.FindSet();
        repeat
            TransferLine.SetRange("Document No.", ReplProposalLine."Transfer Order No.");
            TransferLine.SetRange("Item No.", ReplProposalLine."Item No.");
            TransferLine.SetRange("Variant Code", ReplProposalLine."Variant Code");
            TransferLine.SetRange("Derived From Line No.", 0);
            TransferLine.FindFirst();
            TransferLine.TestField(Quantity, ReplProposalLine.Quantity);
            TransferLine.TestField("Quantity (Base)", ReplProposalLine.Quantity);
        until ReplProposalLine.Next() = 0;
    end;

    [Test]
    procedure TheGoodsCanBeShippedAndReceived()
    var
        Item: Record Item;
        ItemLedgerEntry: Record "Item Ledger Entry";
        TransferHeader: Record "Transfer Header";
        WarehouseCode, StoreCode : Code[10];
        ProposalNo: Integer;
    begin
        // [GIVEN] Ten pieces in the warehouse, and the orders for a proposal that asks for five of them
        WarehouseCode := ReplTestLibrary.CreateLocation();
        StoreCode := ReplTestLibrary.CreateStore(WarehouseCode);
        LibraryInventory.CreateItem(Item);
        LibraryInventory.PostPositiveAdjustment(Item, WarehouseCode, '', '', 10, WorkDate(), 1);
        ProposalNo := ReplTestLibrary.CreateProposal();
        ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, StoreCode, Item."No.", 5);
        ReplCreateTransferOrders.Create(ProposalNo);

        // [WHEN] The order is posted
        TransferHeader.SetRange("Repl. Proposal No.", ProposalNo);
        TransferHeader.FindFirst();
        LibraryWarehouse.PostTransferOrder(TransferHeader, true, true);

        // [THEN] Five are in the store and five are left
        ItemLedgerEntry.SetRange("Item No.", Item."No.");
        ItemLedgerEntry.SetRange("Location Code", StoreCode);
        ItemLedgerEntry.CalcSums(Quantity);
        Assert.AreEqual(5, ItemLedgerEntry.Quantity, 'In the store');
        ItemLedgerEntry.SetRange("Location Code", WarehouseCode);
        ItemLedgerEntry.CalcSums(Quantity);
        Assert.AreEqual(5, ItemLedgerEntry.Quantity, 'In the warehouse');
    end;

    [Test]
    procedure ASecondCallCreatesNothing()
    var
        ReplProposalHeader: Record "Repl. Proposal Header";
        TransferHeader: Record "Transfer Header";
        ProposalNo: Integer;
    begin
        // [GIVEN] A proposal whose orders have been created
        ProposalNo := CreateGoodProposal();
        ReplCreateTransferOrders.Create(ProposalNo);
        ReplProposalHeader.Get(ProposalNo);
        ReplProposalHeader.TestField(Status, ReplProposalHeader.Status::"Orders Created");

        // [WHEN] They are asked for again
        ReplCreateTransferOrders.Create(ProposalNo);

        // [THEN] There are no more than before
        TransferHeader.SetRange("Repl. Proposal No.", ProposalNo);
        Assert.RecordCount(TransferHeader, 1);
    end;

    [Test]
    procedure ProblemsAreListedTogether()
    var
        Item, ServiceItem : Record Item;
        ItemVariant: Record "Item Variant";
        TransferRoute: Record "Transfer Route";
        WarehouseCode, StoreCode, LonelyCode, UnfinishedCode, InTransitCode : Code[10];
        ItemNo: Code[20];
        ProposalNo: Integer;
    begin
        // [GIVEN] A proposal with a good line and one of each kind of trouble
        WarehouseCode := ReplTestLibrary.CreateLocation();
        StoreCode := ReplTestLibrary.CreateStore(WarehouseCode);
        LonelyCode := ReplTestLibrary.CreateLocation();
        UnfinishedCode := ReplTestLibrary.CreateLocation();
        LibraryWarehouse.CreateTransferRoute(TransferRoute, WarehouseCode, UnfinishedCode);
        InTransitCode := ReplTestLibrary.CreateInTransitLocation();
        ItemNo := ReplTestLibrary.CreateItem();
        LibraryInventory.CreateItem(Item);
        Item.Validate(Blocked, true);
        Item.Modify(true);
        LibraryInventory.CreateServiceTypeItem(ServiceItem);
        LibraryInventory.CreateItemVariant(ItemVariant, ItemNo);
        ItemVariant.Validate(Blocked, true);
        ItemVariant.Modify(true);

        ProposalNo := ReplTestLibrary.CreateProposal();
        ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, StoreCode, ItemNo, 1);
        ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, StoreCode, ItemNo, 0);
        ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, StoreCode, 'NO-ITEM', 1);
        ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, StoreCode, Item."No.", 1);
        ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, StoreCode, ServiceItem."No.", 1);
        ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, StoreCode, ItemNo, 'NO-VAR', 1);
        ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, StoreCode, ItemNo, ItemVariant.Code, 1);
        ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, 'NO-STORE', ItemNo, 1);
        ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, InTransitCode, ItemNo, 1);
        ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, WarehouseCode, ItemNo, 1);
        ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, LonelyCode, ItemNo, 1);
        ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, UnfinishedCode, ItemNo, 1);
        Commit();  // an error takes back everything since the last commit

        // [WHEN]
        asserterror ReplCreateTransferOrders.Create(ProposalNo);

        // [THEN] The planner sees all of them, and there are no orders
        Assert.ExpectedError(StrSubstNo('Problems in proposal %1: 11.', ProposalNo));
        AssertListed('Line 2: the quantity is not above zero.');
        AssertListed('Line 3: there is no item NO-ITEM.');
        AssertListed(StrSubstNo('Line 4: item %1 is blocked.', Item."No."));
        AssertListed(StrSubstNo('Line 5: item %1 is not of a type that is kept in stock.', ServiceItem."No."));
        AssertListed(StrSubstNo('Line 6: item %1 has no variant NO-VAR.', ItemNo));
        AssertListed(StrSubstNo('Line 7: variant %1 of item %2 is blocked.', ItemVariant.Code, ItemNo));
        AssertListed('Line 8: there is no location NO-STORE.');
        AssertListed(StrSubstNo('Line 9: location %1 is for goods on their way.', InTransitCode));
        AssertListed(StrSubstNo('Line 10: the goods would stay in %1.', WarehouseCode));
        AssertListed(StrSubstNo('Line 11: there is no transfer route from %1 to %2 with an in-transit location.', WarehouseCode, LonelyCode));
        AssertListed(StrSubstNo('Line 12: there is no transfer route from %1 to %2 with an in-transit location.', WarehouseCode, UnfinishedCode));
        AssertUntouched(ProposalNo);
    end;

    [Test]
    procedure ALongListOfProblemsIsCutShort()
    var
        WarehouseCode, StoreCode : Code[10];
        ProposalNo, LineNo : Integer;
    begin
        // [GIVEN] A proposal for a company with other item numbers
        WarehouseCode := ReplTestLibrary.CreateLocation();
        StoreCode := ReplTestLibrary.CreateStore(WarehouseCode);
        ProposalNo := ReplTestLibrary.CreateProposal();
        for LineNo := 1 to 23 do
            ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, StoreCode, 'NO-ITEM', LineNo);
        Commit();

        // [WHEN]
        asserterror ReplCreateTransferOrders.Create(ProposalNo);

        // [THEN]
        Assert.ExpectedError(StrSubstNo('Problems in proposal %1: 23.', ProposalNo));
        AssertListed('Line 20: ');
        AssertListed('and 3 more');
        Assert.IsFalse(GetLastErrorText().Contains('Line 21: '), GetLastErrorText());
    end;

    [Test]
    procedure AProposalWithoutLinesIsRefused()
    var
        ProposalNo: Integer;
    begin
        ProposalNo := ReplTestLibrary.CreateProposal();
        Commit();
        asserterror ReplCreateTransferOrders.Create(ProposalNo);
        Assert.ExpectedError(StrSubstNo('Proposal %1 has no lines.', ProposalNo));
        AssertUntouched(ProposalNo);
    end;

    [Test]
    procedure AnOpenProposalIsDeletedWithItsLines()
    var
        ReplProposalHeader: Record "Repl. Proposal Header";
        ReplProposalLine: Record "Repl. Proposal Line";
        ProposalNo: Integer;
    begin
        ProposalNo := CreateGoodProposal();
        ReplProposalHeader.Get(ProposalNo);
        ReplProposalHeader.Delete(true);
        ReplProposalLine.SetRange("Proposal No.", ProposalNo);
        Assert.RecordIsEmpty(ReplProposalLine);
    end;

    [Test]
    procedure AnOrderedProposalStaysAsItIs()
    var
        ReplProposalHeader: Record "Repl. Proposal Header";
        ProposalNo: Integer;
    begin
        // [GIVEN] A proposal whose orders have been created
        ProposalNo := CreateGoodProposal();
        ReplCreateTransferOrders.Create(ProposalNo);
        Commit();

        // [WHEN] [THEN] It cannot be deleted, and nothing can be added to it
        ReplProposalHeader.Get(ProposalNo);
        asserterror ReplProposalHeader.Delete(true);
        Assert.ExpectedError('Status must be equal to ''Open''');
        asserterror ReplTestLibrary.AddLine(ProposalNo, 'FROM', 'TO', 'ITEM', 1);
        Assert.ExpectedError('Status must be equal to ''Open''');
    end;

    [Test]
    [HandlerFunctions('CountTransferOrders')]
    procedure ThePageCreatesTheOrdersAndShowsThem()
    var
        ReplProposal: TestPage "Repl. Proposal";
        ProposalNo: Integer;
    begin
        // [GIVEN] A planner with a proposal on the screen
        ProposalNo := CreateGoodProposal();
        ReplProposal.OpenView();
        ReplProposal.GoToKey(ProposalNo);
        Assert.IsTrue(ReplProposal.CreateTransferOrders.Enabled(), 'The orders cannot be created.');

        // [WHEN] The planner has the orders created
        ReplProposal.CreateTransferOrders.Invoke();

        // [THEN] The list of orders opens (see the handler), and the button is off
        Assert.IsFalse(ReplProposal.CreateTransferOrders.Enabled(), 'The orders can be created again.');
        ReplProposal.Lines."Transfer Order No.".AssertEquals(OrderNoShown);
    end;

    [PageHandler]
    procedure CountTransferOrders(var TransferOrders: TestPage "Transfer Orders")
    begin
        Assert.IsTrue(TransferOrders.First(), 'The list is empty.');
        OrderNoShown := CopyStr(TransferOrders."No.".Value(), 1, MaxStrLen(OrderNoShown));
        Assert.IsFalse(TransferOrders.Next(), 'The list has other orders too.');
    end;

    local procedure CreateGoodProposal(): Integer
    var
        WarehouseCode: Code[10];
        ProposalNo: Integer;
    begin
        WarehouseCode := ReplTestLibrary.CreateLocation();
        ProposalNo := ReplTestLibrary.CreateProposal();
        ReplTestLibrary.AddLine(
            ProposalNo, WarehouseCode, ReplTestLibrary.CreateStore(WarehouseCode), ReplTestLibrary.CreateItem(), 5);
        exit(ProposalNo);
    end;

    local procedure CountLines(TransferHeader: Record "Transfer Header"): Integer
    var
        TransferLine: Record "Transfer Line";
    begin
        TransferLine.SetRange("Document No.", TransferHeader."No.");
        exit(TransferLine.Count());
    end;

    local procedure AssertListed(Problem: Text)
    begin
        Assert.IsTrue(GetLastErrorText().Contains(Problem), StrSubstNo('"%1" is not in: %2', Problem, GetLastErrorText()));
    end;

    local procedure AssertUntouched(ProposalNo: Integer)
    var
        ReplProposalHeader: Record "Repl. Proposal Header";
        TransferHeader: Record "Transfer Header";
    begin
        ReplProposalHeader.Get(ProposalNo);
        ReplProposalHeader.TestField(Status, ReplProposalHeader.Status::Open);
        TransferHeader.SetRange("Repl. Proposal No.", ProposalNo);
        Assert.RecordIsEmpty(TransferHeader);
    end;
}
