{ The items that the tests count, scan and send. }
unit TestItems;

{$mode objfpc}{$H+}

interface

uses
  Counts;

const
  FirstCode = '2000001000014';
  SecondCode = '2000001000021';

function MakeItem(const ItemNo, Description: string; const VariantCode: string = ''): TItem;
function MakeBarCoded(const ItemNo, BarCode: string; const VariantCode: string = ''): TBarCodedItem;
{ 100001 and 100002 with the two codes, and 100003 without one. }
function ThreeItems: TBarCodedItems;

implementation

function MakeItem(const ItemNo, Description: string; const VariantCode: string): TItem;
begin
  Result.ItemNo := ItemNo;
  Result.VariantCode := VariantCode;
  Result.Description := Description;
end;

function MakeBarCoded(const ItemNo, BarCode: string; const VariantCode: string): TBarCodedItem;
begin
  Result.Item := MakeItem(ItemNo, 'Іграшки ' + ItemNo, VariantCode);
  Result.BarCode := BarCode;
end;

function ThreeItems: TBarCodedItems;
begin
  Result := nil;
  SetLength(Result, 3);
  Result[0] := MakeBarCoded('100001', FirstCode);
  Result[1] := MakeBarCoded('100002', SecondCode);
  Result[2] := MakeBarCoded('100003', '');
end;

end.
