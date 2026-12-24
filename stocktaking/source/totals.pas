{ What the differences of a count add up to. }
unit Totals;

{$mode objfpc}{$H+}

interface

uses
  Counts;

type
  TTotals = record
    MissingQty: Double;
    MissingCost: Currency;
    SurplusQty: Double;
    SurplusCost: Currency;
    { Items in the books that nobody has scanned. They may be missing or just not counted yet, so they are apart. }
    NotCounted: Integer;
    NotCountedCost: Currency;
  end;

{ Missing goods are not set off against surplus ones: ten too few here and ten too many there are two mistakes. }
function AddUp(const Lines: TDifferences): TTotals;

implementation

function AddUp(const Lines: TDifferences): TTotals;
var
  Line: TDifference;
begin
  Result := Default(TTotals);
  for Line in Lines do
    if Line.State = lsNotCounted then
    begin
      Inc(Result.NotCounted);
      Result.NotCountedCost := Result.NotCountedCost + Line.BookCost;
    end
    else if Line.DifferenceQty < 0 then
    begin
      Result.MissingQty := Result.MissingQty - Line.DifferenceQty;
      Result.MissingCost := Result.MissingCost - Line.DifferenceCost;
    end
    else
    begin
      Result.SurplusQty := Result.SurplusQty + Line.DifferenceQty;
      Result.SurplusCost := Result.SurplusCost + Line.DifferenceCost;
    end;
end;

end.
