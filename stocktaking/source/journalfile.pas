{ The differences of a closed count as a file for Navision's physical inventory journal. }
unit JournalFile;

{$mode objfpc}{$H+}

interface

uses
  Counts;

{ Field names as in Navision, semicolons and decimal commas. Excel with Ukrainian settings opens it as a table. }
function JournalToText(const Lines: TJournalLines): string;

implementation

uses
  SysUtils;

const
  // Without it Excel takes the text for another encoding.
  Utf8Mark = #$EF#$BB#$BF;
  Header = 'Posting Date;Document No.;Entry Type;Item No.;Variant Code;Location Code;Quantity;'
    + 'Qty. (Calculated);Qty. (Phys. Inventory);Unit Cost';
  EntryTypes: array[2..3] of string = ('Positive Adjmt.', 'Negative Adjmt.');

function Number(Value: Double): string;
var
  Settings: TFormatSettings;
begin
  Settings := DefaultFormatSettings;
  Settings.DecimalSeparator := ',';
  Result := FormatFloat('0.#####', Value, Settings);
end;

function Field(const Value: string): string;
begin
  if Value.IndexOfAny([';', '"', #10, #13]) < 0 then
    Exit(Value);
  Result := '"' + StringReplace(Value, '"', '""', [rfReplaceAll]) + '"';
end;

function JournalToText(const Lines: TJournalLines): string;
var
  Line: TJournalLine;
begin
  Result := Utf8Mark + Header + #13#10;
  for Line in Lines do
    Result := Result + string.Join(';', [
      FormatDateTime('yyyy-mm-dd', Line.PostingDate),
      Field(Line.DocumentNo),
      EntryTypes[Line.EntryType],
      Field(Line.ItemNo),
      Field(Line.VariantCode),
      Field(Line.LocationCode),
      Number(Line.Quantity),
      Number(Line.QtyCalculated),
      Number(Line.QtyPhysInventory),
      Number(Line.UnitCost)]) + #13#10;
end;

end.
