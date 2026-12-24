{ Bar codes of goods: 8, 12, 13 or 14 digits, the last of which checks the others. }
unit BarCodes;

{$mode objfpc}{$H+}

interface

type
  TBarCodeCheck = (bcNotABarCode, bcMisread, bcRight);

{ bcMisread is a code of the right length whose digits do not agree with each other. }
function CheckBarCode(const Code: string): TBarCodeCheck;

{ One spelling for each code. A scanner may leave out the zero in front of an American twelve-digit code, or put zeros
  in front of a shorter one. }
function CanonicalBarCode(const Code: string): string;

implementation

function CheckBarCode(const Code: string): TBarCodeCheck;
var
  Position, Sum, Weight: Integer;
  Digit: Char;
begin
  for Digit in Code do
    if not (Digit in ['0'..'9']) then
      Exit(bcNotABarCode);
  case Length(Code) of
    8, 12..14: ;
  else
    Exit(bcNotABarCode);
  end;

  // From the right, every second digit weighs three times as much. The check digit makes the sum a multiple of 10.
  Sum := 0;
  Weight := 1;
  for Position := Length(Code) downto 1 do
  begin
    Sum := Sum + Weight * (Ord(Code[Position]) - Ord('0'));
    Weight := 4 - Weight;
  end;
  if Sum mod 10 = 0 then
    Result := bcRight
  else
    Result := bcMisread;
end;

function CanonicalBarCode(const Code: string): string;
var
  Zeros: Integer;
begin
  Zeros := 0;
  while (Zeros < Length(Code)) and (Code[Zeros + 1] = '0') do
    Inc(Zeros);
  Result := Copy(Code, Zeros + 1, Length(Code));
end;

end.
