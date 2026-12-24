namespace Lecorrr.Replenishment;

/// <summary>
/// Takes a proposal with all of its lines in one request. A second request with the same number is refused.
/// </summary>
page 50103 "Repl. Proposals API"
{
    PageType = API;
    APIPublisher = 'lecorrr';
    APIGroup = 'replenishment';
    APIVersion = 'v1.0';
    EntityName = 'proposal';
    EntitySetName = 'proposals';
    SourceTable = "Repl. Proposal Header";
    ODataKeyFields = "No.";
    DelayedInsert = true;
    ModifyAllowed = false;
    DeleteAllowed = false;
    Extensible = false;

    layout
    {
        area(Content)
        {
            repeater(Proposals)
            {
                field(proposalNo; Rec."No.")
                {
                    Caption = 'proposalNo', Locked = true;
                }
                field(asOfDate; Rec."As of Date")
                {
                    Caption = 'asOfDate', Locked = true;
                }
                field(status; Rec.Status)
                {
                    Caption = 'status', Locked = true;
                }
                field(openTransferOrders; Rec."Open Transfer Orders")
                {
                    Caption = 'openTransferOrders', Locked = true;
                }
                part(proposalLines; "Repl. Proposal Lines API")
                {
                    Caption = 'proposalLines', Locked = true;
                    EntityName = 'proposalLine';
                    EntitySetName = 'proposalLines';
                    SubPageLink = "Proposal No." = field("No.");
                }
            }
        }
    }

    /// <summary>
    /// Creates the transfer orders. Safe to repeat: whoever has lost the answer asks again.
    /// </summary>
    [ServiceEnabled]
    procedure CreateTransferOrders(var ActionContext: WebServiceActionContext)
    var
        ReplCreateTransferOrders: Codeunit "Repl. Create Transfer Orders";
    begin
        ReplCreateTransferOrders.Create(Rec."No.");
        ActionContext.SetObjectType(ObjectType::Page);
        ActionContext.SetObjectId(Page::"Repl. Proposals API");
        ActionContext.AddEntityKey(Rec.FieldNo("No."), Rec."No.");
        ActionContext.SetResultCode(WebServiceActionResultCode::Updated);
    end;
}
