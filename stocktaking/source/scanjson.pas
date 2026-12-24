{ Scans as JSON: the form in which they are kept in a file and in which cnt.RecordScans takes them. }
unit ScanJson;

{$mode objfpc}{$H+}

interface

uses
  fpjson, Counts;

function ScanToJson(const Scan: TScan): TJSONObject;
{ Raises EJSON when something is missing or of the wrong type. }
function ScanFromJson(Json: TJSONObject): TScan;
function ScansToText(const Scans: TScans): string;

implementation

uses
  DateUtils;

function ScanToJson(const Scan: TScan): TJSONObject;
begin
  Result := TJSONObject.Create([
    'scanId', Scan.Id,
    'itemNo', Scan.ItemNo,
    'variantCode', Scan.VariantCode,
    'quantity', Scan.Quantity,
    'shelf', Scan.Shelf,
    'countedBy', Scan.CountedBy,
    'scannedAt', DateToISO8601(Scan.ScannedAt),
    'ledgerEntryNo', Scan.News.LedgerEntryNo,
    'recountNo', Scan.News.RecountNo]);
end;

function ScanFromJson(Json: TJSONObject): TScan;
begin
  Result.Id := Json.Strings['scanId'];
  Result.ItemNo := Json.Strings['itemNo'];
  Result.VariantCode := Json.Strings['variantCode'];
  Result.Quantity := Json.Integers['quantity'];
  Result.Shelf := Json.Strings['shelf'];
  Result.CountedBy := Json.Strings['countedBy'];
  Result.ScannedAt := ISO8601ToDate(Json.Strings['scannedAt']);
  Result.News.LedgerEntryNo := Json.Integers['ledgerEntryNo'];
  Result.News.RecountNo := Json.Integers['recountNo'];
end;

function ScansToText(const Scans: TScans): string;
var
  Rows: TJSONArray;
  Scan: TScan;
begin
  Rows := TJSONArray.Create;
  try
    for Scan in Scans do
      Rows.Add(ScanToJson(Scan));
    Result := Rows.AsJSON;
  finally
    Rows.Free;
  end;
end;

end.
