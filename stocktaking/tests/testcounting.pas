{ Counting, and the file behind it. }
unit TestCounting;

{$mode objfpc}{$H+}

interface

uses
  fpcunit, Counts, Catalogue, ScanQueue, Counting;

type
  { A person with a scanner, and a file. }
  TCountingTestCase = class(TTestCase)
  protected
    FileName: string;
    List: TCatalogue;
    Queue: TScanQueue;
    Session: TCounting;
    procedure SetUp; override;
    procedure TearDown; override;
    procedure Open; virtual;
    procedure Close; virtual;
    { As after the program was started again. }
    procedure Reopen;
    procedure AppendToFile(const Text: string);
    procedure ExpectRefusal(const Entry, MessagePart: string);
    function FirstItem: TItem;
  end;

  TCountingTests = class(TCountingTestCase)
  published
    procedure AScanCarriesWhoWhereAndWhen;
    procedure TheCountOfAnItemAddsUp;
    procedure WhatCannotBeCountedIsExplained;
    procedure NobodyTakesBackMoreThanTheyCounted;
    procedure TakingBackGoesFromTheLastScanToTheFirst;
    procedure ZeroSaysThatThereIsNone;
  end;

  TQueueTests = class(TCountingTestCase)
  published
    procedure ScansSurviveARestart;
    procedure AnswersSurviveARestart;
    procedure ALineCutShortByAPowerCutHurtsNoOther;
    procedure AnUnreadableLineHurtsNoOther;
    procedure TheSameFileCannotBeOpenedTwice;
    procedure WhatWasTakenBackStaysTakenBackAfterARestart;
    procedure WhatHasAnAnswerIsNotSentAgain;
    procedure AFullDiskIsNotTakenForSuccess;
  end;

implementation

uses
  Classes, SysUtils, DateUtils, Unix, testregistry, TestItems;

function MakeAnswer(const Scan: TScan; Outcome: TScanOutcome): TScanAnswer;
begin
  Result.ScanId := Scan.Id;
  Result.Outcome := Outcome;
end;

procedure TCountingTestCase.SetUp;
begin
  FileName := GetTempFileName('', 'count');
  Open;
end;

procedure TCountingTestCase.TearDown;
begin
  Close;
  DeleteFile(FileName);
end;

procedure TCountingTestCase.Open;
begin
  List := TCatalogue.Create(ThreeItems);
  Queue := TScanQueue.Create(FileName);
  Session := TCounting.Create(List, Queue, 'Олена');
end;

procedure TCountingTestCase.Close;
begin
  FreeAndNil(Session);
  FreeAndNil(Queue);
  FreeAndNil(List);
end;

procedure TCountingTestCase.Reopen;
begin
  Close;
  Open;
end;

procedure TCountingTestCase.AppendToFile(const Text: string);
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(FileName, fmOpenReadWrite);
  try
    Stream.Seek(0, soEnd);
    Stream.WriteBuffer(Text[1], Length(Text));
  finally
    Stream.Free;
  end;
end;

procedure TCountingTestCase.ExpectRefusal(const Entry, MessagePart: string);
begin
  try
    Session.Enter(Entry);
  except
    on E: EEntryRefused do
    begin
      AssertTrue(E.Message + ' for ' + Entry, Pos(MessagePart, E.Message) > 0);
      Exit;
    end;
  end;
  Fail(Entry + ' was counted');
end;

function TCountingTestCase.FirstItem: TItem;
begin
  Result := MakeItem('100001', '');
end;

{ TCountingTests }

procedure TCountingTests.AScanCarriesWhoWhereAndWhen;
var
  Scan: TScan;
begin
  Session.Shelf := 'Стелаж 3';
  Scan := Session.Enter('12*' + FirstCode);
  AssertEquals('100001', Scan.ItemNo);
  AssertEquals(12, Scan.Quantity);
  AssertEquals('Стелаж 3', Scan.Shelf);
  AssertEquals('Олена', Scan.CountedBy);
  AssertTrue('UTC', Abs(SecondsBetween(LocalTimeToUniversal(Now), Scan.ScannedAt)) <= 2);
  AssertEquals(36, Length(Scan.Id));
  AssertTrue('ids differ', Scan.Id <> Session.Enter(FirstCode).Id);
end;

procedure TCountingTests.TheCountOfAnItemAddsUp;
begin
  Session.Enter(FirstCode);
  Session.Enter('5*100001');
  Session.Enter(SecondCode);
  Session.Enter('-2*' + FirstCode);
  AssertEquals(4, Queue.Found(FirstItem));
end;

procedure TCountingTests.WhatCannotBeCountedIsExplained;
begin
  ExpectRefusal('4006381333931', 'Невідомий код 4006381333931');
  ExpectRefusal('2000001000015', 'з помилкою');
  ExpectRefusal('12*', 'потрібен код');
  ExpectRefusal('багато*100001', 'Неправильна кількість');
  AssertEquals(0, Queue.WaitingCount);
end;

procedure TCountingTests.NobodyTakesBackMoreThanTheyCounted;
begin
  Session.Enter('3*' + FirstCode);
  ExpectRefusal('-4*' + FirstCode, 'лише 3');
  Session.Enter('-3*' + FirstCode);
  AssertEquals(0, Queue.Found(FirstItem));
end;

procedure TCountingTests.TakingBackGoesFromTheLastScanToTheFirst;
var
  Scan: TScan;
begin
  Session.Enter('3*' + FirstCode);
  Session.Enter('0*100002');
  Session.Enter(SecondCode);
  Scan := Session.TakeBack;
  AssertEquals('100002 -1', Format('%s %d', [Scan.ItemNo, Scan.Quantity]));
  // Zero pieces cannot be taken back, so the next one is the scan before.
  Scan := Session.TakeBack;
  AssertEquals('100001 -3', Format('%s %d', [Scan.ItemNo, Scan.Quantity]));
  AssertEquals(0, Queue.Found(FirstItem));
  try
    Session.TakeBack;
    Fail('took back more than there was');
  except
    on E: EEntryRefused do
      AssertTrue(E.Message, Pos('Немає чого', E.Message) > 0);
  end;
end;

procedure TCountingTests.ZeroSaysThatThereIsNone;
begin
  AssertEquals(0, Session.Enter('0*100001').Quantity);
  AssertEquals(1, Queue.WaitingCount);
end;

{ TQueueTests }

procedure TQueueTests.ScansSurviveARestart;
var
  Before, After: TScan;
  News: TNews;
begin
  Session.Shelf := 'Стелаж "3"';
  News.LedgerEntryNo := 451233;
  News.RecountNo := 2;
  Queue.TakeNews(News, nil);
  Before := Session.Enter('7*' + FirstCode);
  Reopen;
  AssertEquals(1, Queue.WaitingCount);
  After := Queue.Waiting(10)[0];
  AssertEquals(Before.Id, After.Id);
  AssertEquals('Стелаж "3"', After.Shelf);
  AssertEquals('Олена', After.CountedBy);
  AssertTrue('time', Abs(MilliSecondsBetween(Before.ScannedAt, After.ScannedAt)) <= 1);
  AssertEquals(451233, After.News.LedgerEntryNo);
  AssertEquals(2, After.News.RecountNo);
  AssertEquals(7, Queue.Found(FirstItem));
end;

procedure TQueueTests.AnswersSurviveARestart;
begin
  Queue.TakeAnswers([MakeAnswer(Session.Enter(FirstCode), soStored),
    MakeAnswer(Session.Enter(SecondCode), soUnknownItem)]);
  Session.Enter(FirstCode);
  Reopen;
  AssertEquals(1, Queue.WaitingCount);
  AssertEquals(1, Queue.RefusedCount);
  AssertTrue('unknown item', Queue.Newest(10)[1].Outcome = soUnknownItem);
end;

procedure TQueueTests.ALineCutShortByAPowerCutHurtsNoOther;
begin
  Session.Enter(FirstCode);
  Close;
  AppendToFile('{ "scan" : { "scanId" : "6f1c');
  Open;
  AssertEquals(1, Queue.LostLines);
  AssertEquals(1, Queue.WaitingCount);
  Session.Enter(SecondCode);
  Reopen;
  AssertEquals(0, Queue.LostLines);
  AssertEquals(2, Queue.WaitingCount);
end;

procedure TQueueTests.AnUnreadableLineHurtsNoOther;
const
  Garbage: array[1..5] of string = ('', #0#0#0#0, '[]', '{"scan":{"scanId":1}}', '{"news":1}');
var
  Line: string;
begin
  Session.Enter(FirstCode);
  Close;
  for Line in Garbage do
    AppendToFile(Line + #10);
  Open;
  AssertEquals(5, Queue.LostLines);
  Session.Enter(SecondCode);
  Reopen;
  AssertEquals(2, Queue.WaitingCount);
end;

procedure TQueueTests.TheSameFileCannotBeOpenedTwice;
begin
  try
    TScanQueue.Create(FileName).Free;
  except
    on EQueueInUse do
      Exit;
  end;
  Fail('two windows write to one file');
end;

procedure TQueueTests.WhatWasTakenBackStaysTakenBackAfterARestart;
begin
  Session.Enter('3*' + FirstCode);
  Session.Enter(SecondCode);
  Session.TakeBack;
  Reopen;
  AssertEquals(-3, Session.TakeBack.Quantity);
end;

procedure TQueueTests.WhatHasAnAnswerIsNotSentAgain;
var
  First: TScan;
begin
  First := Session.Enter(FirstCode);
  Queue.TakeAnswers([MakeAnswer(Session.Enter(SecondCode), soStored)]);
  AssertEquals(1, Length(Queue.Waiting(10)));
  AssertEquals(First.Id, Queue.Waiting(10)[0].Id);
end;

procedure TQueueTests.AFullDiskIsNotTakenForSuccess;
var
  Full: TScanQueue;
  Counter: TCounting;
begin
  // Every write to /dev/full fails, as on a disk without space.
  if fpSystem('test -w /dev/full') <> 0 then
    Exit;
  Full := TScanQueue.Create('/dev/full');
  Counter := TCounting.Create(List, Full, 'Олена');
  try
    try
      Counter.Enter(FirstCode);
      Fail('a scan was taken that is nowhere');
    except
      on E: EStreamError do
        AssertEquals(0, Full.WaitingCount);
    end;
  finally
    Counter.Free;
    Full.Free;
  end;
end;

initialization
  RegisterTests([TCountingTests, TQueueTests]);
end.
