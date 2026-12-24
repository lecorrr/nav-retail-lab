namespace Lecorrr.Replenishment.Test;

using Lecorrr.Replenishment;
using Microsoft.Inventory.Transfer;
using System.TestLibraries.Security.AccessControl;
using System.TestLibraries.Utilities;

/// <summary>
/// What the two permission sets of the extension allow, and what they do not.
/// </summary>
codeunit 50132 "Repl. Permission Tests"
{
    Subtype = Test;
    TestPermissions = Disabled;

    var
        Assert: Codeunit "Library Assert";
        PermissionsMock: Codeunit "Permissions Mock";
        ReplTestLibrary: Codeunit "Repl. Test Library";
        ReplCreateTransferOrders: Codeunit "Repl. Create Transfer Orders";

    [Test]
    procedure WhoSendsProposalsCannotOrder()
    var
        ReplProposalHeader: Record "Repl. Proposal Header";
        WarehouseCode, StoreCode : Code[10];
        ItemNo: Code[20];
        ProposalNo: Integer;
    begin
        WarehouseCode := ReplTestLibrary.CreateLocation();
        StoreCode := ReplTestLibrary.CreateStore(WarehouseCode);
        ItemNo := ReplTestLibrary.CreateItem();
        PermissionsMock.Start();
        PermissionsMock.Set('Repl. Send');

        ProposalNo := ReplTestLibrary.CreateProposal();
        ReplTestLibrary.AddLine(ProposalNo, WarehouseCode, StoreCode, ItemNo, 1);
        Commit();

        asserterror ReplCreateTransferOrders.Create(ProposalNo);
        Assert.ExpectedErrorCode('DB:ClientReadDenied');
        // Without the triggers, because those would be stopped at the lines already.
        ReplProposalHeader.Get(ProposalNo);
        asserterror ReplProposalHeader.Delete();
        Assert.ExpectedErrorCode('DB:ClientDeleteDenied');
        PermissionsMock.Stop();
    end;

    [Test]
    procedure APlannerTurnsAProposalIntoOrders()
    var
        TransferHeader: Record "Transfer Header";
        WarehouseCode: Code[10];
        ProposalNo: Integer;
    begin
        WarehouseCode := ReplTestLibrary.CreateLocation();
        ProposalNo := ReplTestLibrary.CreateProposal();
        ReplTestLibrary.AddLine(
            ProposalNo, WarehouseCode, ReplTestLibrary.CreateStore(WarehouseCode), ReplTestLibrary.CreateItem(), 1);
        PermissionsMock.Start();
        PermissionsMock.Set('Repl. Plan');
        PermissionsMock.Assign('D365 BASIC');
        PermissionsMock.Assign('D365 INV DOC, CREATE');

        ReplCreateTransferOrders.Create(ProposalNo);

        TransferHeader.SetRange("Repl. Proposal No.", ProposalNo);
        Assert.RecordCount(TransferHeader, 1);
        PermissionsMock.Stop();
    end;
}
