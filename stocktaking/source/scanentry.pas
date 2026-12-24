{ What people type or scan into the one field of the counting window: a code, or a quantity and a code. }
unit ScanEntry;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

type
  TEntry = record
    Quantity: Integer;
    Code: string;
  end;

  TEntryProblem = (epEmpty, epNoCode, epQuantity);

  EBadEntry = class(Exception)
  private
    FProblem: TEntryProblem;
  public
    constructor Create(AProblem: TEntryProblem);
    property Problem: TEntryProblem read FProblem;
  end;

{ '2000001000014' is one piece, '12*2000001000014' twelve, '-1*100001' takes one back, and '0*100001' says that somebody
  looked and there is none. }
function ParseEntry(const Text: string): TEntry;

implementation

uses
  Counts;

constructor EBadEntry.Create(AProblem: TEntryProblem);
begin
  inherited CreateFmt('entry problem %d', [Ord(AProblem)]);
  FProblem := AProblem;
end;

{ Stricter than StrToInt, which also takes $1F and %101. }
function IsWholeNumber(const Text: string): Boolean;
var
  First, Position: Integer;
begin
  First := 1;
  if (Text <> '') and (Text[1] = '-') then
    First := 2;
  for Position := First to Length(Text) do
    if not (Text[Position] in ['0'..'9']) then
      Exit(False);
  Result := Length(Text) >= First;
end;

function ParseEntry(const Text: string): TEntry;
var
  Trimmed, Number: string;
  Star: Integer;
begin
  Trimmed := Trim(Text);
  if Trimmed = '' then
    raise EBadEntry.Create(epEmpty);

  Star := Pos('*', Trimmed);
  Result.Quantity := 1;
  Result.Code := Trim(Copy(Trimmed, Star + 1, Length(Trimmed)));
  if Star = 0 then
    Exit;

  if Result.Code = '' then
    raise EBadEntry.Create(epNoCode);
  Number := Trim(Copy(Trimmed, 1, Star - 1));
  if not IsWholeNumber(Number) or not TryStrToInt(Number, Result.Quantity)
    or (Abs(Result.Quantity) > LargestQuantity) then
    raise EBadEntry.Create(epQuantity);
end;

end.
