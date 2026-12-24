namespace Lecorrr.Replenishment;

using Microsoft.Inventory.Transfer;

page 50101 "Repl. Proposal"
{
    Caption = 'Replenishment Proposal';
    PageType = Document;
    ApplicationArea = All;
    UsageCategory = None;
    SourceTable = "Repl. Proposal Header";
    InsertAllowed = false;
    ModifyAllowed = false;

    layout
    {
        area(Content)
        {
            group(General)
            {
                Caption = 'General';

                field("No."; Rec."No.")
                {
                }
                field("As of Date"; Rec."As of Date")
                {
                }
                field(Status; Rec.Status)
                {
                }
                field("No. of Lines"; Rec."No. of Lines")
                {
                }
                field("Total Quantity"; Rec."Total Quantity")
                {
                }
                field("Open Transfer Orders"; Rec."Open Transfer Orders")
                {
                }
            }
            part(Lines; "Repl. Proposal Subform")
            {
                SubPageLink = "Proposal No." = field("No.");
            }
        }
    }

    actions
    {
        area(Processing)
        {
            action(CreateTransferOrders)
            {
                Caption = 'Create Transfer Orders';
                ToolTip = 'Create one transfer order for each store. If anything stands in the way, no order is created, and you see all of what to correct.';
                Image = CreateDocuments;
                Enabled = Rec.Status = Rec.Status::Open;

                trigger OnAction()
                var
                    ReplCreateTransferOrders: Codeunit "Repl. Create Transfer Orders";
                begin
                    ReplCreateTransferOrders.Create(Rec."No.");
                    CurrPage.Update(false);
                    ShowTransferOrders();
                end;
            }
        }
        area(Navigation)
        {
            action(TransferOrders)
            {
                Caption = 'Transfer Orders';
                ToolTip = 'Open the transfer orders that came out of the proposal and have not been posted yet.';
                Image = TransferOrder;

                trigger OnAction()
                begin
                    ShowTransferOrders();
                end;
            }
        }
        area(Promoted)
        {
            actionref(CreateTransferOrders_Promoted; CreateTransferOrders)
            {
            }
            actionref(TransferOrders_Promoted; TransferOrders)
            {
            }
        }
    }

    local procedure ShowTransferOrders()
    var
        TransferHeader: Record "Transfer Header";
    begin
        TransferHeader.SetRange("Repl. Proposal No.", Rec."No.");
        Page.Run(Page::"Transfer Orders", TransferHeader);
    end;
}
