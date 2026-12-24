namespace Lecorrr.Replenishment.Test;

using Lecorrr.Replenishment;
using Microsoft.Inventory.Transfer;
using System.TestLibraries.Security.AccessControl;
using System.TestLibraries.Utilities;

/// <summary>
/// What the permission set of the planners allows.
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
