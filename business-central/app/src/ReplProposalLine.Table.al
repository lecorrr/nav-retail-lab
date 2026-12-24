namespace Lecorrr.Replenishment;

using Microsoft.Inventory.Item;
using Microsoft.Inventory.Location;
using Microsoft.Inventory.Transfer;

/// <summary>
/// What one store gets of one item. The codes are taken as they come, even if nothing here has them, so that a
/// planner can open the proposal and see them. Creating the orders checks them all.
/// </summary>
table 50101 "Repl. Proposal Line"
{
    Caption = 'Replenishment Proposal Line';
    DataClassification = CustomerContent;

    fields
    {
        field(1; "Proposal No."; Integer)
        {
            Caption = 'Proposal No.';
            TableRelation = "Repl. Proposal Header";
        }
        field(2; "Line No."; Integer)
        {
            Caption = 'Line No.';
            ToolTip = 'Specifies the number of the line in the proposal.';
        }
        field(3; "Transfer-from Code"; Code[10])
        {
            Caption = 'Transfer-from Code';
            ToolTip = 'Specifies the warehouse that sends the item.';
            TableRelation = Location;
            ValidateTableRelation = false;
        }
        field(4; "Transfer-to Code"; Code[10])
        {
            Caption = 'Transfer-to Code';
            ToolTip = 'Specifies the store that gets the item.';
            TableRelation = Location;
            ValidateTableRelation = false;
        }
        field(5; "Item No."; Code[20])
        {
            Caption = 'Item No.';
            ToolTip = 'Specifies the item.';
            TableRelation = Item;
            ValidateTableRelation = false;
        }
        field(6; "Variant Code"; Code[10])
        {
            Caption = 'Variant Code';
            ToolTip = 'Specifies the variant of the item, if it has any.';
            TableRelation = "Item Variant".Code where("Item No." = field("Item No."));
            ValidateTableRelation = false;
        }
        field(7; Quantity; Decimal)
        {
            Caption = 'Quantity';
            ToolTip = 'Specifies how much the store gets, in the base unit of measure of the item.';
            DecimalPlaces = 0 : 5;
        }
        field(8; "Transfer Order No."; Code[20])
        {
            Caption = 'Transfer Order No.';
            ToolTip = 'Specifies the transfer order that the line went into. A posted order keeps its number here.';
            Editable = false;
        }
        field(9; "Item Description"; Text[100])
        {
            Caption = 'Item Description';
            ToolTip = 'Specifies what the item is called.';
            FieldClass = FlowField;
            CalcFormula = lookup(Item.Description where("No." = field("Item No.")));
            Editable = false;
        }
    }

    keys
    {
        key(PK; "Proposal No.", "Line No.")
        {
            Clustered = true;
        }
        key(ByRoute; "Proposal No.", "Transfer-from Code", "Transfer-to Code", "Item No.", "Variant Code")
        {
        }
    }

    trigger OnInsert()
    var
        ReplProposalHeader: Record "Repl. Proposal Header";
    begin
        ReplProposalHeader.Get("Proposal No.");
        ReplProposalHeader.TestField(Status, ReplProposalHeader.Status::Open);
    end;
}
