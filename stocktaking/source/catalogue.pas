{ Every item that can be on a shelf, found by its bar code or its number. It is kept in memory, so that people can go on
  counting when the server is out of reach. }
unit Catalogue;

{$mode objfpc}{$H+}

interface

uses
  fgl, Counts;

type
  TFindResult = (frFound, frUnknown, frMisread, frAmbiguous);

  TCatalogue = class
  private
    type
      TPlaces = specialize TFPGMap<string, Integer>;  // code to place in FItems
    const
      Ambiguous = -1;
    var
      FItems: TItems;
      FUsed: Integer;  // of FItems
      FNumbers: TPlaces;
      FBarCodes: TPlaces;
    function Store(const Item: TItem): Integer;
    function AddItem(const Item: TItem): Integer;
    procedure AddBarCode(const Code: string; Place: Integer);
    function GetCount: Integer;
  public
    constructor Create(const Items: TBarCodedItems);
    destructor Destroy; override;
    { Code is what somebody scanned or typed. The number of an item goes before a bar code that looks the same. }
    function Find(const Code: string; out Item: TItem): TFindResult;
    function Describe(const ItemNo: string): string;
    property Count: Integer read GetCount;
  end;

implementation

uses
  SysUtils, BarCodes;

constructor TCatalogue.Create(const Items: TBarCodedItems);
var
  Coded: TBarCodedItem;
  Place: Integer;
begin
  inherited Create;
  FNumbers := TPlaces.Create;
  FNumbers.Sorted := True;
  FBarCodes := TPlaces.Create;
  FBarCodes.Sorted := True;
  // A row brings one item, or two: a variant and the item by itself.
  SetLength(FItems, 2 * Length(Items));
  for Coded in Items do
  begin
    Place := AddItem(Coded.Item);
    if Coded.BarCode <> '' then
      AddBarCode(CanonicalBarCode(UpperCase(Coded.BarCode)), Place);
  end;
end;

destructor TCatalogue.Destroy;
begin
  FBarCodes.Free;
  FNumbers.Free;
  inherited Destroy;
end;

function TCatalogue.Store(const Item: TItem): Integer;
begin
  Result := FUsed;
  FItems[Result] := Item;
  Inc(FUsed);
end;

{ The rows are in order of item and variant, so the same item can only be the last one. }
function TCatalogue.AddItem(const Item: TItem): Integer;
var
  Plain: TItem;
begin
  if (FUsed > 0) and SameItem(FItems[FUsed - 1], Item) then
    Exit(FUsed - 1);
  if FNumbers.IndexOf(Item.ItemNo) < 0 then
  begin
    Plain := Item;
    Plain.VariantCode := '';
    Result := Store(Plain);
    FNumbers.Add(Item.ItemNo, Result);
    if Item.VariantCode = '' then
      Exit;
  end;
  Result := Store(Item);
end;

procedure TCatalogue.AddBarCode(const Code: string; Place: Integer);
var
  Known: Integer;
begin
  Known := FBarCodes.IndexOf(Code);
  if Known < 0 then
    FBarCodes.Add(Code, Place)
  // One code on two items is a mistake in the master data. Counting the wrong one would be worse than asking.
  else if FBarCodes.Data[Known] <> Place then
    FBarCodes.Data[Known] := Ambiguous;
end;

function TCatalogue.GetCount: Integer;
begin
  Result := FNumbers.Count;
end;

function TCatalogue.Find(const Code: string; out Item: TItem): TFindResult;
var
  Index: Integer;
begin
  Item := Default(TItem);
  // Navision keeps numbers and codes in capitals.
  Index := FNumbers.IndexOf(UpperCase(Code));
  if Index >= 0 then
  begin
    Item := FItems[FNumbers.Data[Index]];
    Exit(frFound);
  end;
  Index := FBarCodes.IndexOf(CanonicalBarCode(UpperCase(Code)));
  if Index >= 0 then
  begin
    if FBarCodes.Data[Index] = Ambiguous then
      Exit(frAmbiguous);
    Item := FItems[FBarCodes.Data[Index]];
    Exit(frFound);
  end;
  if CheckBarCode(Code) = bcMisread then
    Result := frMisread
  else
    Result := frUnknown;
end;

function TCatalogue.Describe(const ItemNo: string): string;
var
  Index: Integer;
begin
  Result := '';
  Index := FNumbers.IndexOf(ItemNo);
  if Index >= 0 then
    Result := FItems[FNumbers.Data[Index]].Description;
end;

end.
