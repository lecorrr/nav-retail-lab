{ Where the shelves and the books differ. For the supervisor: look, send items back, and end the count. }
unit DifferencesWindow;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Forms, Controls, StdCtrls, ExtCtrls, Grids, Dialogs, Counts, Totals;

type
  TDifferencesWindow = class(TForm)
    ButtonPanel: TPanel;
    CancelCountButton: TButton;
    CloseCountButton: TButton;
    LinesGrid: TStringGrid;
    RecountButton: TButton;
    RefreshButton: TButton;
    SaveButton: TButton;
    SaveDialog: TSaveDialog;
    SummaryLabel: TLabel;
    procedure CancelCountButtonClick(Sender: TObject);
    procedure CloseCountButtonClick(Sender: TObject);
    procedure FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure RecountButtonClick(Sender: TObject);
    procedure RefreshButtonClick(Sender: TObject);
    procedure SaveButtonClick(Sender: TObject);
  private
    FCount: TStockCount;
    FPerson: string;
    FServer: ICountServer;
    FLines: TDifferences;
    FTotals: TTotals;
    procedure ShowLines;
    procedure CloseCount(NotCountedIsZero: Boolean);
    procedure EndCount(MaySave: Boolean);
    { Takes a step and tells the supervisor when the server says no or is not there. }
    procedure Attempt(Step: TThreadMethod);
    procedure ReadLines;
    procedure Recount;
    procedure TryToClose;
    procedure Cancel;
    procedure Save;
  public
    procedure Open(const Count: TStockCount; const Person: string; const Server: ICountServer);
  end;

implementation

uses
  LCLType, JournalFile, Questions, Texts;

{$R *.lfm}

function Quantity(Value: Double): string;
begin
  Result := FormatFloat('0.#####', Value);
end;

function Money(Value: Currency): string;
begin
  Result := FormatFloat('#,##0.00', Value);
end;

{ The line under the title: what is missing, what is too much, and what nobody has counted yet. }
function Summary(const Lines: TDifferences; const Sum: TTotals): string;
begin
  if Lines = nil then
    Exit(SNoDifferences);
  Result := Format(SSummary, [Quantity(Sum.MissingQty), Money(Sum.MissingCost), Quantity(Sum.SurplusQty),
    Money(Sum.SurplusCost), Sum.NotCounted, Money(Sum.NotCountedCost)]);
end;

procedure TDifferencesWindow.Open(const Count: TStockCount; const Person: string; const Server: ICountServer);
begin
  FCount := Count;
  FPerson := Person;
  FServer := Server;
  Attempt(@ReadLines);
end;

procedure TDifferencesWindow.Attempt(Step: TThreadMethod);
begin
  Screen.BeginWaitCursor;
  try
    try
      Step();
    finally
      Screen.EndWaitCursor;
    end;
  except
    on ENoConnection do
      Inform(SNoServerNow);
    on E: EServerRefused do
      Inform(Format(SServerSaid, [E.Message]));
  end;
end;

procedure TDifferencesWindow.ReadLines;
begin
  FLines := FServer.Differences(FCount.Id);
  FTotals := AddUp(FLines);
  ShowLines;
end;

procedure TDifferencesWindow.ShowLines;
var
  Row: Integer;
begin
  SummaryLabel.Caption := Summary(FLines, FTotals);
  LinesGrid.BeginUpdate;
  try
    LinesGrid.RowCount := Length(FLines) + 1;
    for Row := 1 to Length(FLines) do
      with FLines[Row - 1] do
      begin
        LinesGrid.Cells[0, Row] := Trim(Item.ItemNo + ' ' + Item.VariantCode);
        LinesGrid.Cells[1, Row] := Item.Description;
        LinesGrid.Cells[2, Row] := Quantity(BookQty);
        if State = lsNotCounted then
        begin
          LinesGrid.Cells[3, Row] := '';
          LinesGrid.Cells[4, Row] := '';
          LinesGrid.Cells[5, Row] := '';
        end
        else
        begin
          LinesGrid.Cells[3, Row] := IntToStr(CountedQty);
          LinesGrid.Cells[4, Row] := Quantity(DifferenceQty);
          LinesGrid.Cells[5, Row] := Money(DifferenceCost);
        end;
        case State of
          lsCounted: LinesGrid.Cells[6, Row] := '';
          lsNotCounted: LinesGrid.Cells[6, Row] := SNotCounted;
          lsMoved: LinesGrid.Cells[6, Row] := SMoved;
        end;
      end;
  finally
    LinesGrid.EndUpdate;
  end;
  RecountButton.Enabled := (FLines <> nil) and CloseCountButton.Enabled;
end;

procedure TDifferencesWindow.Recount;
var
  Index: Integer;
begin
  Index := LinesGrid.Row - 1;
  if (Index < 0) or (Index > High(FLines)) then
    Exit;
  FServer.RecountItem(FCount.Id, FLines[Index].Item, FPerson);
  ReadLines;
end;

procedure TDifferencesWindow.TryToClose;
begin
  if Confirmed(SConfirmClose, SDoClose) then
    CloseCount(False);
end;

{ The server has the last word. It says no when items have not been counted or have moved, and the list is read again,
  because it may be older than that. }
procedure TDifferencesWindow.CloseCount(NotCountedIsZero: Boolean);
var
  Line: TDifference;
  Moved: string;
begin
  try
    FServer.CloseCount(FCount.Id, FPerson, NotCountedIsZero);
  except
    on E: EServerRefused do
    begin
      ReadLines;
      case E.Code of
        SomeNotCounted:
          if Confirmed(Format(SConfirmZero, [FTotals.NotCounted, Money(FTotals.NotCountedCost)]), SDoTakeForZero) then
            CloseCount(True);
        GoodsMoved:
          begin
            Moved := '';
            for Line in FLines do
              if Line.State = lsMoved then
                Moved := Moved + Line.Item.ItemNo + ' ';
            Inform(Format(SMovedStops, [Trim(Moved)]));
          end;
      else
        raise;
      end;
      Exit;
    end;
  end;
  EndCount(True);
end;

procedure TDifferencesWindow.Cancel;
begin
  if not Confirmed(SConfirmCancel, SDoCancel) then
    Exit;
  FServer.CancelCount(FCount.Id, FPerson);
  EndCount(False);
end;

procedure TDifferencesWindow.EndCount(MaySave: Boolean);
begin
  CloseCountButton.Enabled := False;
  CancelCountButton.Enabled := False;
  SaveButton.Enabled := MaySave;
  ReadLines;
  if MaySave and (FLines <> nil) and Confirmed(SClosed, SDoSave) then
    Save;
end;

procedure TDifferencesWindow.Save;
var
  Lines: TJournalLines;
  Stream: TFileStream;
  Table: string;
begin
  Lines := FServer.JournalLines(FCount.Id);
  if Lines = nil then
    Exit;
  SaveDialog.FileName := Lines[0].DocumentNo + '.csv';
  if not SaveDialog.Execute then
    Exit;
  Table := JournalToText(Lines);
  Stream := TFileStream.Create(SaveDialog.FileName, fmCreate);
  try
    Stream.WriteBuffer(Table[1], Length(Table));
  finally
    Stream.Free;
  end;
  Inform(Format(SSaved, [SaveDialog.FileName]));
end;

procedure TDifferencesWindow.FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  case Key of
    VK_F5: Attempt(@ReadLines);
    VK_ESCAPE: Close;
  else
    Exit;
  end;
  Key := 0;
end;

procedure TDifferencesWindow.RefreshButtonClick(Sender: TObject);
begin
  Attempt(@ReadLines);
end;

procedure TDifferencesWindow.RecountButtonClick(Sender: TObject);
begin
  Attempt(@Recount);
end;

procedure TDifferencesWindow.CloseCountButtonClick(Sender: TObject);
begin
  Attempt(@TryToClose);
end;

procedure TDifferencesWindow.CancelCountButtonClick(Sender: TObject);
begin
  Attempt(@Cancel);
end;

procedure TDifferencesWindow.SaveButtonClick(Sender: TObject);
begin
  Attempt(@Save);
end;

end.
