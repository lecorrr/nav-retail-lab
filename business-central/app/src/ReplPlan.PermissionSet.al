namespace Lecorrr.Replenishment;

using Microsoft.Inventory.Item;
using Microsoft.Inventory.Location;
using Microsoft.Inventory.Transfer;

/// <summary>
/// For whoever turns proposals into orders. Goes together with the right to create transfer orders, which Business
/// Central has permission sets of its own for.
/// </summary>
permissionset 50101 "Repl. Plan"
{
    Caption = 'Repl. Proposals to Orders';
    Assignable = true;
    Permissions =
        table "Repl. Proposal Header" = X,
        table "Repl. Proposal Line" = X,
        tabledata "Repl. Proposal Header" = RMD,
        tabledata "Repl. Proposal Line" = RMD,
        tabledata Item = R,
        tabledata "Item Variant" = R,
        tabledata Location = R,
        tabledata "Transfer Route" = R,
        codeunit "Repl. Create Transfer Orders" = X,
        page "Repl. Proposals" = X,
        page "Repl. Proposal" = X,
        page "Repl. Proposal Subform" = X,
        page "Repl. Proposals API" = X,
        page "Repl. Proposal Lines API" = X;
}
