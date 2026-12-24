namespace Lecorrr.Replenishment;

page 50100 "Repl. Proposals"
{
    Caption = 'Replenishment Proposals';
    PageType = List;
    ApplicationArea = All;
    UsageCategory = Lists;
    SourceTable = "Repl. Proposal Header";
    SourceTableView = sorting("No.") order(descending);
    CardPageId = "Repl. Proposal";
    Editable = false;

    layout
    {
        area(Content)
        {
            repeater(Proposals)
            {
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
        }
    }
}
