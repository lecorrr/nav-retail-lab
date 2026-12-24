namespace Lecorrr.Replenishment;

/// <summary>
/// For the program that brings proposals: it may add one and look at it, and nothing else.
/// </summary>
permissionset 50100 "Repl. Send"
{
    Caption = 'Send Repl. Proposals';
    Assignable = true;
    Permissions =
        table "Repl. Proposal Header" = X,
        table "Repl. Proposal Line" = X,
        tabledata "Repl. Proposal Header" = RI,
        tabledata "Repl. Proposal Line" = RI,
        page "Repl. Proposals API" = X,
        page "Repl. Proposal Lines API" = X;
}
