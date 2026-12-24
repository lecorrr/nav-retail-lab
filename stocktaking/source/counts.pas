{ What the parts of the program tell each other: items, scans, counts, and what a server of stock counts can do. }
unit Counts;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

type
  TItem = record
    ItemNo: string;
    VariantCode: string;
    Description: string;
  end;
  TItems = array of TItem;

  TBarCodedItem = record
    Item: TItem;
    BarCode: string;  // empty when the item has none; an item with two codes comes twice
  end;
  TBarCodedItems = array of TBarCodedItem;

  { What the server had said by a certain moment. Every scan carries it, because a scan can reach the server hours after
    it was made, and the goods may have moved in between. }
  TNews = record
    LedgerEntryNo: Integer;
    RecountNo: Integer;
  end;

  TScan = record
    Id: string;  // a GUID in lower case, without braces
    ItemNo: string;
    VariantCode: string;
    Quantity: Integer;  // below zero takes back, zero says that somebody looked and found none
    Shelf: string;
    CountedBy: string;
    ScannedAt: TDateTime;  // UTC
    News: TNews;
  end;
  TScans = array of TScan;

  { What became of a scan that reached the server. All but the first mean that it was refused. }
  TScanOutcome = (soStored, soIncomplete, soQuantity, soUnknownItem);

  TScanAnswer = record
    ScanId: string;
    Outcome: TScanOutcome;
  end;
  TScanAnswers = array of TScanAnswer;

  { An item that was sent back. Scans with an older news are left out of its count. }
  TRecount = record
    Item: TItem;
    RecountNo: Integer;
    IsWaiting: Boolean;  // nobody has counted it again yet
  end;
  TRecounts = array of TRecount;

  TStockCount = record
    Id: Integer;
    LocationCode: string;
    LocationName: string;
    StartedAt: TDateTime;  // UTC
    StartedBy: string;
  end;
  TStockCounts = array of TStockCount;

  TLocation = record
    Code: string;
    Name: string;
    OpenCountId: Integer;  // 0 when nobody is counting there
  end;
  TLocations = array of TLocation;

  TCountState = record
    IsOpen: Boolean;
    News: TNews;
  end;

  { Moved: the ledger has entries that are newer than the item's first scan, so it has to be counted again. }
  TLineState = (lsCounted, lsNotCounted, lsMoved);

  TDifference = record
    Item: TItem;
    BookQty: Double;
    CountedQty: Integer;
    DifferenceQty: Double;
    DifferenceCost: Currency;
    BookCost: Currency;
    State: TLineState;
  end;
  TDifferences = array of TDifference;

  TJournalLine = record
    PostingDate: TDateTime;
    DocumentNo: string;
    ItemNo: string;
    VariantCode: string;
    LocationCode: string;
    EntryType: Integer;
    Quantity: Double;
    QtyCalculated: Double;
    QtyPhysInventory: Double;
    UnitCost: Double;
  end;
  TJournalLines = array of TJournalLine;

  { The server cannot be reached. Trying again later may help. }
  ENoConnection = class(Exception);

  { The server was reached and said no. Trying again will not help. }
  EServerRefused = class(Exception)
  private
    FCode: Integer;
  public
    constructor Create(ACode: Integer; const AMessage: string);
    property Code: Integer read FCode;
  end;

  { The login or the password is wrong, or the login may not use the database. }
  ELoginRefused = class(EServerRefused);

  { This computer lacks what it takes to talk to a server. }
  ENoDriver = class(Exception);

  { Every method raises ENoConnection or EServerRefused, and the first call also ELoginRefused or ENoDriver. One object
    serves one thread. }
  ICountServer = interface
    ['{5E0B3A52-6F0E-4C55-9E2B-5C7C5B9E7A11}']
    { Whether this login may do what is for supervisors only. }
    function MaySupervise: Boolean;
    function OpenCounts: TStockCounts;
    function Items: TBarCodedItems;
    function State(CountId: Integer): TCountState;
    function Recounts(CountId: Integer): TRecounts;
    { Scans that were sent before are taken again and stored once. }
    function RecordScans(CountId: Integer; const Scans: TScans): TScanAnswers;

    { For supervisors only. }
    function Locations: TLocations;
    function StartCount(const LocationCode, StartedBy: string): Integer;
    function Differences(CountId: Integer): TDifferences;
    procedure RecountItem(CountId: Integer; const Item: TItem; const AskedBy: string);
    procedure CloseCount(CountId: Integer; const ClosedBy: string; NotCountedIsZero: Boolean);
    procedure CancelCount(CountId: Integer; const CancelledBy: string);
    function JournalLines(CountId: Integer): TJournalLines;
  end;

const
  { The numbers of errors that the program treats on its own. The others are shown as they come. }
  NoOpenCount = 57003;
  GoodsMoved = 57006;
  NegativeCount = 57007;
  SomeNotCounted = 57008;

  LargestQuantity = 9999;

  { As the server writes them. }
  OutcomeNames: array[TScanOutcome] of string = ('stored', 'incomplete', 'quantity', 'unknown item');
  LineStateNames: array[TLineState] of string = ('counted', 'not counted', 'moved');

function SameItem(const A, B: TItem): Boolean;
{ Raises EConvertError for a word that this program does not know. }
function OutcomeOf(const Name: string): TScanOutcome;
function LineStateOf(const Name: string): TLineState;

implementation

constructor EServerRefused.Create(ACode: Integer; const AMessage: string);
begin
  inherited Create(AMessage);
  FCode := ACode;
end;

function SameItem(const A, B: TItem): Boolean;
begin
  Result := (A.ItemNo = B.ItemNo) and (A.VariantCode = B.VariantCode);
end;

function OutcomeOf(const Name: string): TScanOutcome;
begin
  for Result in TScanOutcome do
    if OutcomeNames[Result] = Name then
      Exit;
  raise EConvertError.CreateFmt('The server answered "%s" to a scan.', [Name]);
end;

function LineStateOf(const Name: string): TLineState;
begin
  for Result in TLineState do
    if LineStateNames[Result] = Name then
      Exit;
  raise EConvertError.CreateFmt('The server sent a line that is "%s".', [Name]);
end;

end.
