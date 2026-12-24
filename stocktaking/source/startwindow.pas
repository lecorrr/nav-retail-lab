{ The first window: signing in, and choosing the count to take part in. A supervisor can also start one. }
unit StartWindow;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Forms, Controls, StdCtrls, ExtCtrls, Counts, SqlServer;

type
  { Makes a connection. Every thread needs one of its own. }
  TConnectFunction = function(const Address: TServerAddress): ICountServer;

  TStartWindow = class(TForm)
    ChoicePage: TPanel;
    CountsLabel: TLabel;
    CountsList: TListBox;
    DatabaseEdit: TEdit;
    DatabaseLabel: TLabel;
    HostEdit: TEdit;
    HostLabel: TLabel;
    JoinButton: TButton;
    LoginEdit: TEdit;
    LoginLabel: TLabel;
    MessageLabel: TLabel;
    NameEdit: TEdit;
    NameLabel: TLabel;
    PasswordEdit: TEdit;
    PasswordLabel: TLabel;
    PlacesBox: TComboBox;
    PortEdit: TEdit;
    PortLabel: TLabel;
    SignInButton: TButton;
    SignInFields: TPanel;
    SignInPage: TPanel;
    StartCountButton: TButton;
    SupervisorPanel: TPanel;
    procedure CountsListKeyPress(Sender: TObject; var Key: char);
    procedure FormCloseQuery(Sender: TObject; var CanClose: Boolean);
    procedure FormCreate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
    procedure JoinButtonClick(Sender: TObject);
    procedure SignInButtonClick(Sender: TObject);
    procedure StartCountButtonClick(Sender: TObject);
  private
    FServer: ICountServer;
    FMaySupervise: Boolean;
    FCounts: TStockCounts;
    FPlaces: TLocations;
    FIsCounting: Boolean;
    function Address: TServerAddress;
    procedure ListCounts;
    procedure ListPlaces;
    procedure Open(const Count: TStockCount);
    procedure ReadSettings;
    procedure SaveSettings;
    procedure Say(const Words: string);
    procedure Explain(E: Exception);
  public
    { The program calls a real server. A test puts another one here. }
    Connect: TConnectFunction;
  end;

var
  MainStartWindow: TStartWindow;

implementation

uses
  DateUtils, IniFiles, CountWindow, ScanQueue, Texts;

{$R *.lfm}

function ConnectToSqlServer(const Address: TServerAddress): ICountServer;
begin
  Result := TSqlServer.Create(Address);
end;

{ Where this computer keeps its settings and its scans. Two people who share a computer can have a folder each. }
function Folder: string;
begin
  Result := Application.GetOptionValue('folder');
  if Result = '' then
    Result := GetAppConfigDir(False);
  Result := IncludeTrailingPathDelimiter(Result);
end;

function SettingsFile: string;
begin
  Result := Folder + 'settings.ini';
end;

procedure TStartWindow.FormCreate(Sender: TObject);
begin
  Connect := @ConnectToSqlServer;
  ReadSettings;
end;

procedure TStartWindow.FormDestroy(Sender: TObject);
begin
  FServer := nil;
end;

procedure TStartWindow.FormCloseQuery(Sender: TObject; var CanClose: Boolean);
begin
  CanClose := not FIsCounting;
end;

{ The command line goes before what was used last time: stocktaking --host=... --port=... --database=... --login=...
  --name=... --folder=... The password can come in the environment, where no list of processes shows it. }
procedure TStartWindow.ReadSettings;
var
  Settings: TIniFile;

  function Setting(const Name, Default: string): string;
  begin
    Result := Application.GetOptionValue(Name);
    if Result = '' then
      Result := Settings.ReadString('server', Name, Default);
  end;

begin
  Settings := TIniFile.Create(SettingsFile);
  try
    HostEdit.Text := Setting('host', '127.0.0.1');
    PortEdit.Text := Setting('port', '1433');
    DatabaseEdit.Text := Setting('database', '');
    LoginEdit.Text := Setting('login', '');
    NameEdit.Text := Setting('name', '');
  finally
    Settings.Free;
  end;
  PasswordEdit.Text := GetEnvironmentVariable('STOCKTAKING_PASSWORD');
end;

procedure TStartWindow.SaveSettings;
var
  Settings: TIniFile;
begin
  ForceDirectories(Folder);
  Settings := TIniFile.Create(SettingsFile);
  try
    Settings.WriteString('server', 'host', HostEdit.Text);
    Settings.WriteString('server', 'port', PortEdit.Text);
    Settings.WriteString('server', 'database', DatabaseEdit.Text);
    Settings.WriteString('server', 'login', LoginEdit.Text);
    Settings.WriteString('server', 'name', NameEdit.Text);
  finally
    Settings.Free;
  end;
end;

function TStartWindow.Address: TServerAddress;
begin
  Result.Host := Trim(HostEdit.Text);
  Result.Port := StrToIntDef(PortEdit.Text, 0);
  Result.Database := Trim(DatabaseEdit.Text);
  Result.Login := Trim(LoginEdit.Text);
  Result.Password := PasswordEdit.Text;
end;

procedure TStartWindow.Say(const Words: string);
begin
  MessageLabel.Caption := Words;
end;

procedure TStartWindow.Explain(E: Exception);
begin
  if E is ENoConnection then
    Say(Format(SNoServer, [HostEdit.Text]))
  else if E is ELoginRefused then
    Say(SLoginRefused)
  else if E is ENoDriver then
    Say(SNoDriver)
  else if E is EServerRefused then
    Say(Format(SServerSaid, [E.Message]))
  else if E is EQueueInUse then
    Say(SFileInUse)
  else
    Application.ShowException(E);
end;

procedure TStartWindow.SignInButtonClick(Sender: TObject);
begin
  Say('');
  if Trim(NameEdit.Text) = '' then
  begin
    Say(SNameNeeded);
    NameEdit.SetFocus;
    Exit;
  end;
  Screen.BeginWaitCursor;
  try
    try
      FServer := Connect(Address);
      FMaySupervise := FServer.MaySupervise;
      SaveSettings;
      ListCounts;
      ListPlaces;
      SignInPage.Hide;
      ChoicePage.Show;
      SignInButton.Default := False;
      CountsList.SetFocus;
    except
      on E: Exception do
      begin
        FServer := nil;
        Explain(E);
      end;
    end;
  finally
    Screen.EndWaitCursor;
  end;
end;

procedure TStartWindow.ListCounts;
var
  Count: TStockCount;
begin
  FCounts := FServer.OpenCounts;
  CountsList.Clear;
  for Count in FCounts do
    CountsList.Items.Add(Format(SOpenCount, [Count.LocationCode, Count.LocationName,
      FormatDateTime('dd.mm.yyyy hh:nn', UniversalTimeToLocal(Count.StartedAt)), Count.StartedBy]));
  JoinButton.Enabled := FCounts <> nil;
  if FCounts <> nil then
    CountsList.ItemIndex := 0
  else if not FMaySupervise then
    Say(SNothingOpen);
end;

procedure TStartWindow.ListPlaces;
var
  Place: TLocation;
begin
  SupervisorPanel.Visible := FMaySupervise;
  if not FMaySupervise then
    Exit;
  FPlaces := nil;
  PlacesBox.Clear;
  for Place in FServer.Locations do
    if Place.OpenCountId = 0 then
    begin
      Insert(Place, FPlaces, Length(FPlaces));
      PlacesBox.Items.Add(Place.Code + '  ' + Place.Name);
    end;
end;

procedure TStartWindow.CountsListKeyPress(Sender: TObject; var Key: char);
begin
  if Key = #13 then
  begin
    Key := #0;
    JoinButtonClick(Sender);
  end;
end;

procedure TStartWindow.JoinButtonClick(Sender: TObject);
begin
  Say('');
  if (CountsList.ItemIndex < 0) or (CountsList.ItemIndex > High(FCounts)) then
    Say(SChooseCount)
  else
    Open(FCounts[CountsList.ItemIndex]);
end;

procedure TStartWindow.StartCountButtonClick(Sender: TObject);
var
  Id: Integer;
  Count: TStockCount;
begin
  Say('');
  if PlacesBox.ItemIndex < 0 then
  begin
    Say(SChoosePlace);
    Exit;
  end;
  try
    Id := FServer.StartCount(FPlaces[PlacesBox.ItemIndex].Code, Trim(NameEdit.Text));
    ListCounts;
    ListPlaces;
    for Count in FCounts do
      if Count.Id = Id then
      begin
        Open(Count);
        Exit;
      end;
  except
    on E: Exception do
      Explain(E);
  end;
end;

procedure TStartWindow.Open(const Count: TStockCount);
var
  Window: TCountWindow;
begin
  Window := nil;
  try
    Screen.BeginWaitCursor;
    try
      Window := TCountWindow.Create(Self);
      Window.Open(Count, Trim(NameEdit.Text), FMaySupervise, Folder, FServer, Connect(Address));
    finally
      Screen.EndWaitCursor;
    end;
    FIsCounting := True;
    Hide;
    try
      Window.ShowModal;
    finally
      FIsCounting := False;
      Show;
    end;
    ListCounts;
    ListPlaces;
  except
    on E: Exception do
      Explain(E);
  end;
  Window.Free;
end;

end.
