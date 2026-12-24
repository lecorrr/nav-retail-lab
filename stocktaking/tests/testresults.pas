{ What comes out of a count: the totals, and the file for Navision. }
unit TestResults;

{$mode objfpc}{$H+}

interface

uses
  fpcunit;

type
  TTotalsTests = class(TTestCase)
  published
    procedure MissingAndSurplusAreKeptApart;
    procedure WhatNobodyCountedIsNotMissing;
  end;

  TJournalFileTests = class(TTestCase)
  published
    procedure ALineHasNavisionsFieldsInTheirOrder;
    procedure TheRowsSayWhichWayTheStockGoes;
    procedure ASeparatorInsideAValueIsQuoted;
  end;

implementation

uses
  SysUtils, Classes, testregistry, Counts, JournalFile, Totals;

function Difference(Book: Double; Counted: Integer; UnitCost: Currency; State: TLineState): TDifference;
begin
  Result := Default(TDifference);
  Result.BookQty := Book;
  Result.CountedQty := Counted;
  Result.DifferenceQty := Counted - Book;
  Result.DifferenceCost := UnitCost * (Counted - Book);
  Result.BookCost := UnitCost * Book;
  Result.State := State;
end;

procedure TTotalsTests.MissingAndSurplusAreKeptApart;
var
  Sum: TTotals;
begin
  Sum := AddUp([Difference(10, 7, 12.5, lsCounted), Difference(5, 4, 100, lsCounted), Difference(0, 2, 30, lsMoved)]);
  AssertEquals(4, Sum.MissingQty, 0.0001);
  AssertEquals(137.5, Sum.MissingCost, 0.0001);
  AssertEquals(2, Sum.SurplusQty, 0.0001);
  AssertEquals(60, Sum.SurplusCost, 0.0001);
  AssertEquals(0, Sum.NotCounted);
end;

procedure TTotalsTests.WhatNobodyCountedIsNotMissing;
var
  Sum: TTotals;
begin
  Sum := AddUp([Difference(3, 0, 20, lsNotCounted), Difference(1, 0, 5, lsNotCounted), Difference(4, 0, 1, lsCounted)]);
  AssertEquals(2, Sum.NotCounted);
  AssertEquals(65, Sum.NotCountedCost, 0.0001);
  AssertEquals(4, Sum.MissingQty, 0.0001);
end;

function Line(EntryType: Integer; const ItemNo: string): TJournalLine;
begin
  Result := Default(TJournalLine);
  Result.PostingDate := EncodeDate(2026, 12, 5);
  Result.DocumentNo := 'INV-17';
  Result.EntryType := EntryType;
  Result.ItemNo := ItemNo;
  Result.LocationCode := 'S001';
  Result.Quantity := 2.5;
  Result.QtyCalculated := 10;
  Result.QtyPhysInventory := 7.5;
  Result.UnitCost := 1234.56789;
end;

{ The rows of the file, the first of which has the names of the fields. }
function Rows(const Lines: TJournalLines): TStringArray;
begin
  Result := JournalToText(Lines).TrimRight.Split([#13#10]);
end;

procedure TJournalFileTests.ALineHasNavisionsFieldsInTheirOrder;
var
  Table: TStringArray;
begin
  Table := Rows([Line(3, '100001')]);
  AssertEquals(2, Length(Table));
  AssertEquals('the mark that Excel looks for', #$EF#$BB#$BF, Copy(Table[0], 1, 3));
  AssertEquals('Posting Date;Document No.;Entry Type;Item No.;Variant Code;Location Code;Quantity;Qty. (Calculated);'
    + 'Qty. (Phys. Inventory);Unit Cost', Copy(Table[0], 4, MaxInt));
  AssertEquals('2026-12-05;INV-17;Negative Adjmt.;100001;;S001;2,5;10;7,5;1234,56789', Table[1]);
end;

procedure TJournalFileTests.TheRowsSayWhichWayTheStockGoes;
var
  Table: TStringArray;
begin
  Table := Rows([Line(2, '100001'), Line(3, '100002')]);
  AssertTrue(Table[1], Pos(';Positive Adjmt.;100001;', Table[1]) > 0);
  AssertTrue(Table[2], Pos(';Negative Adjmt.;100002;', Table[2]) > 0);
end;

procedure TJournalFileTests.ASeparatorInsideAValueIsQuoted;
begin
  AssertTrue(Pos(';"A;""1""";', Rows([Line(2, 'A;"1"')])[1]) > 0);
end;

initialization
  RegisterTests([TTotalsTests, TJournalFileTests]);
end.
