namespace Lecorrr.Replenishment;

using Microsoft.Inventory.Transfer;

/// <summary>
/// A proposal as it was released where it was calculated. Nobody changes it here. Whoever wants other quantities
/// changes the transfer orders that come out of it.
/// </summary>
table 50100 "Repl. Proposal Header"
{
    Caption = 'Replenishment Proposal';
    DataClassification = CustomerContent;
    DataCaptionFields = "No.";
    LookupPageId = "Repl. Proposals";
    DrillDownPageId = "Repl. Proposals";

    fields
    {
        field(1; "No."; Integer)
        {
            Caption = 'No.';
            ToolTip = 'Specifies the number that the proposal was calculated under.';
            MinValue = 1;
        }
        field(2; "As of Date"; Date)
        {
            Caption = 'As of Date';
            ToolTip = 'Specifies the day up to which stock and sales were counted.';
        }
        field(3; Status; Enum "Repl. Proposal Status")
        {
            Caption = 'Status';
            ToolTip = 'Specifies whether the transfer orders have been created.';
            Editable = false;
        }
        field(10; "No. of Lines"; Integer)
        {
            Caption = 'No. of Lines';
            ToolTip = 'Specifies how many lines the proposal has, one for each item that a store gets.';
            FieldClass = FlowField;
            CalcFormula = count("Repl. Proposal Line" where("Proposal No." = field("No.")));
            Editable = false;
        }
#pragma warning disable AA0232 // An index for the sum would have as many rows as there are lines, and they are a few hundred.
        field(11; "Total Quantity"; Decimal)
        {
            Caption = 'Total Quantity';
            ToolTip = 'Specifies how many pieces all stores get together.';
            FieldClass = FlowField;
            CalcFormula = sum("Repl. Proposal Line".Quantity where("Proposal No." = field("No.")));
            DecimalPlaces = 0 : 5;
            Editable = false;
        }
#pragma warning restore AA0232
        field(12; "Open Transfer Orders"; Integer)
        {
            Caption = 'Open Transfer Orders';
            ToolTip = 'Specifies how many transfer orders of the proposal have not been completely received yet.';
            FieldClass = FlowField;
            CalcFormula = count("Transfer Header" where("Repl. Proposal No." = field("No.")));
            Editable = false;
        }
    }

    keys
    {
        key(PK; "No.")
        {
            Clustered = true;
        }
    }

    trigger OnDelete()
    var
        ReplProposalLine: Record "Repl. Proposal Line";
    begin
        // As long as it is here, the same proposal cannot arrive again and be ordered twice.
        TestField(Status, Status::Open);
        ReplProposalLine.SetRange("Proposal No.", "No.");
        ReplProposalLine.DeleteAll();
    end;

    trigger OnRename()
    begin
        Error(CannotRenameErr);
    end;

    var
        CannotRenameErr: Label 'A proposal keeps the number that it was calculated under.';
}
