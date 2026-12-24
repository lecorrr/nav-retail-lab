{ The procedures of the schema cnt, called over ODBC. This is the only unit that knows of a database. }
unit SqlServer;

{$mode objfpc}{$H+}

interface

uses
  sqldb, odbcconn, Counts;

type
  TServerAddress = record
    Host: string;
    Port: Integer;
    Database: string;
    Login: string;
    Password: string;
  end;

  { Connects with the first call, and again after the connection was lost. }
  TSqlServer = class(TInterfacedObject, ICountServer)
  private
    FAddress: TServerAddress;
    FConnection: TODBCConnection;
    FTransaction: TSQLTransaction;
    procedure Connect;
    procedure Disconnect;
    function IsAlive: Boolean;
    function Query(const Sql: string; const Values: array of const): TSQLQuery;
    { Calls a procedure and returns its rows. The caller frees them. }
    function Ask(const Sql: string; const Values: array of const): TSQLQuery;
    procedure Tell(const Sql: string; const Values: array of const);
    procedure RaiseAsOurs(E: EODBCException);
  public
    constructor Create(const Address: TServerAddress);
    destructor Destroy; override;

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
  end;

{ The server's own words in the message that the ODBC unit puts around them. }
function ServerText(const Message: string): string;

implementation

uses
  SysUtils, dynlibs, db, odbcsqldyn, ScanJson;

const
  // Seconds. A connection that has gone dead must not hold the program for minutes.
  Patience = 15;
  LoginFailed = 'NativeError: 18456;';
  NoSuchDatabase = 'NativeError: 4060;';
  NoSuchDriver = 'Can''t open lib';

function ServerText(const Message: string): string;
const
  Before = 'Message: ';
  After = '; Record 2:';
var
  Position: Integer;
begin
  Position := Pos(Before, Message);
  if Position = 0 then
    Exit(Message);
  Result := Copy(Message, Position + Length(Before), Length(Message));
  Position := Pos(After, Result);
  if Position > 0 then
    Result := Copy(Result, 1, Position - 1);
  // The names of the driver and of the server, as in [FreeTDS][SQL Server]There is no such open count.
  while (Result <> '') and (Result[1] = '[') and (Pos(']', Result) > 0) do
    Delete(Result, 1, Pos(']', Result));
  while (Result <> '') and (Result[Length(Result)] in [';', ' ']) do
    SetLength(Result, Length(Result) - 1);
end;

function TextOf(Rows: TSQLQuery; const Name: string): string;
begin
  Result := UTF8Encode(Rows.FieldByName(Name).AsWideString);
end;

function ItemOf(Rows: TSQLQuery): TItem;
begin
  Result.ItemNo := TextOf(Rows, 'ItemNo');
  Result.VariantCode := TextOf(Rows, 'VariantCode');
  Result.Description := TextOf(Rows, 'Description');
end;

constructor TSqlServer.Create(const Address: TServerAddress);
begin
  inherited Create;
  FAddress := Address;
end;

destructor TSqlServer.Destroy;
begin
  Disconnect;
  inherited Destroy;
end;

{ Without this the ODBC unit looks for the library under a name that comes with the development files only. }
procedure LoadOdbc;
begin
  {$IFDEF UNIX}
  if ODBCLibraryHandle <> NilHandle then
    Exit;
  try
    InitialiseODBC('libodbc.so.2');
  except
    on E: EInOutError do
      raise ENoDriver.Create('libodbc.so.2 is missing.');
  end;
  {$ENDIF}
end;

procedure TSqlServer.Connect;
begin
  if Assigned(FConnection) then
    if IsAlive then
      Exit
    else
      Disconnect;
  LoadOdbc;
  FConnection := TODBCConnection.Create(nil);
  FTransaction := TSQLTransaction.Create(nil);
  FConnection.Transaction := FTransaction;
  FConnection.Driver := 'FreeTDS';
  FConnection.UserName := FAddress.Login;
  // The ODBC unit puts such a password in braces, and leaves it to others that a closing one inside has to be doubled.
  FConnection.Password := StringReplace(FAddress.Password, '}', '}}', [rfReplaceAll]);
  FConnection.LoginPrompt := False;
  FConnection.Params.Add('Server=' + FAddress.Host);
  FConnection.Params.Add('Port=' + IntToStr(FAddress.Port));
  FConnection.Params.Add('Database=' + FAddress.Database);
  FConnection.Params.Add('ClientCharset=UTF-8');
  FConnection.Params.Add('Encryption=require');
  FConnection.Params.Add('APP=stocktaking');
  FConnection.Params.Add('Timeout=' + IntToStr(Patience));
  // Every procedure takes care of its own transaction.
  FConnection.Params.Add('AUTOCOMMIT=True');
  try
    FConnection.Open;
  except
    on E: EODBCException do
    begin
      Disconnect;
      // Never E.Message as it is: it has the whole connection string in it, with the password.
      if Pos(NoSuchDriver, E.Message) > 0 then
        raise ENoDriver.Create('The ODBC driver FreeTDS is missing.');
      if (Pos(LoginFailed, E.Message) > 0) or (Pos(NoSuchDatabase, E.Message) > 0) then
        raise ELoginRefused.Create(E.ErrorCode, 'The server refused the login.');
      raise ENoConnection.CreateFmt('No connection to %s:%d (%s).', [FAddress.Host, FAddress.Port, E.SQLState]);
    end;
  end;
end;

{ Asked before every call. A connection may have died since the last one, and a call that finds out by itself can only
  fail, because nobody knows how far it got. }
function TSqlServer.IsAlive: Boolean;
begin
  try
    FConnection.ExecuteDirect('SET NOCOUNT ON');
    Result := True;
  except
    on EDatabaseError do
      Result := False;
  end;
end;

procedure TSqlServer.Disconnect;
begin
  // Closing a dead connection raises an error of its own, and there is nothing left to save.
  try
    if Assigned(FConnection) then
      FConnection.Close(True);
  except
    on EDatabaseError do ;
  end;
  FreeAndNil(FTransaction);
  FreeAndNil(FConnection);
end;

{ SQL states of class 08 are about the connection, and those of class HYT about time that ran out. }
procedure TSqlServer.RaiseAsOurs(E: EODBCException);
begin
  if (Copy(E.SQLState, 1, 2) = '08') or (Copy(E.SQLState, 1, 3) = 'HYT') then
  begin
    Disconnect;
    raise ENoConnection.Create('The connection was lost.');
  end;
  raise EServerRefused.Create(E.ErrorCode, ServerText(E.Message));
end;

procedure SetText(Param: TParam; const Text: string);
const
  LongestNvarchar = 4000;
begin
  Param.AsWideString := UTF8Decode(Text);
  // Sent as an ordinary string, a longer one would arrive cut off, and nobody would say so.
  if Length(Param.AsWideString) > LongestNvarchar then
    Param.DataType := ftWideMemo;
end;

function TSqlServer.Query(const Sql: string; const Values: array of const): TSQLQuery;
var
  Index: Integer;
begin
  Connect;
  Result := TSQLQuery.Create(nil);
  try
    Result.Database := FConnection;
    Result.Transaction := FTransaction;
    Result.ReadOnly := True;
    Result.SQL.Text := Sql;
    for Index := 0 to High(Values) do
      case Values[Index].VType of
        vtInteger: Result.Params[Index].AsInteger := Values[Index].VInteger;
        vtBoolean: Result.Params[Index].AsBoolean := Values[Index].VBoolean;
        vtAnsiString: SetText(Result.Params[Index], AnsiString(Values[Index].VAnsiString));
      else
        raise EArgumentException.CreateFmt('Value %d of "%s" has a type that is not sent.', [Index, Sql]);
      end;
  except
    Result.Free;
    raise;
  end;
end;

function TSqlServer.Ask(const Sql: string; const Values: array of const): TSQLQuery;
begin
  Result := Query(Sql, Values);
  try
    Result.Open;
  except
    on E: EODBCException do
    begin
      Result.Free;
      RaiseAsOurs(E);
    end;
  end;
end;

procedure TSqlServer.Tell(const Sql: string; const Values: array of const);
var
  Command: TSQLQuery;
begin
  Command := Query(Sql, Values);
  try
    try
      Command.ExecSQL;
    finally
      Command.Free;
    end;
  except
    on E: EODBCException do
      RaiseAsOurs(E);
  end;
end;

function TSqlServer.MaySupervise: Boolean;
var
  Rows: TSQLQuery;
begin
  Rows := Ask('EXEC cnt.GetRights', []);
  try
    Result := Rows.FieldByName('MaySupervise').AsBoolean;
  finally
    Rows.Free;
  end;
end;

function TSqlServer.OpenCounts: TStockCounts;
var
  Rows: TSQLQuery;
  Count: TStockCount;
begin
  Result := nil;
  Rows := Ask('EXEC cnt.ListOpenCounts', []);
  try
    while not Rows.EOF do
    begin
      Count.Id := Rows.FieldByName('StockCountId').AsInteger;
      Count.LocationCode := TextOf(Rows, 'LocationCode');
      Count.LocationName := TextOf(Rows, 'LocationName');
      Count.StartedAt := Rows.FieldByName('StartedAt').AsDateTime;
      Count.StartedBy := TextOf(Rows, 'StartedBy');
      Insert(Count, Result, Length(Result));
      Rows.Next;
    end;
  finally
    Rows.Free;
  end;
end;

function TSqlServer.Items: TBarCodedItems;
var
  Rows: TSQLQuery;
  Used: Integer;
begin
  Result := nil;
  Used := 0;
  Rows := Ask('EXEC cnt.ListItems', []);
  try
    while not Rows.EOF do
    begin
      if Used = Length(Result) then
        SetLength(Result, 2 * Used + 256);
      Result[Used].Item := ItemOf(Rows);
      Result[Used].BarCode := TextOf(Rows, 'BarCode');
      Inc(Used);
      Rows.Next;
    end;
    SetLength(Result, Used);
  finally
    Rows.Free;
  end;
end;

function TSqlServer.State(CountId: Integer): TCountState;
var
  Rows: TSQLQuery;
begin
  Result := Default(TCountState);
  Rows := Ask('EXEC cnt.GetState @StockCountId = :CountId', [CountId]);
  try
    if Rows.EOF then
      Exit;
    Result.IsOpen := TextOf(Rows, 'Status') = 'Open';
    Result.News.LedgerEntryNo := Rows.FieldByName('LedgerEntryNo').AsInteger;
    Result.News.RecountNo := Rows.FieldByName('RecountNo').AsInteger;
  finally
    Rows.Free;
  end;
end;

function TSqlServer.Recounts(CountId: Integer): TRecounts;
var
  Rows: TSQLQuery;
  Recount: TRecount;
begin
  Result := nil;
  Rows := Ask('EXEC cnt.ListRecounts @StockCountId = :CountId', [CountId]);
  try
    while not Rows.EOF do
    begin
      Recount.Item := ItemOf(Rows);
      Recount.RecountNo := Rows.FieldByName('RecountNo').AsInteger;
      Recount.IsWaiting := Rows.FieldByName('IsWaiting').AsBoolean;
      Insert(Recount, Result, Length(Result));
      Rows.Next;
    end;
  finally
    Rows.Free;
  end;
end;

function TSqlServer.RecordScans(CountId: Integer; const Scans: TScans): TScanAnswers;
var
  Rows: TSQLQuery;
  Answer: TScanAnswer;
begin
  Result := nil;
  Rows := Ask('EXEC cnt.RecordScans @StockCountId = :CountId, @Scans = :Scans', [CountId, ScansToText(Scans)]);
  try
    while not Rows.EOF do
    begin
      Answer.ScanId := TextOf(Rows, 'ScanId');
      Answer.Outcome := OutcomeOf(TextOf(Rows, 'Outcome'));
      Insert(Answer, Result, Length(Result));
      Rows.Next;
    end;
  finally
    Rows.Free;
  end;
end;

function TSqlServer.Locations: TLocations;
var
  Rows: TSQLQuery;
  Location: TLocation;
begin
  Result := nil;
  Rows := Ask('EXEC cnt.ListLocations', []);
  try
    while not Rows.EOF do
    begin
      Location.Code := TextOf(Rows, 'LocationCode');
      Location.Name := TextOf(Rows, 'LocationName');
      Location.OpenCountId := Rows.FieldByName('OpenStockCountId').AsInteger;
      Insert(Location, Result, Length(Result));
      Rows.Next;
    end;
  finally
    Rows.Free;
  end;
end;

function TSqlServer.StartCount(const LocationCode, StartedBy: string): Integer;
var
  Rows: TSQLQuery;
begin
  Rows := Ask('EXEC cnt.StartCount @LocationCode = :LocationCode, @StartedBy = :StartedBy', [LocationCode, StartedBy]);
  try
    Result := Rows.FieldByName('StockCountId').AsInteger;
  finally
    Rows.Free;
  end;
end;

function TSqlServer.Differences(CountId: Integer): TDifferences;
var
  Rows: TSQLQuery;
  Line: TDifference;
begin
  Result := nil;
  Rows := Ask('EXEC cnt.ListDifferences @StockCountId = :CountId', [CountId]);
  try
    while not Rows.EOF do
    begin
      Line.Item := ItemOf(Rows);
      Line.BookQty := Rows.FieldByName('BookQty').AsFloat;
      Line.CountedQty := Rows.FieldByName('CountedQty').AsInteger;
      Line.DifferenceQty := Rows.FieldByName('DifferenceQty').AsFloat;
      Line.DifferenceCost := Rows.FieldByName('DifferenceCost').AsCurrency;
      Line.BookCost := Rows.FieldByName('BookCost').AsCurrency;
      Line.State := LineStateOf(TextOf(Rows, 'State'));
      Insert(Line, Result, Length(Result));
      Rows.Next;
    end;
  finally
    Rows.Free;
  end;
end;

procedure TSqlServer.RecountItem(CountId: Integer; const Item: TItem; const AskedBy: string);
begin
  Tell('EXEC cnt.RecountItem @StockCountId = :CountId, @ItemNo = :ItemNo, @VariantCode = :VariantCode, '
    + '@AskedBy = :AskedBy',
    [CountId, Item.ItemNo, Item.VariantCode, AskedBy]);
end;

procedure TSqlServer.CloseCount(CountId: Integer; const ClosedBy: string; NotCountedIsZero: Boolean);
begin
  Tell('EXEC cnt.CloseCount @StockCountId = :CountId, @ClosedBy = :ClosedBy, @NotCountedIsZero = :NotCountedIsZero',
    [CountId, ClosedBy, NotCountedIsZero]);
end;

procedure TSqlServer.CancelCount(CountId: Integer; const CancelledBy: string);
begin
  Tell('EXEC cnt.CancelCount @StockCountId = :CountId, @CancelledBy = :CancelledBy', [CountId, CancelledBy]);
end;

function TSqlServer.JournalLines(CountId: Integer): TJournalLines;
var
  Rows: TSQLQuery;
  Line: TJournalLine;
begin
  Result := nil;
  Rows := Ask('EXEC cnt.ListJournalLines @StockCountId = :CountId', [CountId]);
  try
    while not Rows.EOF do
    begin
      Line.PostingDate := Rows.FieldByName('PostingDate').AsDateTime;
      Line.DocumentNo := TextOf(Rows, 'DocumentNo');
      Line.ItemNo := TextOf(Rows, 'ItemNo');
      Line.VariantCode := TextOf(Rows, 'VariantCode');
      Line.LocationCode := TextOf(Rows, 'LocationCode');
      Line.EntryType := Rows.FieldByName('EntryType').AsInteger;
      Line.Quantity := Rows.FieldByName('Quantity').AsFloat;
      Line.QtyCalculated := Rows.FieldByName('QtyCalculated').AsFloat;
      Line.QtyPhysInventory := Rows.FieldByName('QtyPhysInventory').AsFloat;
      Line.UnitCost := Rows.FieldByName('UnitCost').AsFloat;
      Insert(Line, Result, Length(Result));
      Rows.Next;
    end;
  finally
    Rows.Free;
  end;
end;

end.
