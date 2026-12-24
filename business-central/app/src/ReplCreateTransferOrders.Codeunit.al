namespace Lecorrr.Replenishment;

using Microsoft.Inventory.Item;
using Microsoft.Inventory.Location;
using Microsoft.Inventory.Transfer;

/// <summary>
/// Creates a transfer order for each warehouse and store of a proposal: all of them, or none.
/// </summary>
codeunit 50100 "Repl. Create Transfer Orders"
{
    var
        NoLinesErr: Label 'Proposal %1 has no lines.', Comment = '%1 = proposal number';
        ProblemsErr: Label 'No transfer orders were created. Problems in proposal %1: %2.\%3', Comment = '%1 = proposal number, %2 = how many problems, %3 = the problems, one on each line';
        LineProblemTxt: Label 'Line %1: %2', Comment = '%1 = line number, %2 = what is wrong';
        AndMoreTxt: Label 'and %1 more', Comment = '%1 = how many';
        QuantityTxt: Label 'the quantity is not above zero.';
        NoLocationTxt: Label 'there is no location %1.', Comment = '%1 = location code';
        InTransitTxt: Label 'location %1 is for goods on their way.', Comment = '%1 = location code';
        SameLocationTxt: Label 'the goods would stay in %1.', Comment = '%1 = location code';
        NoRouteTxt: Label 'there is no transfer route from %1 to %2 with an in-transit location.', Comment = '%1, %2 = location codes';
        NoItemTxt: Label 'there is no item %1.', Comment = '%1 = item number';
        ItemBlockedTxt: Label 'item %1 is blocked.', Comment = '%1 = item number';
        NotInStockTxt: Label 'item %1 is not of a type that is kept in stock.', Comment = '%1 = item number';
        NoVariantTxt: Label 'item %1 has no variant %2.', Comment = '%1 = item number, %2 = variant code';
        VariantBlockedTxt: Label 'variant %2 of item %1 is blocked.', Comment = '%1 = item number, %2 = variant code';

    /// <summary>
    /// Creates the orders of a proposal once. A second call creates nothing, even if it comes at the same moment.
    /// </summary>
    procedure Create(ProposalNo: Integer)
    var
        ReplProposalHeader: Record "Repl. Proposal Header";
    begin
        // The lock makes a second caller wait here until the first one is done.
        ReplProposalHeader.ReadIsolation := IsolationLevel::UpdLock;
        ReplProposalHeader.Get(ProposalNo);
        if ReplProposalHeader.Status = ReplProposalHeader.Status::"Orders Created" then
            exit;

        CheckLines(ProposalNo);
        CreateOrders(ProposalNo);

        ReplProposalHeader.Status := ReplProposalHeader.Status::"Orders Created";
        ReplProposalHeader.Modify(true);
    end;

    /// <summary>
    /// Goes through all lines before the first order is written, so that a planner sees every problem at once.
    /// </summary>
    local procedure CheckLines(ProposalNo: Integer)
    var
        ReplProposalLine: Record "Repl. Proposal Line";
        Problems: List of [Text];
        CheckedRoutes: List of [Text];
        Route: Text;
    begin
        ReplProposalLine.SetRange("Proposal No.", ProposalNo);
        if not ReplProposalLine.FindSet() then
            Error(NoLinesErr, ProposalNo);
        repeat
            CheckQuantity(ReplProposalLine, Problems);
            CheckItem(ReplProposalLine, Problems);
            Route := ReplProposalLine."Transfer-from Code" + '>' + ReplProposalLine."Transfer-to Code";
            if not CheckedRoutes.Contains(Route) then begin
                CheckedRoutes.Add(Route);
                CheckRoute(ReplProposalLine, Problems);
            end;
        until ReplProposalLine.Next() = 0;
        if Problems.Count() > 0 then
            Error(ProblemsErr, ProposalNo, Problems.Count(), ToText(Problems));
    end;

    local procedure CheckQuantity(ReplProposalLine: Record "Repl. Proposal Line"; var Problems: List of [Text])
    begin
        if ReplProposalLine.Quantity <= 0 then
            AddProblem(ReplProposalLine, QuantityTxt, Problems);
    end;

    local procedure CheckItem(ReplProposalLine: Record "Repl. Proposal Line"; var Problems: List of [Text])
    var
        Item: Record Item;
        ItemVariant: Record "Item Variant";
    begin
        Item.SetLoadFields(Blocked, Type);
        if not Item.Get(ReplProposalLine."Item No.") then begin
            AddProblem(ReplProposalLine, StrSubstNo(NoItemTxt, ReplProposalLine."Item No."), Problems);
            exit;
        end;
        if Item.Blocked then
            AddProblem(ReplProposalLine, StrSubstNo(ItemBlockedTxt, Item."No."), Problems);
        if Item.Type <> Item.Type::Inventory then
            AddProblem(ReplProposalLine, StrSubstNo(NotInStockTxt, Item."No."), Problems);

        if ReplProposalLine."Variant Code" = '' then
            exit;
        ItemVariant.SetLoadFields(Blocked);
        if not ItemVariant.Get(ReplProposalLine."Item No.", ReplProposalLine."Variant Code") then
            AddProblem(ReplProposalLine, StrSubstNo(NoVariantTxt, Item."No.", ReplProposalLine."Variant Code"), Problems)
        else
            if ItemVariant.Blocked then
                AddProblem(ReplProposalLine, StrSubstNo(VariantBlockedTxt, Item."No.", ItemVariant.Code), Problems);
    end;

    local procedure CheckRoute(ReplProposalLine: Record "Repl. Proposal Line"; var Problems: List of [Text])
    var
        TransferRoute: Record "Transfer Route";
        FromIsGood, ToIsGood : Boolean;
    begin
        FromIsGood := CheckLocation(ReplProposalLine, ReplProposalLine."Transfer-from Code", Problems);
        ToIsGood := CheckLocation(ReplProposalLine, ReplProposalLine."Transfer-to Code", Problems);
        if not (FromIsGood and ToIsGood) then
            exit;
        if ReplProposalLine."Transfer-from Code" = ReplProposalLine."Transfer-to Code" then begin
            AddProblem(ReplProposalLine, StrSubstNo(SameLocationTxt, ReplProposalLine."Transfer-to Code"), Problems);
            exit;
        end;
        // Without an in-transit location the order could be created, and then not be shipped.
        if TransferRoute.Get(ReplProposalLine."Transfer-from Code", ReplProposalLine."Transfer-to Code") then
            if TransferRoute."In-Transit Code" <> '' then
                exit;
        AddProblem(ReplProposalLine, StrSubstNo(NoRouteTxt, ReplProposalLine."Transfer-from Code", ReplProposalLine."Transfer-to Code"), Problems);
    end;

    local procedure CheckLocation(ReplProposalLine: Record "Repl. Proposal Line"; LocationCode: Code[10]; var Problems: List of [Text]): Boolean
    var
        Location: Record Location;
    begin
        Location.SetLoadFields("Use As In-Transit");
        if not Location.Get(LocationCode) then begin
            AddProblem(ReplProposalLine, StrSubstNo(NoLocationTxt, LocationCode), Problems);
            exit(false);
        end;
        if Location."Use As In-Transit" then begin
            AddProblem(ReplProposalLine, StrSubstNo(InTransitTxt, LocationCode), Problems);
            exit(false);
        end;
        exit(true);
    end;

    local procedure AddProblem(ReplProposalLine: Record "Repl. Proposal Line"; Problem: Text; var Problems: List of [Text])
    begin
        Problems.Add(StrSubstNo(LineProblemTxt, ReplProposalLine."Line No.", Problem));
    end;

    /// <summary>
    /// As many problems as fit on a screen. A proposal for a company with other item numbers has one on every line.
    /// </summary>
    local procedure ToText(Problems: List of [Text]): Text
    var
        Result: TextBuilder;
        Problem: Text;
        MostShown, NotShown : Integer;
    begin
        MostShown := 20;
        NotShown := Problems.Count() - MostShown;
        if NotShown > 0 then begin
            Problems := Problems.GetRange(1, MostShown);
            Problems.Add(StrSubstNo(AndMoreTxt, NotShown));
        end;
        foreach Problem in Problems do
            Result.AppendLine(Problem);
        exit(Result.ToText().TrimEnd());
    end;

    local procedure CreateOrders(ProposalNo: Integer)
    var
        ReplProposalLine: Record "Repl. Proposal Line";
        TransferHeader: Record "Transfer Header";
    begin
        ReplProposalLine.SetCurrentKey("Proposal No.", "Transfer-from Code", "Transfer-to Code", "Item No.", "Variant Code");
        ReplProposalLine.SetRange("Proposal No.", ProposalNo);
        ReplProposalLine.FindSet(true);
        repeat
            if (TransferHeader."Transfer-from Code" <> ReplProposalLine."Transfer-from Code")
                or (TransferHeader."Transfer-to Code" <> ReplProposalLine."Transfer-to Code")
            then
                InsertHeader(ReplProposalLine, TransferHeader);
            InsertLine(ReplProposalLine, TransferHeader);
            ReplProposalLine."Transfer Order No." := TransferHeader."No.";
            ReplProposalLine.Modify();
        until ReplProposalLine.Next() = 0;
    end;

    local procedure InsertHeader(ReplProposalLine: Record "Repl. Proposal Line"; var TransferHeader: Record "Transfer Header")
    begin
        Clear(TransferHeader);
        TransferHeader.Insert(true);
        // The second one looks up the route: the in-transit location, the shipping agent and the days on the way.
        TransferHeader.Validate("Transfer-from Code", ReplProposalLine."Transfer-from Code");
        TransferHeader.Validate("Transfer-to Code", ReplProposalLine."Transfer-to Code");
        TransferHeader."Repl. Proposal No." := ReplProposalLine."Proposal No.";
        TransferHeader.Modify(true);
    end;

    local procedure InsertLine(ReplProposalLine: Record "Repl. Proposal Line"; TransferHeader: Record "Transfer Header")
    var
        TransferLine: Record "Transfer Line";
    begin
        // The first line of an order. Insert gives the next ones their numbers.
        TransferLine."Document No." := TransferHeader."No.";
        TransferLine."Line No." := 10000;
        TransferLine.Validate("Item No.", ReplProposalLine."Item No.");
        TransferLine.Validate("Variant Code", ReplProposalLine."Variant Code");
        TransferLine.Validate(Quantity, ReplProposalLine.Quantity);
        TransferLine.Insert(true);
    end;
}
