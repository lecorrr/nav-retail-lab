{ Keeps queue and server in step: hears the news, sends what waits, and tries again when the connection is lost. }
unit Exchange;

{$mode objfpc}{$H+}

interface

uses
  Classes, SyncObjs, Counts, ScanQueue;

type
  TLinkState = (lkNotTried, lkOnline, lkNoConnection, lkCountEnded, lkProblem);

  TLink = record
    State: TLinkState;
    Problem: string;  // what the server said, for lkProblem
  end;

  { One round after the other, without a thread, so that a test can take the steps one by one. }
  TExchange = class
  private
    FServer: ICountServer;
    FQueue: TScanQueue;
    FCountId: Integer;
    FLink: TLink;
    procedure HearNews(News: TNews);
    function Send: Boolean;
    procedure SetLink(State: TLinkState; const Problem: string = '');
  public
    constructor Create(const AServer: ICountServer; AQueue: TScanQueue; ACountId: Integer);
    { True when there is more to send right away. }
    function Run: Boolean;
    property Link: TLink read FLink;
  end;

  { Runs an exchange in the background, every few seconds and whenever it is woken. }
  TExchangeThread = class(TThread)
  private
    FExchange: TExchange;
    FWake: TEvent;
    FLink: TLink;
    FOnRound: TNotifyEvent;
    procedure Tell;
  protected
    procedure Execute; override;
  public
    { The exchange becomes the thread's own. OnRound is called in the main thread after every round. }
    constructor Create(AExchange: TExchange; AOnRound: TNotifyEvent);
    destructor Destroy; override;
    procedure Wake;
    { Asks the thread to end and waits for it, as long as a call to the server may take. }
    procedure Stop;
    { For the main thread. }
    property Link: TLink read FLink;
  end;

const
  BatchSize = 200;

{ Milliseconds. Longer after each failure, so that fifty programs do not storm a server that has just come back. }
function PauseAfter(Failures: Integer): Cardinal;

implementation

uses
  Math, SysUtils;

const
  PauseOnline = 3000;  // milliseconds
  ShortestRetry = 2000;
  LongestRetry = 30000;

function PauseAfter(Failures: Integer): Cardinal;
begin
  if Failures = 0 then
    Exit(PauseOnline);
  Result := Min(LongestRetry, ShortestRetry shl Min(Failures - 1, 4));
end;

constructor TExchange.Create(const AServer: ICountServer; AQueue: TScanQueue; ACountId: Integer);
begin
  inherited Create;
  FServer := AServer;
  FQueue := AQueue;
  FCountId := ACountId;
end;

procedure TExchange.SetLink(State: TLinkState; const Problem: string);
begin
  FLink.State := State;
  FLink.Problem := Problem;
end;

{ From here on the scans say that this program knew. So first the items to count again, and the number after them. }
procedure TExchange.HearNews(News: TNews);
var
  Recounts: TRecounts;
  Recount: TRecount;
begin
  Recounts := nil;
  if News.RecountNo > 0 then
    Recounts := FServer.Recounts(FCountId);
  // Another item may have been sent back since the news were asked for. It is in the list already.
  for Recount in Recounts do
    News.RecountNo := Max(News.RecountNo, Recount.RecountNo);
  FQueue.TakeNews(News, Recounts);
end;

function TExchange.Send: Boolean;
var
  Scans: TScans;
begin
  Scans := FQueue.Waiting(BatchSize);
  if Scans = nil then
    Exit(False);
  FQueue.TakeAnswers(FServer.RecordScans(FCountId, Scans));
  Result := Length(Scans) = BatchSize;
end;

function TExchange.Run: Boolean;
var
  State: TCountState;
begin
  Result := False;
  try
    State := FServer.State(FCountId);
    if not State.IsOpen then
    begin
      SetLink(lkCountEnded);
      Exit;
    end;
    HearNews(State.News);
    Result := Send;
    SetLink(lkOnline);
  except
    on ENoConnection do
      SetLink(lkNoConnection);
    on E: EServerRefused do
      if E.Code = NoOpenCount then
        SetLink(lkCountEnded)
      else
        SetLink(lkProblem, E.Message);
  end;
end;

constructor TExchangeThread.Create(AExchange: TExchange; AOnRound: TNotifyEvent);
begin
  FExchange := AExchange;
  FOnRound := AOnRound;
  FWake := TEvent.Create(nil, False, False, '');
  inherited Create(False);
end;

destructor TExchangeThread.Destroy;
begin
  inherited Destroy;
  FWake.Free;
  FExchange.Free;
end;

procedure TExchangeThread.Wake;
begin
  FWake.SetEvent;
end;

procedure TExchangeThread.Stop;
begin
  Terminate;
  Wake;
  WaitFor;
end;

procedure TExchangeThread.Tell;
begin
  FLink := FExchange.Link;
  if Assigned(FOnRound) then
    FOnRound(Self);
end;

procedure TExchangeThread.Execute;
var
  Failures: Integer;
  MoreToSend: Boolean;
begin
  Failures := 0;
  repeat
    try
      MoreToSend := FExchange.Run;
    except
      // Nobody would notice a thread that has died. The window shows what happened, and the next round tries again.
      on E: Exception do
      begin
        MoreToSend := False;
        FExchange.SetLink(lkProblem, E.ClassName + ': ' + E.Message);
      end;
    end;
    Synchronize(@Tell);
    if Terminated or (FExchange.Link.State = lkCountEnded) then
      Break;
    if FExchange.Link.State = lkOnline then
      Failures := 0
    else
      Inc(Failures);
    if not MoreToSend then
      FWake.WaitFor(PauseAfter(Failures));
  until Terminated;
end;

end.
