namespace Lecorrr.Replenishment;

page 50104 "Repl. Proposal Lines API"
{
    PageType = API;
    APIPublisher = 'lecorrr';
    APIGroup = 'replenishment';
    APIVersion = 'v1.0';
    EntityName = 'proposalLine';
    EntitySetName = 'proposalLines';
    SourceTable = "Repl. Proposal Line";
    ODataKeyFields = "Proposal No.", "Line No.";
    DelayedInsert = true;
    ModifyAllowed = false;
    DeleteAllowed = false;
    Extensible = false;

    layout
    {
        area(Content)
        {
            repeater(Lines)
            {
                field(proposalNo; Rec."Proposal No.")
                {
                    Caption = 'proposalNo', Locked = true;
                }
                field(lineNo; Rec."Line No.")
                {
                    Caption = 'lineNo', Locked = true;
                }
                field(transferFromCode; Rec."Transfer-from Code")
                {
                    Caption = 'transferFromCode', Locked = true;
                }
                field(transferToCode; Rec."Transfer-to Code")
                {
                    Caption = 'transferToCode', Locked = true;
                }
                field(itemNo; Rec."Item No.")
                {
                    Caption = 'itemNo', Locked = true;
                }
                field(variantCode; Rec."Variant Code")
                {
                    Caption = 'variantCode', Locked = true;
                }
                field(quantity; Rec.Quantity)
                {
                    Caption = 'quantity', Locked = true;
                }
                field(transferOrderNo; Rec."Transfer Order No.")
                {
                    Caption = 'transferOrderNo', Locked = true;
                }
            }
        }
    }
}
