namespace Lecorrr.Lab;

using Microsoft.Finance.GeneralLedger.Account;
using Microsoft.Finance.GeneralLedger.Ledger;
using Microsoft.Finance.GeneralLedger.Setup;
using Microsoft.Inventory.Costing;
using Microsoft.Inventory.Item;
using Microsoft.Inventory.Ledger;
using Microsoft.Inventory.Reconciliation;

/// <summary>
/// Has Business Central's own code post the cost of goods to the general ledger and compare the stock with it. A test
/// holds the answers against those of sim.PostInventoryCost and rpt.StockAgainstLedger in SQL Server. The code is
/// codeunits 5802 and 5845, which have come down from Navision.
/// </summary>
codeunit 50124 "Lab Inventory Cost"
{
    Permissions =
        tabledata "Value Entry" = rimd;

    var
        Company: JsonObject;
        Found: JsonObject;
        LabFilterTok: Label 'LAB*', Locked = true;
        TakenBackErr: Label 'The comparison is over, and nothing of it stays in the company.', Locked = true;

    trigger OnRun()
    begin
        CreateAccounts();
        CreateValueEntries();
        PostCost();
        CompareWithStock();
        Error(TakenBackErr);
    end;

    /// <summary>
    /// Copies the accounts and the value entries of the lab, posts their cost, compares, and takes everything back.
    /// </summary>
    /// <param name="companyInSqlServer">
    /// A JSON object with the arrays accounts, stockAccounts, otherAccounts, items and valueEntries, the day up to
    /// which to post, and the day to compare on. Its accounts and items begin with LAB.
    /// </param>
    /// <returns>A JSON object with the entries in the general ledger, the documents that still wait, and the comparison.</returns>
    procedure PostAndCompare(companyInSqlServer: Text) Answer: Text
    var
        LabInventoryCost: Codeunit "Lab Inventory Cost";
    begin
        LabInventoryCost.TakeCompany(companyInSqlServer);
        // An error takes back whatever the codeunit wrote. What it has in memory stays.
        if not LabInventoryCost.Run() then
            if GetLastErrorText() <> TakenBackErr then
                Error(GetLastErrorText());
        LabInventoryCost.GiveAnswer(Answer);
    end;

    internal procedure TakeCompany(Document: Text)
    begin
        Company.ReadFrom(Document);
    end;

    internal procedure GiveAnswer(var Answer: Text)
    begin
        Found.WriteTo(Answer);
    end;

    local procedure CreateAccounts()
    var
        InventoryPostingSetup: Record "Inventory Posting Setup";
        GeneralPostingSetup: Record "General Posting Setup";
        Element: JsonToken;
    begin
        // Codeunit 5845 goes over every account in the setup. Here it finds the lab's alone.
        InventoryPostingSetup.DeleteAll();
        GeneralPostingSetup.DeleteAll();
        foreach Element in Company.GetArray('accounts') do
            CreateAccount(Element.AsObject());
        foreach Element in Company.GetArray('stockAccounts') do
            SetStockAccount(Element.AsObject());
        foreach Element in Company.GetArray('otherAccounts') do
            SetOtherAccounts(Element.AsObject());
    end;

    local procedure CreateAccount(Values: JsonObject)
    var
        GLAccount: Record "G/L Account";
    begin
        GLAccount."No." := Code20(Values, 'no');
        GLAccount.Name := GLAccount."No.";
        GLAccount.Blocked := Values.GetBoolean('isBlocked');
        GLAccount.Insert();
    end;

    local procedure SetStockAccount(Values: JsonObject)
    var
        InventoryPostingSetup: Record "Inventory Posting Setup";
    begin
        InventoryPostingSetup."Location Code" := Code10(Values, 'locationCode');
        InventoryPostingSetup."Invt. Posting Group Code" := Code20(Values, 'postingGroup');
        InventoryPostingSetup."Inventory Account" := Code20(Values, 'accountNo');
        InventoryPostingSetup.Insert();
    end;

    local procedure SetOtherAccounts(Values: JsonObject)
    var
        GeneralPostingSetup: Record "General Posting Setup";
    begin
        GeneralPostingSetup."Gen. Bus. Posting Group" := Code20(Values, 'businessGroup');
        GeneralPostingSetup."Gen. Prod. Posting Group" := Code20(Values, 'productGroup');
        GeneralPostingSetup."COGS Account" := Code20(Values, 'costOfGoodsSold');
        GeneralPostingSetup."Inventory Adjmt. Account" := Code20(Values, 'adjustment');
        GeneralPostingSetup."Direct Cost Applied Account" := Code20(Values, 'directCost');
        GeneralPostingSetup.Insert();
    end;

    local procedure CreateValueEntries()
    var
        Item: Record Item;
        ValueEntry: Record "Value Entry";
        Element: JsonToken;
        LastEntryNo: Integer;
    begin
        foreach Element in Company.GetArray('items') do begin
            Item."No." := CopyStr(Element.AsValue().AsCode(), 1, MaxStrLen(Item."No."));
            Item.Insert();
        end;
        if ValueEntry.FindLast() then
            LastEntryNo := ValueEntry."Entry No.";
        foreach Element in Company.GetArray('valueEntries') do begin
            LastEntryNo += 1;
            CreateValueEntry(LastEntryNo, Element.AsObject());
        end;
    end;

    local procedure CreateValueEntry(EntryNo: Integer; Values: JsonObject)
    var
        ValueEntry: Record "Value Entry";
    begin
        ValueEntry."Entry No." := EntryNo;
        ValueEntry."Item Ledger Entry No." := EntryNo;
        ValueEntry."Item No." := Code20(Values, 'itemNo');
        ValueEntry."Location Code" := Code10(Values, 'locationCode');
        ValueEntry."Posting Date" := Values.GetDate('postingDate');
        ValueEntry."Document No." := Code20(Values, 'documentNo');
        ValueEntry."Item Ledger Entry Type" := Enum::"Item Ledger Entry Type".FromInteger(Values.GetInteger('type'));
        ValueEntry."Inventory Posting Group" := Code20(Values, 'postingGroup');
        ValueEntry."Gen. Bus. Posting Group" := Code20(Values, 'businessGroup');
        ValueEntry."Gen. Prod. Posting Group" := Code20(Values, 'productGroup');
        ValueEntry."Cost Amount (Actual)" := Values.GetDecimal('costAmount');
        ValueEntry.Inventoriable := true;
        ValueEntry.Insert();
    end;

    /// <summary>
    /// What report 1002 does when it posts per posting group.
    /// </summary>
    local procedure PostCost()
    var
        ValueEntry: Record "Value Entry";
        GLEntry: Record "G/L Entry";
        InventoryPostingToGL: Codeunit "Inventory Posting To G/L";
        Entries, Waiting : JsonArray;
        Entry: JsonObject;
    begin
        InventoryPostingToGL.Initialize(true);
        ValueEntry.SetFilter("Item No.", LabFilterTok);
        ValueEntry.SetRange("Posting Date", 0D, Company.GetDate('postUpTo'));
        if ValueEntry.FindSet() then
            repeat
                InventoryPostingToGL.BufferInvtPosting(ValueEntry);
            until ValueEntry.Next() = 0;
        InventoryPostingToGL.PostInvtPostBufPerPostGrp('LAB', '');

        GLEntry.SetFilter("G/L Account No.", LabFilterTok);
        if GLEntry.FindSet() then
            repeat
                Clear(Entry);
                Entry.Add('accountNo', GLEntry."G/L Account No.");
                Entry.Add('postingDate', GLEntry."Posting Date");
                Entry.Add('description', GLEntry.Description);
                Entry.Add('amount', GLEntry.Amount);
                Entries.Add(Entry);
            until GLEntry.Next() = 0;
        Found.Add('entries', Entries);

        ValueEntry.SetRange("Posting Date");
        if ValueEntry.FindSet() then
            repeat
                if ValueEntry."Cost Posted to G/L" <> ValueEntry."Cost Amount (Actual)" then
                    Waiting.Add(ValueEntry."Document No.");
            until ValueEntry.Next() = 0;
        Found.Add('waiting', Waiting);
    end;

    /// <summary>
    /// What the page Inventory - G/L Reconciliation shows.
    /// </summary>
    local procedure CompareWithStock()
    var
        InventoryReportHeader: Record "Inventory Report Header";
        TempInventoryReportEntry: Record "Inventory Report Entry" temporary;
        GetInventoryReport: Codeunit "Get Inventory Report";
        Balances: JsonObject;
        StockValue: Decimal;
    begin
        InventoryReportHeader.SetFilter("Item Filter", LabFilterTok);
        InventoryReportHeader.SetRange("Posting Date Filter", 0D, Company.GetDate('compareOn'));
        GetInventoryReport.SetReportHeader(InventoryReportHeader);
        GetInventoryReport.Run(TempInventoryReportEntry);

        TempInventoryReportEntry.Reset();
        if TempInventoryReportEntry.FindSet() then
            repeat
                case TempInventoryReportEntry.Type of
                    TempInventoryReportEntry.Type::Item:
                        StockValue += TempInventoryReportEntry.Inventory;
                    TempInventoryReportEntry.Type::"G/L Account":
                        if TempInventoryReportEntry.Inventory <> 0 then
                            Balances.Add(TempInventoryReportEntry."No.", TempInventoryReportEntry.Inventory);
                    TempInventoryReportEntry.Type::" ":
                        Found.Add('ledgerMinusStock', TempInventoryReportEntry.Inventory);
                end;
            until TempInventoryReportEntry.Next() = 0;
        Found.Add('stockValue', StockValue);
        Found.Add('balances', Balances);
    end;

    local procedure Code10(Values: JsonObject; Name: Text) Value: Code[10]
    begin
        Value := CopyStr(Values.GetText(Name), 1, MaxStrLen(Value));
    end;

    local procedure Code20(Values: JsonObject; Name: Text) Value: Code[20]
    begin
        Value := CopyStr(Values.GetText(Name), 1, MaxStrLen(Value));
    end;
}
