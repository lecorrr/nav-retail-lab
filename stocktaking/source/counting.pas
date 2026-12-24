{ One person counting in one store: finds the item behind what was scanned or typed, and hands the scan to the queue. }
unit Counting;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Counts, Catalogue, ScanQueue;

type
  { What was entered cannot be counted. The message is for the person who entered it. }
  EEntryRefused = class(Exception);

  TCounting = class
  private
    FCatalogue: TCatalogue;
    FQueue: TScanQueue;
    FPerson: string;
    FShelf: string;
    function FindItem(const Code: string): TItem;
  public
    { The catalogue and the queue stay the caller's. }
    constructor Create(ACatalogue: TCatalogue; AQueue: TScanQueue; const APerson: string);
    { Returns the scan once it is safe in the queue. }
    function Enter(const Text: string): TScan;
    { Takes back the last scan, and with every further call the one before it. }
    function TakeBack: TScan;
    property Shelf: string read FShelf write FShelf;
  end;

implementation

uses
  DateUtils, ScanEntry, Texts;

function NewId: string;
var
  Id: TGuid;
begin
  if CreateGUID(Id) <> 0 then
    raise Exception.Create('The system gave no GUID.');
  Result := LowerCase(Copy(GUIDToString(Id), 2, 36));
end;

constructor TCounting.Create(ACatalogue: TCatalogue; AQueue: TScanQueue; const APerson: string);
begin
  inherited Create;
  FCatalogue := ACatalogue;
  FQueue := AQueue;
  FPerson := APerson;
end;

function TCounting.FindItem(const Code: string): TItem;
begin
  case FCatalogue.Find(Code, Result) of
    frUnknown: raise EEntryRefused.CreateFmt(SUnknownCode, [Code]);
    frMisread: raise EEntryRefused.CreateFmt(SMisreadCode, [Code]);
    frAmbiguous: raise EEntryRefused.CreateFmt(SAmbiguousCode, [Code]);
    frFound: ;
  end;
end;

function TCounting.Enter(const Text: string): TScan;
var
  Entry: TEntry;
  Item: TItem;
  Found: Integer;
begin
  try
    Entry := ParseEntry(Text);
  except
    on E: EBadEntry do
      case E.Problem of
        epQuantity: raise EEntryRefused.Create(SBadQuantity);
        epEmpty, epNoCode: raise EEntryRefused.Create(SNoCode);
      end;
  end;
  Item := FindItem(Entry.Code);
  // Nobody can take back more than they put in. A mistake of somebody else is a case for a recount.
  if Entry.Quantity < 0 then
  begin
    Found := FQueue.Found(Item);
    if Found + Entry.Quantity < 0 then
      raise EEntryRefused.CreateFmt(STooMuchBack, [Found]);
  end;

  Result := Default(TScan);
  Result.Id := NewId;
  Result.ItemNo := Item.ItemNo;
  Result.VariantCode := Item.VariantCode;
  Result.Quantity := Entry.Quantity;
  Result.Shelf := FShelf;
  Result.CountedBy := FPerson;
  Result.ScannedAt := LocalTimeToUniversal(Now);
  FQueue.Add(Result);
end;

function TCounting.TakeBack: TScan;
begin
  if not FQueue.TakeBack(NewId, LocalTimeToUniversal(Now), Result) then
    raise EEntryRefused.Create(SNothingToTakeBack);
end;

end.
