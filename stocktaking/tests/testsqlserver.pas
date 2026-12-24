{ The calls to a real SQL Server. tests/test_stocktaking_app.py fills a company, says where the server is, and runs
  these; by themselves they are left out. }
unit TestSqlServer;

{$mode objfpc}{$H+}

interface

uses
  fpcunit, Counts, SqlServer;

type
  TSqlServerTests = class(TTestCase)
  private
    function Connect(const Login: string): ICountServer;
    function Address(const Login: string): TServerAddress;
  published
    procedure ItemsComeWithTheirCodesAndNames;
    procedure ACountFromItsStartToTheJournal;
    procedure ScansSentAgainAreStoredOnce;
    procedure ACounterMayNotSupervise;
    procedure AWrongPasswordIsNotALostConnection;
    procedure NoServerIsALostConnection;
    procedure TheServersOwnWordsAreFound;
  end;

implementation

uses
  SysUtils, DateUtils, testregistry, TestItems;

const
  Port = 'STOCKTAKING_TEST_PORT';

function TSqlServerTests.Address(const Login: string): TServerAddress;
begin
  Result.Host := '127.0.0.1';
  Result.Port := StrToInt(GetEnvironmentVariable(Port));
  Result.Database := GetEnvironmentVariable('STOCKTAKING_TEST_DATABASE');
  Result.Login := Login;
  Result.Password := GetEnvironmentVariable(UpperCase(Login) + '_PASSWORD');
end;

function TSqlServerTests.Connect(const Login: string): ICountServer;
begin
  Result := TSqlServer.Create(Address(Login));
end;

function MakeScan(Number, Quantity: Integer; const ItemNo: string; const News: TNews): TScan;
begin
  Result.Id := Format('6f1c0000-0000-4000-8000-%.12d', [Number]);
  Result.ItemNo := ItemNo;
  Result.VariantCode := '';
  Result.Quantity := Quantity;
  Result.Shelf := 'Стелаж "3"';
  Result.CountedBy := 'Олена Д''яченко';
  Result.ScannedAt := LocalTimeToUniversal(Now);
  Result.News := News;
end;

procedure TSqlServerTests.ItemsComeWithTheirCodesAndNames;
var
  Items: TBarCodedItems;
begin
  Items := Connect('nav_counter').Items;
  AssertEquals(3, Length(Items));
  AssertEquals('100001', Items[0].Item.ItemNo);
  AssertEquals('Іграшки 100001', Items[0].Item.Description);
  AssertEquals('2000001000014', Items[0].BarCode);
  AssertEquals('', Items[2].BarCode);
end;

procedure TSqlServerTests.ACountFromItsStartToTheJournal;
var
  Server: ICountServer;
  Id: Integer;
  Count: TStockCount;
  News: TNews;
  Answers: TScanAnswers;
  Lines: TDifferences;
  Journal: TJournalLines;
begin
  Server := Connect('nav_supervisor');
  AssertTrue('may supervise', Server.MaySupervise);
  AssertEquals('S001', Server.Locations[1].Code);
  Id := Server.StartCount('S001', 'Ірина');
  try
    Count := Server.OpenCounts[0];
    AssertEquals(Id, Count.Id);
    AssertEquals('Ірина', Count.StartedBy);
    AssertTrue('started now, in UTC', Abs(SecondsBetween(LocalTimeToUniversal(Now), Count.StartedAt)) < 60);
    AssertEquals(Id, Server.Locations[1].OpenCountId);

    News := Server.State(Id).News;
    AssertTrue('the ledger has entries', News.LedgerEntryNo > 0);
    Answers := Server.RecordScans(Id, [MakeScan(1, 7, '100001', News), MakeScan(2, 1, 'NO SUCH', News)]);
    AssertEquals('6f1c0000-0000-4000-8000-000000000001', Answers[0].ScanId);
    AssertTrue('stored', Answers[0].Outcome = soStored);
    AssertTrue('unknown item', Answers[1].Outcome = soUnknownItem);

    Lines := Server.Differences(Id);
    AssertEquals('one is short and one is not counted', 2, Length(Lines));
    AssertEquals(-3, Lines[0].DifferenceQty, 0.0001);
    AssertEquals(-37.5, Lines[0].DifferenceCost, 0.0001);
    AssertEquals('Іграшки 100001', Lines[0].Item.Description);
    AssertTrue('not counted', Lines[1].State = lsNotCounted);

    Server.RecountItem(Id, MakeItem('100001', ''), 'Ірина');
    News := Server.State(Id).News;
    AssertEquals(News.RecountNo, Server.Recounts(Id)[0].RecountNo);
    AssertTrue('waits', Server.Recounts(Id)[0].IsWaiting);
    Server.RecordScans(Id, [MakeScan(3, 8, '100001', News)]);
    AssertFalse('counted again', Server.Recounts(Id)[0].IsWaiting);

    try
      Server.CloseCount(Id, 'Ірина', False);
      Fail('closed with an item that nobody has counted');
    except
      on E: EServerRefused do
      begin
        AssertEquals(SomeNotCounted, E.Code);
        AssertTrue(E.Message, Pos('Items in the books that nobody has scanned: 1', E.Message) = 1);
      end;
    end;
    Server.CloseCount(Id, 'Ірина', True);
    AssertFalse('closed', Server.State(Id).IsOpen);

    Journal := Server.JournalLines(Id);
    AssertEquals(2, Length(Journal));
    AssertEquals('100001', Journal[0].ItemNo);
    AssertEquals(2, Journal[0].Quantity, 0.0001);
    AssertEquals(12.5, Journal[0].UnitCost, 0.0001);
    AssertEquals('today', 0, DaysBetween(Trunc(LocalTimeToUniversal(Now)), Journal[0].PostingDate));
  except
    Server.CancelCount(Id, 'Ірина');
    raise;
  end;
end;

procedure TSqlServerTests.ScansSentAgainAreStoredOnce;
var
  Server: ICountServer;
  Id, Index: Integer;
  Scans: TScans;
  Answer: TScanAnswer;
begin
  Server := Connect('nav_supervisor');
  Id := Server.StartCount('S002', 'Ірина');
  try
    SetLength(Scans, 200);
    for Index := 0 to High(Scans) do
      Scans[Index] := MakeScan(1000 + Index, 1, '100001', Server.State(Id).News);
    for Index := 1 to 2 do
      for Answer in Server.RecordScans(Id, Scans) do
        AssertTrue(Answer.ScanId, Answer.Outcome = soStored);
    AssertEquals(200, Server.Differences(Id)[0].CountedQty);
  finally
    Server.CancelCount(Id, 'Ірина');
  end;
end;

procedure TSqlServerTests.ACounterMayNotSupervise;
var
  Server: ICountServer;
begin
  Server := Connect('nav_counter');
  AssertFalse(Server.MaySupervise);
  try
    Server.StartCount('S002', 'Олена');
    Fail('a counter started a count');
  except
    on E: EServerRefused do
      AssertTrue(E.Message, Pos('permission was denied', E.Message) > 0);
  end;
end;

procedure TSqlServerTests.AWrongPasswordIsNotALostConnection;
var
  Wrong: TServerAddress;
  Server: ICountServer;
begin
  Wrong := Address('nav_counter');
  Wrong.Password := 'Wrong-pass;word}1';
  Server := TSqlServer.Create(Wrong);
  try
    Server.OpenCounts;
    Fail('let in with a wrong password');
  except
    on E: ELoginRefused do
      AssertEquals('the password is not in the message', 0, Pos('Wrong-pass', E.Message));
  end;
end;

procedure TSqlServerTests.NoServerIsALostConnection;
var
  Nowhere: TServerAddress;
  Server: ICountServer;
begin
  Nowhere := Address('nav_counter');
  Nowhere.Port := 1;
  Server := TSqlServer.Create(Nowhere);
  try
    Server.OpenCounts;
    Fail('there is a server on port 1');
  except
    on E: ENoConnection do
      AssertEquals('the password is not in the message', 0, Pos(Nowhere.Password, E.Message));
  end;
end;

procedure TSqlServerTests.TheServersOwnWordsAreFound;
begin
  AssertEquals('There is no such open count.', ServerText('Could not execute statement. ODBC error details:'
    + ' LastReturnCode: SQL_ERROR; Record 1: SqlState: 42000; NativeError: 57003;'
    + ' Message: [FreeTDS][SQL Server]There is no such open count.;'));
  AssertEquals('First; and more',
    ServerText('x Message: [FreeTDS]First; and more; Record 2: SqlState: 42000; Message: Second;'));
  AssertEquals('Something else', ServerText('Something else'));
end;

initialization
  if GetEnvironmentVariable(Port) <> '' then
    RegisterTest(TSqlServerTests);
end.
