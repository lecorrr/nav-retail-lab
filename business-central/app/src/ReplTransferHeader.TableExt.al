namespace Lecorrr.Replenishment;

using Microsoft.Inventory.Transfer;

tableextension 50100 "Repl. Transfer Header" extends "Transfer Header"
{
    fields
    {
        field(50100; "Repl. Proposal No."; Integer)
        {
            Caption = 'Replenishment Proposal No.';
            ToolTip = 'Specifies the replenishment proposal that the order was created from.';
            DataClassification = CustomerContent;
            TableRelation = "Repl. Proposal Header";
            BlankZero = true;
            Editable = false;
        }
    }

    keys
    {
        key(ReplProposalNo; "Repl. Proposal No.")
        {
        }
    }
}
