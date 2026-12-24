{ The exchange with a server that is not always there, step by step and in its thread. }
unit TestExchange;

{$mode objfpc}{$H+}

interface

uses
  Counts, Exchange, FakeServer, TestCounting;

type
  { Somebody who counts, and a server. }
  TExchangeTestCase = class(TCountingTestCase)
  protected
    Server: TFakeServer;
    ServerRef: ICountServer;  // keeps the server alive
    Link: TExchange;
    procedure SetUp; override;
    procedure TearDown; override;
    procedure Open; override;
    procedure Close; override;
  end;

  TExchangeTests = class(TExchangeTestCase)
  published
    procedure ScansReachTheServer;
    procedure ScansWaitForTheConnection;
    procedure ALostAnswerDoesNotCountAnythingTwice;
    procedure ManyScansGoInBatches;
    procedure ARefusedScanDoesNotStopTheOthers;
    procedure ARefusedScanIsNotTakenBack;
    procedure ScansCarryTheNewestNews;
    procedure ARecountSetsOlderScansAside;
    procedure ARecountBetweenTwoCallsIsNotMissed;
    procedure TakingBackAScanFromBeforeTheRecountChangesNothing;
    procedure TheEndOfTheCountIsNoticed;
    procedure TheEndOfTheCountBetweenTwoCallsIsNoticed;
    procedure PausesGrowUpToALimit;
  end;

  TThreadTests = class(TExchangeTestCase)
  private
    Rounds: Integer;
    procedure CountRound(Sender: TObject);
  published
    procedure TheThreadSendsByItself;
    procedure TheThreadEndsWithTheCount;
    procedure AnUnexpectedErrorDoesNotKillTheThread;
  end;

implementation

uses
  Classes, SysUtils, testregistry, TestItems;

procedure TExchangeTestCase.SetUp;
begin
  Server := TFakeServer.Create;
  ServerRef := Server;
  inherited SetUp;
end;

procedure TExchangeTestCase.TearDown;
begin
  inherited TearDown;
  ServerRef := nil;
end;

procedure TExchangeTestCase.Open;
begin
  inherited Open;
  Link := TExchange.Create(ServerRef, Queue, 1);
end;

procedure TExchangeTestCase.Close;
begin
  FreeAndNil(Link);
  inherited Close;
end;

{ TExchangeTests }

procedure TExchangeTests.ScansReachTheServer;
begin
  Session.Enter('3*' + FirstCode);
  Session.Enter(SecondCode);
  AssertTrue('not tried', Link.Link.State = lkNotTried);
  AssertFalse('nothing more to send', Link.Run);
  AssertTrue('online', Link.Link.State = lkOnline);
  AssertEquals(3, Server.Total('100001'));
  AssertEquals(1, Server.Total('100002'));
  AssertEquals(0, Queue.WaitingCount);
  Link.Run;
  AssertEquals(2, Server.Received);
end;

procedure TExchangeTests.ScansWaitForTheConnection;
begin
  Server.Failure := flUnreachable;
  Session.Enter(FirstCode);
  Link.Run;
  AssertTrue('offline', Link.Link.State = lkNoConnection);
  Session.Enter(FirstCode);
  AssertEquals(2, Queue.WaitingCount);
  Server.Failure := flNone;
  Link.Run;
  AssertEquals(2, Server.Total('100001'));
end;

procedure TExchangeTests.ALostAnswerDoesNotCountAnythingTwice;
begin
  Server.Failure := flAnswerLost;
  Session.Enter('3*' + FirstCode);
  Link.Run;
  Link.Run;
  AssertEquals(1, Queue.WaitingCount);
  Reopen;
  Server.Failure := flNone;
  Link.Run;
  AssertEquals(0, Queue.WaitingCount);
  AssertEquals(3, Server.Received);
  AssertEquals(3, Server.Total('100001'));
end;

procedure TExchangeTests.ManyScansGoInBatches;
var
  Index: Integer;
begin
  for Index := 1 to BatchSize + 5 do
    Session.Enter(FirstCode);
  AssertTrue('more to send', Link.Run);
  AssertEquals(BatchSize, Server.Received);
  AssertFalse('done', Link.Run);
  AssertEquals(BatchSize + 5, Server.Total('100001'));
end;

procedure TExchangeTests.ARefusedScanDoesNotStopTheOthers;
begin
  Server.RefusedItem := '100001';
  Session.Enter(FirstCode);
  Session.Enter(SecondCode);
  Link.Run;
  AssertEquals(1, Queue.RefusedCount);
  AssertEquals(0, Queue.WaitingCount);
  AssertEquals(1, Server.Total('100002'));
  AssertEquals('a refused scan is not counted', 0, Queue.Found(FirstItem));
  Link.Run;
  AssertEquals('and is not sent again', 2, Server.Received);
end;

procedure TExchangeTests.ARefusedScanIsNotTakenBack;
begin
  Server.RefusedItem := '100002';
  Session.Enter(FirstCode);
  Session.Enter(SecondCode);
  Link.Run;
  AssertEquals('100001', Session.TakeBack.ItemNo);
end;

procedure TExchangeTests.ScansCarryTheNewestNews;
begin
  Server.News.LedgerEntryNo := 500;
  Link.Run;
  Session.Enter(FirstCode);
  Server.News.LedgerEntryNo := 501;
  Server.Failure := flUnreachable;
  Link.Run;
  Session.Enter(FirstCode);
  Server.Failure := flNone;
  Link.Run;
  Session.Enter(FirstCode);
  Link.Run;
  // The second scan was made after the goods had moved, and nobody had told the program.
  AssertEquals(500, Server.Stored[0].News.LedgerEntryNo);
  AssertEquals(500, Server.Stored[1].News.LedgerEntryNo);
  AssertEquals(501, Server.Stored[2].News.LedgerEntryNo);
end;

procedure TExchangeTests.ARecountSetsOlderScansAside;
begin
  Session.Enter('3*' + FirstCode);
  Session.Enter(SecondCode);
  Link.Run;
  Server.RecountItem(1, FirstItem, 'Ірина');
  AssertEquals(3, Queue.Found(FirstItem));
  Link.Run;
  AssertEquals(0, Queue.Found(FirstItem));
  AssertEquals(1, Queue.Found(MakeItem('100002', '')));
  AssertTrue('shown', Queue.Recounts[0].IsWaiting);
  Session.Enter('5*' + FirstCode);
  AssertEquals(5, Queue.Found(FirstItem));
  AssertEquals(1, Queue.Waiting(1)[0].News.RecountNo);
end;

procedure TExchangeTests.ARecountBetweenTwoCallsIsNotMissed;
begin
  Server.RecountItem(1, MakeItem('100002', ''), 'Ірина');
  // The server names recount 1, and by the time the list is asked for there is a second one in it.
  Server.Failure := flRecountMeanwhile;
  Link.Run;
  AssertEquals(2, Length(Queue.Recounts));
  // The person has seen the item in the list, so this is the second count of it and not a part of the first.
  Session.Enter(FirstCode);
  AssertEquals(2, Queue.Waiting(1)[0].News.RecountNo);
end;

procedure TExchangeTests.TakingBackAScanFromBeforeTheRecountChangesNothing;
begin
  Session.Enter('3*' + FirstCode);
  Link.Run;
  Server.RecountItem(1, FirstItem, 'Ірина');
  Link.Run;
  AssertEquals('it is set aside like the scan itself', 0, Session.TakeBack.News.RecountNo);
  AssertEquals(0, Queue.Found(FirstItem));
end;

procedure TExchangeTests.TheEndOfTheCountIsNoticed;
begin
  Session.Enter(FirstCode);
  Server.IsOpen := False;
  Link.Run;
  AssertTrue('ended', Link.Link.State = lkCountEnded);
  AssertEquals('the scan is still in the file', 1, Queue.WaitingCount);
end;

procedure TExchangeTests.TheEndOfTheCountBetweenTwoCallsIsNoticed;
begin
  Session.Enter(FirstCode);
  Server.Failure := flClosedMeanwhile;
  Link.Run;
  AssertTrue('ended', Link.Link.State = lkCountEnded);
  AssertEquals('the scan is still in the file', 1, Queue.WaitingCount);
end;

procedure TExchangeTests.PausesGrowUpToALimit;
begin
  AssertEquals('all is well', 3000, PauseAfter(0));
  AssertEquals(2000, PauseAfter(1));
  AssertEquals(4000, PauseAfter(2));
  AssertEquals(16000, PauseAfter(4));
  AssertEquals(30000, PauseAfter(5));
  AssertEquals(30000, PauseAfter(1000));
end;

{ TThreadTests }

procedure TThreadTests.CountRound(Sender: TObject);
begin
  AssertTrue('called in the main thread', (Sender <> nil) and (GetCurrentThreadId = MainThreadID));
  Inc(Rounds);
end;

procedure TThreadTests.TheThreadSendsByItself;
var
  Thread: TExchangeThread;
  Deadline: QWord;
begin
  Rounds := 0;
  Thread := TExchangeThread.Create(TExchange.Create(ServerRef, Queue, 1), @CountRound);
  try
    Deadline := GetTickCount64 + 10000;
    while (Rounds = 0) and (GetTickCount64 < Deadline) do
      CheckSynchronize(10);
    AssertEquals(1, Rounds);
    // It would look again after three seconds. Woken, it looks at once.
    Session.Enter(FirstCode);
    Deadline := GetTickCount64 + 1000;
    Thread.Wake;
    while (Queue.WaitingCount > 0) and (GetTickCount64 < Deadline) do
      CheckSynchronize(10);
    AssertEquals(0, Queue.WaitingCount);
    AssertEquals(1, Server.Total('100001'));
  finally
    Thread.Stop;
    Thread.Free;
  end;
end;

procedure TThreadTests.TheThreadEndsWithTheCount;
var
  Thread: TExchangeThread;
  Deadline: QWord;
begin
  Rounds := 0;
  Server.IsOpen := False;
  Thread := TExchangeThread.Create(TExchange.Create(ServerRef, Queue, 1), @CountRound);
  try
    Deadline := GetTickCount64 + 10000;
    while not Thread.Finished and (GetTickCount64 < Deadline) do
      CheckSynchronize(10);
    AssertTrue('ended by itself', Thread.Finished);
    AssertTrue('and said why', Thread.Link.State = lkCountEnded);
  finally
    Thread.Stop;
    Thread.Free;
  end;
end;

procedure TThreadTests.AnUnexpectedErrorDoesNotKillTheThread;
var
  Thread: TExchangeThread;
  Deadline: QWord;
begin
  Rounds := 0;
  // A thread without a server is a mistake that no code expects.
  Thread := TExchangeThread.Create(TExchange.Create(nil, Queue, 1), @CountRound);
  try
    Deadline := GetTickCount64 + 10000;
    while (Rounds = 0) and (GetTickCount64 < Deadline) do
      CheckSynchronize(10);
    AssertTrue('the window hears of it', Thread.Link.State = lkProblem);
    AssertTrue(Thread.Link.Problem, Thread.Link.Problem <> '');
    Thread.Wake;
    while (Rounds = 1) and (GetTickCount64 < Deadline) do
      CheckSynchronize(10);
    AssertTrue('and it goes on', Rounds > 1);
  finally
    Thread.Stop;
    Thread.Free;
  end;
end;

initialization
  RegisterTests([TExchangeTests, TThreadTests]);
end.
