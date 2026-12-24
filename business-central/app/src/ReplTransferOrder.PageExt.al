namespace Lecorrr.Replenishment;

using Microsoft.Inventory.Transfer;

pageextension 50100 "Repl. Transfer Order" extends "Transfer Order"
{
    layout
    {
        addlast(General)
        {
            field("Repl. Proposal No."; Rec."Repl. Proposal No.")
            {
                ApplicationArea = All;
                Importance = Additional;
            }
        }
    }
}
