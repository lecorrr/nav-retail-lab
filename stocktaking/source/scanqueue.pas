{ Every scan of one person in one count, in a file from the moment it is made.

  The file is a journal: one JSON object on each line, only ever added to, and on the disk before anybody hears that the
  scan was taken. The connection can break, the program can crash and the power can go, and the scans are still there. }
unit ScanQueue;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, SyncObjs, Counts;

type
  TScanFate = (sfWaiting, sfStored, sfRefused);

  TQueuedScan = record
    Scan: TScan;
    Undoes: string;  // the id of the scan that this one takes back
    IsUndone: Boolean;
    Fate: TScanFate;
    Outcome: TScanOutcome;  // of a scan that is no longer waiting
  end;
  TQueuedScans = array of TQueuedScan;

  EQueueInUse = class(Exception);

  { One thread adds scans while another sends them. }
  TScanQueue = class
  private
    FLock: TCriticalSection;
    FFile: TFileStream;
    FScans: TQueuedScans;
    FCount: Integer;
    FFirstWaiting: Integer;  // everything before it has its answer
    FNews: TNews;
    FRecounts: TRecounts;
    FLostLines: Integer;
    procedure Load;
    procedure TakeLine(const Line: string);
    procedure Append(const Line: string);
    procedure Keep(const Scan: TScan; const Undoes: string);
    procedure Settle(const Answer: TScanAnswer);
    function IndexOf(const ScanId: string; From: Integer): Integer;
    function RecountOf(const Item: TItem): Integer;
    function CountOf(Fate: TScanFate): Integer;
  public
    { Raises EQueueInUse when another window has the file open. }
    constructor Create(const FileName: string);
    destructor Destroy; override;

    { Puts the news on the scan and keeps it. }
    procedure Add(var Scan: TScan);
    { The opposite of the newest scan that can be taken back. False when there is none. }
    function TakeBack(const Id: string; Moment: TDateTime; out Scan: TScan): Boolean;

    { The oldest scans that the server has not answered for. }
    function Waiting(Limit: Integer): TScans;
    procedure TakeAnswers(const Answers: TScanAnswers);
    procedure TakeNews(const News: TNews; const Recounts: TRecounts);
    function News: TNews;

    { How many pieces of an item this person has found, without those that a recount has set aside. }
    function Found(const Item: TItem): Integer;
    { The newest scans, the last one first. }
    function Newest(Limit: Integer): TQueuedScans;
    function Recounts: TRecounts;
    function WaitingCount: Integer;
    function RefusedCount: Integer;
    { Lines of the file that could not be read, as after a power cut in the middle of one. }
    property LostLines: Integer read FLostLines;
  end;

implementation

uses
  Math, fpjson, jsonparser, ScanJson;

constructor TScanQueue.Create(const FileName: string);
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  if not FileExists(FileName) then
    TFileStream.Create(FileName, fmCreate).Free;
  try
    FFile := TFileStream.Create(FileName, fmOpenReadWrite or fmShareExclusive);
  except
    on EFOpenError do
      raise EQueueInUse.CreateFmt('%s is in use', [FileName]);
  end;
  Load;
end;

destructor TScanQueue.Destroy;
begin
  FFile.Free;
  FLock.Free;
  inherited Destroy;
end;

procedure TScanQueue.Load;
var
  Text: string;
  Start, Stop: Integer;
begin
  Text := '';
  SetLength(Text, FFile.Size);
  if Text <> '' then
    FFile.ReadBuffer(Text[1], Length(Text));
  Start := 1;
  for Stop := 1 to Length(Text) do
    if Text[Stop] = #10 then
    begin
      TakeLine(Copy(Text, Start, Stop - Start));
      Start := Stop + 1;
    end;
  // The power went before the line was whole. Nobody was told that this scan was taken. It is cut off, because the next
  // line would end up behind it and be lost with it.
  if Start <= Length(Text) then
  begin
    Inc(FLostLines);
    FFile.Size := Start - 1;
  end;
end;

procedure TScanQueue.TakeLine(const Line: string);
var
  Json: TJSONData;
  Row: TJSONObject;
  Rows: TJSONArray;
  Answer: TScanAnswer;
  Index: Integer;
begin
  Json := nil;
  try
    try
      Json := GetJSON(Line);
      Row := Json as TJSONObject;
      if Row.Find('scan', jtObject) <> nil then
        Keep(ScanFromJson(Row.Objects['scan']), Row.Get('undoes', ''))
      else
      begin
        Rows := Row.Arrays['answers'];
        for Index := 0 to Rows.Count - 1 do
        begin
          Answer.ScanId := Rows.Objects[Index].Strings['scanId'];
          Answer.Outcome := OutcomeOf(Rows.Objects[Index].Strings['outcome']);
          Settle(Answer);
        end;
      end;
    except
      // A line that nobody can read must not keep the others from being sent. The window says how many there are.
      on E: Exception do
        Inc(FLostLines);
    end;
  finally
    Json.Free;
  end;
end;

procedure TScanQueue.Append(const Line: string);
var
  Before: Int64;
  Bytes: string;
begin
  Before := FFile.Size;
  Bytes := Line + #10;
  try
    FFile.Position := Before;
    FFile.WriteBuffer(Bytes[1], Length(Bytes));
    if not FileFlush(FFile.Handle) then
      raise EWriteError.Create('The scan did not reach the disk.');
  except
    // Half a line, as on a full disk, would spoil the next one, and a whole one would be a scan that nobody was told
    // of. The first error is the one to report, whatever comes of cutting it off.
    try
      FFile.Size := Before;
    except
      on EInOutError do ;
    end;
    raise;
  end;
end;

procedure TScanQueue.Keep(const Scan: TScan; const Undoes: string);
var
  Undone: Integer;
begin
  if FCount = Length(FScans) then
    SetLength(FScans, 2 * FCount + 64);
  FScans[FCount] := Default(TQueuedScan);
  FScans[FCount].Scan := Scan;
  FScans[FCount].Undoes := Undoes;
  Inc(FCount);
  if Undoes <> '' then
  begin
    Undone := IndexOf(Undoes, 0);
    if Undone >= 0 then
      FScans[Undone].IsUndone := True;
  end;
end;

procedure TScanQueue.Settle(const Answer: TScanAnswer);
var
  Index: Integer;
begin
  Index := IndexOf(Answer.ScanId, FFirstWaiting);
  if Index < 0 then
    Exit;
  FScans[Index].Outcome := Answer.Outcome;
  if Answer.Outcome = soStored then
    FScans[Index].Fate := sfStored
  else
    FScans[Index].Fate := sfRefused;
  while (FFirstWaiting < FCount) and (FScans[FFirstWaiting].Fate <> sfWaiting) do
    Inc(FFirstWaiting);
end;

function TScanQueue.IndexOf(const ScanId: string; From: Integer): Integer;
var
  Index: Integer;
begin
  for Index := From to FCount - 1 do
    if FScans[Index].Scan.Id = ScanId then
      Exit(Index);
  Result := -1;
end;

function TScanQueue.RecountOf(const Item: TItem): Integer;
var
  Recount: TRecount;
begin
  Result := 0;
  for Recount in FRecounts do
    if SameItem(Recount.Item, Item) then
      Result := Max(Result, Recount.RecountNo);
end;

function TScanQueue.CountOf(Fate: TScanFate): Integer;
var
  Index: Integer;
begin
  Result := 0;
  FLock.Enter;
  try
    for Index := 0 to FCount - 1 do
      if FScans[Index].Fate = Fate then
        Inc(Result);
  finally
    FLock.Leave;
  end;
end;

procedure TScanQueue.Add(var Scan: TScan);
var
  Row: TJSONObject;
begin
  FLock.Enter;
  try
    Scan.News := FNews;
    Row := TJSONObject.Create(['scan', ScanToJson(Scan)]);
    try
      Append(Row.AsJSON);
    finally
      Row.Free;
    end;
    Keep(Scan, '');
  finally
    FLock.Leave;
  end;
end;

function TScanQueue.TakeBack(const Id: string; Moment: TDateTime; out Scan: TScan): Boolean;
var
  Index: Integer;
  Row: TJSONObject;
begin
  Result := False;
  Scan := Default(TScan);
  FLock.Enter;
  try
    Index := FCount - 1;
    while (Index >= 0) and ((FScans[Index].Undoes <> '') or FScans[Index].IsUndone
      or (FScans[Index].Fate = sfRefused) or (FScans[Index].Scan.Quantity = 0)) do
      Dec(Index);
    if Index < 0 then
      Exit;
    // The news stay those of the scan that is taken back. Whatever sets that one aside sets this one aside as well.
    Scan := FScans[Index].Scan;
    Scan.Id := Id;
    Scan.ScannedAt := Moment;
    Scan.Quantity := -Scan.Quantity;
    Row := TJSONObject.Create(['scan', ScanToJson(Scan), 'undoes', FScans[Index].Scan.Id]);
    try
      Append(Row.AsJSON);
    finally
      Row.Free;
    end;
    Keep(Scan, FScans[Index].Scan.Id);
    Result := True;
  finally
    FLock.Leave;
  end;
end;

function TScanQueue.Waiting(Limit: Integer): TScans;
var
  Index, Taken: Integer;
begin
  Result := nil;
  FLock.Enter;
  try
    SetLength(Result, Min(Limit, FCount - FFirstWaiting));
    Taken := 0;
    Index := FFirstWaiting;
    while (Index < FCount) and (Taken < Limit) do
    begin
      if FScans[Index].Fate = sfWaiting then
      begin
        Result[Taken] := FScans[Index].Scan;
        Inc(Taken);
      end;
      Inc(Index);
    end;
    SetLength(Result, Taken);
  finally
    FLock.Leave;
  end;
end;

procedure TScanQueue.TakeAnswers(const Answers: TScanAnswers);
var
  Rows: TJSONArray;
  Row: TJSONObject;
  Answer: TScanAnswer;
begin
  Rows := TJSONArray.Create;
  Row := TJSONObject.Create(['answers', Rows]);
  try
    for Answer in Answers do
      Rows.Add(TJSONObject.Create(['scanId', Answer.ScanId, 'outcome', OutcomeNames[Answer.Outcome]]));
    FLock.Enter;
    try
      Append(Row.AsJSON);
      for Answer in Answers do
        Settle(Answer);
    finally
      FLock.Leave;
    end;
  finally
    Row.Free;
  end;
end;

procedure TScanQueue.TakeNews(const News: TNews; const Recounts: TRecounts);
begin
  FLock.Enter;
  try
    FNews := News;
    FRecounts := Copy(Recounts);
  finally
    FLock.Leave;
  end;
end;

function TScanQueue.News: TNews;
begin
  FLock.Enter;
  try
    Result := FNews;
  finally
    FLock.Leave;
  end;
end;

function TScanQueue.Found(const Item: TItem): Integer;
var
  Index, Recount: Integer;
begin
  Result := 0;
  FLock.Enter;
  try
    Recount := RecountOf(Item);
    for Index := 0 to FCount - 1 do
      with FScans[Index] do
        if (Scan.ItemNo = Item.ItemNo) and (Scan.VariantCode = Item.VariantCode) and (Fate <> sfRefused)
          and (Scan.News.RecountNo >= Recount) then
          Inc(Result, Scan.Quantity);
  finally
    FLock.Leave;
  end;
end;

function TScanQueue.Newest(Limit: Integer): TQueuedScans;
var
  Index: Integer;
begin
  Result := nil;
  FLock.Enter;
  try
    SetLength(Result, Min(Limit, FCount));
    for Index := 0 to High(Result) do
      Result[Index] := FScans[FCount - 1 - Index];
  finally
    FLock.Leave;
  end;
end;

function TScanQueue.Recounts: TRecounts;
begin
  FLock.Enter;
  try
    Result := Copy(FRecounts);
  finally
    FLock.Leave;
  end;
end;

function TScanQueue.WaitingCount: Integer;
begin
  Result := CountOf(sfWaiting);
end;

function TScanQueue.RefusedCount: Integer;
begin
  Result := CountOf(sfRefused);
end;

end.
