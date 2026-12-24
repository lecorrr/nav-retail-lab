{ A server of stock counts in memory. It can be out of reach, and it can lose its answer after the work is done, which
  is the case that makes a program count something twice. }
unit FakeServer;

{$mode objfpc}{$H+}

interface

uses
  Counts;

type
  TFailure = (
    flNone,
    flUnreachable,  // nothing gets through
    flAnswerLost,  // the scans are stored, and the connection breaks before the answer
    flClosedMeanwhile,  // somebody ends the count between two calls
    flRecountMeanwhile  // somebody sends the first item back between two calls
  );

  TFakeServer = class(TInterfacedObject, ICountServer)
  public
    Failure: TFailure;
    IsOpen: Boolean;
    News: TNews;
    RecountList: TRecounts;
    RefusedItem: string;  // a scan of this item is refused
    ItemList: TBarCodedItems;
    Stored: TScans;  // each scan once, in the order in which they came
    Received: Integer;  // scans that were sent, the repeated ones included
    Calls: Integer;
    constructor Create;
    function Total(const ItemNo: string): Integer;

    function MaySupervise: Boolean;
    function OpenCounts: TStockCounts;
    function Items: TBarCodedItems;
    function State(CountId: Integer): TCountState;
    function Recounts(CountId: Integer): TRecounts;
    function RecordScans(CountId: Integer; const Scans: TScans): TScanAnswers;
    function Locations: TLocations;
    function StartCount(const LocationCode, StartedBy: string): Integer;
    function Differences(CountId: Integer): TDifferences;
    procedure RecountItem(CountId: Integer; const Item: TItem; const AskedBy: string);
    procedure CloseCount(CountId: Integer; const ClosedBy: string; NotCountedIsZero: Boolean);
    procedure CancelCount(CountId: Integer; const CancelledBy: string);
    function JournalLines(CountId: Integer): TJournalLines;
  private
    procedure Reach;
  end;

implementation

uses
  TestItems;

constructor TFakeServer.Create;
begin
  inherited Create;
  IsOpen := True;
  ItemList := ThreeItems;
end;

procedure TFakeServer.Reach;
begin
  Inc(Calls);
  if Failure = flUnreachable then
    raise ENoConnection.Create('unreachable');
end;

function TFakeServer.Total(const ItemNo: string): Integer;
var
  Scan: TScan;
begin
  Result := 0;
  for Scan in Stored do
    if Scan.ItemNo = ItemNo then
      Inc(Result, Scan.Quantity);
end;

function TFakeServer.MaySupervise: Boolean;
begin
  Reach;
  Result := True;
end;

function TFakeServer.OpenCounts: TStockCounts;
begin
  Reach;
  Result := nil;
  SetLength(Result, 1);
  Result[0] := Default(TStockCount);
  Result[0].Id := 1;
  Result[0].LocationCode := 'S001';
end;

function TFakeServer.Items: TBarCodedItems;
begin
  Reach;
  Result := ItemList;
end;

function TFakeServer.State(CountId: Integer): TCountState;
begin
  Reach;
  Result := Default(TCountState);
  Result.IsOpen := IsOpen;
  if CountId > 0 then
    Result.News := News;
  if Failure = flClosedMeanwhile then
    IsOpen := False;
  if Failure = flRecountMeanwhile then
    RecountItem(CountId, ItemList[0].Item, 'Ірина');
end;

function TFakeServer.Recounts(CountId: Integer): TRecounts;
begin
  Reach;
  if CountId = 0 then
    Exit(nil);
  Result := Copy(RecountList);
end;

function TFakeServer.RecordScans(CountId: Integer; const Scans: TScans): TScanAnswers;
var
  Index: Integer;
  Known: Boolean;
  Old: TScan;
begin
  Reach;
  if not IsOpen or (CountId = 0) then
    raise EServerRefused.Create(NoOpenCount, 'There is no such open count.');
  Result := nil;
  SetLength(Result, Length(Scans));
  for Index := 0 to High(Scans) do
  begin
    Inc(Received);
    Result[Index].ScanId := Scans[Index].Id;
    Result[Index].Outcome := soStored;
    if Scans[Index].ItemNo = RefusedItem then
    begin
      Result[Index].Outcome := soUnknownItem;
      Continue;
    end;
    Known := False;
    for Old in Stored do
      Known := Known or (Old.Id = Scans[Index].Id);
    if not Known then
      Insert(Scans[Index], Stored, Length(Stored));
  end;
  if Failure = flAnswerLost then
    raise ENoConnection.Create('the answer was lost');
end;

function TFakeServer.Locations: TLocations;
begin
  Reach;
  Result := nil;
  SetLength(Result, 1);
  Result[0].Code := 'S001';
  Result[0].Name := 'Магазин 1';
  Result[0].OpenCountId := 1;
end;

function TFakeServer.StartCount(const LocationCode, StartedBy: string): Integer;
begin
  Reach;
  Result := Length(LocationCode) + Length(StartedBy);
end;

function TFakeServer.Differences(CountId: Integer): TDifferences;
begin
  Reach;
  Result := nil;
  SetLength(Result, CountId - CountId);
end;

procedure TFakeServer.RecountItem(CountId: Integer; const Item: TItem; const AskedBy: string);
var
  Recount: TRecount;
begin
  Reach;
  if (CountId = 0) or (AskedBy = '') then
    raise EServerRefused.Create(NoOpenCount, 'There is no such open count.');
  Inc(News.RecountNo);
  Recount.Item := Item;
  Recount.RecountNo := News.RecountNo;
  Recount.IsWaiting := True;
  Insert(Recount, RecountList, Length(RecountList));
end;

procedure TFakeServer.CloseCount(CountId: Integer; const ClosedBy: string; NotCountedIsZero: Boolean);
begin
  Reach;
  IsOpen := (CountId = 0) or (ClosedBy = '') or not NotCountedIsZero;
end;

procedure TFakeServer.CancelCount(CountId: Integer; const CancelledBy: string);
begin
  Reach;
  IsOpen := (CountId = 0) or (CancelledBy = '');
end;

function TFakeServer.JournalLines(CountId: Integer): TJournalLines;
begin
  Reach;
  Result := nil;
  SetLength(Result, CountId - CountId);
end;

end.
