namespace Lecorrr.Replenishment;

using Microsoft.Inventory.Transfer;

pageextension 50101 "Repl. Transfer Orders" extends "Transfer Orders"
{
    layout
    {
        addlast(Control1)
        {
            field("Repl. Proposal No."; Rec."Repl. Proposal No.")
            {
                ApplicationArea = All;
            }
        }
    }
}
