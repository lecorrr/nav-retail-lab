{ The window in which people count. One field takes everything, because hands are busy with goods and a scanner. }
unit CountWindow;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Forms, Controls, Graphics, StdCtrls, ExtCtrls, Grids, Counts, Catalogue, ScanQueue, Counting,
  Exchange;

type
  TCountWindow = class(TForm)
    ButtonPanel: TPanel;
    DifferencesButton: TButton;
    FactsLabel: TLabel;
    HeadPanel: TPanel;
    HintLabel: TLabel;
    LeaveButton: TButton;
    LinkLabel: TLabel;
    LinkPanel: TPanel;
    PersonLabel: TLabel;
    PlaceLabel: TLabel;
    RecountLabel: TLabel;
    RecountPanel: TPanel;
    ResultLabel: TLabel;
    ResultPanel: TPanel;
    ScanEdit: TEdit;
    ScanLabel: TLabel;
    ScanPanel: TPanel;
    ScansGrid: TStringGrid;
    ShelfEdit: TEdit;
    ShelfFields: TPanel;
    ShelfLabel: TLabel;
    ShelfPanel: TPanel;
    TakeBackButton: TButton;
    TotalLabel: TLabel;
    procedure DifferencesButtonClick(Sender: TObject);
    procedure FormCloseQuery(Sender: TObject; var CanClose: Boolean);
    procedure FormDestroy(Sender: TObject);
    procedure FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure LeaveButtonClick(Sender: TObject);
    procedure ScanEditKeyPress(Sender: TObject; var Key: char);
    procedure ShelfEditChange(Sender: TObject);
    procedure ShelfEditKeyPress(Sender: TObject; var Key: char);
    procedure TakeBackButtonClick(Sender: TObject);
  private
    FCount: TStockCount;
    FPerson: string;
    FServer: ICountServer;  // for what the supervisor asks; the thread has a connection of its own
    FCatalogue: TCatalogue;
    FQueue: TScanQueue;
    FCounting: TCounting;
    FThread: TExchangeThread;
    procedure EnterScan;
    procedure RoundDone(Sender: TObject);
    procedure ShowScan(const Scan: TScan);
    procedure ShowRefusal(const Words: string);
    procedure ShowScans;
    procedure ShowRecounts;
    procedure ShowLink;
    procedure SetLink(Light: TColor; const Words: string);
  public
    { The scans are kept in Folder. Both servers are the same one, over two connections. Raises EQueueInUse when the
      count is open in another window that uses this folder. }
    procedure Open(const Count: TStockCount; const Person: string; MaySupervise: Boolean; const Folder: string;
      const Server, ServerOfThread: ICountServer);
  end;

implementation

uses
  DateUtils, LCLType, DifferencesWindow, Questions, Texts;

{$R *.lfm}

const
  RowsShown = 200;
  Green = TColor($C8E6C8);  // blue, green, red
  Red = TColor($C4C4F4);
  Yellow = TColor($A8F6FF);

{ The start is in the name, because a database that was created anew counts from 1 again. }
function QueueFile(const Count: TStockCount): string;
begin
  Result := Format('count-%d-%s.scans', [Count.Id, FormatDateTime('yyyymmdd"T"hhnnss', Count.StartedAt)]);
end;

procedure TCountWindow.Open(const Count: TStockCount; const Person: string; MaySupervise: Boolean; const Folder: string;
  const Server, ServerOfThread: ICountServer);
begin
  FCount := Count;
  FPerson := Person;
  FServer := Server;
  FQueue := TScanQueue.Create(Folder + QueueFile(Count));
  FCatalogue := TCatalogue.Create(Server.Items);
  FCounting := TCounting.Create(FCatalogue, FQueue, Person);

  PlaceLabel.Caption := Format(SCountTitle, [Count.LocationCode, Count.LocationName]);
  FactsLabel.Caption := Format(SCountFacts,
    [Count.Id, FormatDateTime('dd.mm.yyyy hh:nn', UniversalTimeToLocal(Count.StartedAt))]);
  PersonLabel.Caption := Format(SCountedBy, [Person]);
  DifferencesButton.Visible := MaySupervise;
  if FQueue.LostLines > 0 then
    ShowRefusal(Format(SLostLines, [FQueue.LostLines]));
  ShowScans;
  SetLink(Yellow, SConnecting);
  // Last, because from here on two threads are at work.
  FThread := TExchangeThread.Create(TExchange.Create(ServerOfThread, FQueue, Count.Id), @RoundDone);
end;

procedure TCountWindow.FormDestroy(Sender: TObject);
begin
  if Assigned(FThread) then
    FThread.Stop;
  FThread.Free;
  FCounting.Free;
  FCatalogue.Free;
  FQueue.Free;
end;

procedure TCountWindow.FormCloseQuery(Sender: TObject; var CanClose: Boolean);
begin
  CanClose := (FQueue.WaitingCount = 0) or (FThread.Link.State = lkCountEnded)
    or Confirmed(Format(SLeaveUnsent, [FQueue.WaitingCount]), SDoLeave);
end;

procedure TCountWindow.FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  case Key of
    VK_F8: TakeBackButtonClick(Sender);
    VK_F9:
      if DifferencesButton.Visible then
        DifferencesButtonClick(Sender);
  else
    Exit;
  end;
  Key := 0;
end;

{ A scanner types the code and presses Enter. }
procedure TCountWindow.ScanEditKeyPress(Sender: TObject; var Key: char);
begin
  if Key <> #13 then
    Exit;
  Key := #0;
  if Trim(ScanEdit.Text) <> '' then
    EnterScan;
end;

procedure TCountWindow.ShelfEditKeyPress(Sender: TObject; var Key: char);
begin
  if Key <> #13 then
    Exit;
  Key := #0;
  ScanEdit.SetFocus;
end;

procedure TCountWindow.ShelfEditChange(Sender: TObject);
begin
  FCounting.Shelf := Trim(ShelfEdit.Text);
end;

procedure TCountWindow.EnterScan;
begin
  try
    ShowScan(FCounting.Enter(ScanEdit.Text));
    ScanEdit.Clear;
  except
    on E: EEntryRefused do
      ShowRefusal(E.Message);
    on E: EStreamError do
      ShowRefusal(Format(SNotSaved, [E.Message]));
  end;
  // What was refused stays in the field to be looked at, and the next scan writes over it.
  ScanEdit.SelectAll;
end;

procedure TCountWindow.TakeBackButtonClick(Sender: TObject);
begin
  try
    ShowScan(FCounting.TakeBack);
  except
    on E: EEntryRefused do
      ShowRefusal(E.Message);
    on E: EStreamError do
      ShowRefusal(Format(SNotSaved, [E.Message]));
  end;
  ScanEdit.SetFocus;
end;

procedure TCountWindow.ShowScan(const Scan: TScan);
var
  Item: TItem;
begin
  Item.ItemNo := Scan.ItemNo;
  Item.VariantCode := Scan.VariantCode;
  ResultPanel.Color := Green;
  ResultLabel.Caption := Format('%d x %s', [Scan.Quantity, FCatalogue.Describe(Scan.ItemNo)]);
  if Scan.Quantity = 0 then
    TotalLabel.Caption := SNoneFound
  else
    TotalLabel.Caption := Format(SFound, [FQueue.Found(Item)]);
  ShowScans;
  ShowLink;
  FThread.Wake;
end;

procedure TCountWindow.ShowRefusal(const Words: string);
begin
  ResultPanel.Color := Red;
  ResultLabel.Caption := Words;
  TotalLabel.Caption := '';
  // People look at the shelf and not at the screen.
  Beep;
end;

procedure TCountWindow.ShowScans;
var
  Scans: TQueuedScans;
  Row: Integer;
begin
  Scans := FQueue.Newest(RowsShown);
  ScansGrid.BeginUpdate;
  try
    ScansGrid.RowCount := Length(Scans) + 1;
    for Row := 1 to Length(Scans) do
      with Scans[Row - 1] do
      begin
        ScansGrid.Cells[0, Row] := FormatDateTime('hh:nn:ss', UniversalTimeToLocal(Scan.ScannedAt));
        ScansGrid.Cells[1, Row] := Scan.ItemNo;
        ScansGrid.Cells[2, Row] := FCatalogue.Describe(Scan.ItemNo);
        ScansGrid.Cells[3, Row] := IntToStr(Scan.Quantity);
        ScansGrid.Cells[4, Row] := Scan.Shelf;
        case Fate of
          sfWaiting: ScansGrid.Cells[5, Row] := SWaiting;
          sfStored: ScansGrid.Cells[5, Row] := SStored;
          sfRefused:
            if Outcome = soUnknownItem then
              ScansGrid.Cells[5, Row] := SRefusedItem
            else
              ScansGrid.Cells[5, Row] := SRefused;
        end;
      end;
  finally
    ScansGrid.EndUpdate;
  end;
end;

procedure TCountWindow.ShowRecounts;
var
  Recount: TRecount;
  Names: string;
begin
  Names := '';
  for Recount in FQueue.Recounts do
    if Recount.IsWaiting then
    begin
      if Names <> '' then
        Names := Names + ', ';
      Names := Names + Recount.Item.ItemNo + ' ' + Recount.Item.Description;
    end;
  RecountLabel.Caption := Format(SCountAgain, [Names]);
  RecountPanel.Visible := Names <> '';
end;

procedure TCountWindow.SetLink(Light: TColor; const Words: string);
begin
  LinkPanel.Color := Light;
  LinkLabel.Caption := Words;
end;

procedure TCountWindow.ShowLink;
var
  Waiting, Refused: Integer;
begin
  Waiting := FQueue.WaitingCount;
  Refused := FQueue.RefusedCount;
  case FThread.Link.State of
    lkNotTried: SetLink(Yellow, SConnecting);
    lkNoConnection: SetLink(Yellow, Format(SOffline, [Waiting]));
    lkProblem: SetLink(Red, Format(SServerSaid, [FThread.Link.Problem]));
    lkCountEnded:
      if Waiting > 0 then
        SetLink(Red, Format(SCountEndedWithout, [Waiting]))
      else
        SetLink(Green, SCountEnded);
    lkOnline:
      if Refused > 0 then
        SetLink(Red, Format(SSomeRefused, [Refused]))
      else if Waiting > 0 then
        SetLink(Yellow, Format(SSending, [Waiting]))
      else
        SetLink(Green, SAllSent);
  end;
end;

procedure TCountWindow.RoundDone(Sender: TObject);
begin
  ShowScans;
  ShowRecounts;
  ShowLink;
  if FThread.Link.State <> lkCountEnded then
    Exit;
  ScanEdit.Enabled := False;
  TakeBackButton.Enabled := False;
end;

procedure TCountWindow.DifferencesButtonClick(Sender: TObject);
var
  Window: TDifferencesWindow;
begin
  Window := TDifferencesWindow.Create(Self);
  try
    Window.Open(FCount, FPerson, FServer);
    Window.ShowModal;
  finally
    Window.Free;
  end;
  // It may have ended the count, or sent items back.
  FThread.Wake;
end;

procedure TCountWindow.LeaveButtonClick(Sender: TObject);
begin
  Close;
end;

end.
