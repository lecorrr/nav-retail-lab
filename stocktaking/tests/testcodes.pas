{ Bar codes, and what people type. }
unit TestCodes;

{$mode objfpc}{$H+}

interface

uses
  fpcunit;

type
  TBarCodeTests = class(TTestCase)
  published
    procedure RealCodesAreRight;
    procedure AnyWrongDigitIsNoticed;
    procedure OtherTextIsNotABarCode;
    procedure ZerosInFrontMakeNoDifference;
  end;

  TEntryTests = class(TTestCase)
  private
    procedure Expect(const Text: string; Quantity: Integer; const Code: string);
    procedure ExpectProblem(const Text: string; Problem: Integer);
  published
    procedure ACodeAloneIsOnePiece;
    procedure AQuantityComesBeforeTheStar;
    procedure NonsenseIsRefused;
  end;

implementation

uses
  SysUtils, testregistry, BarCodes, ScanEntry;

const
  { EAN-13 twice, EAN-8, UPC-A, GTIN-14, and one of this lab's own. }
  RightCodes: array[1..6] of string =
    ('4006381333931', '5901234123457', '96385074', '036000291452', '10012345678902', '2000001000014');

procedure TBarCodeTests.RealCodesAreRight;
var
  Code: string;
begin
  for Code in RightCodes do
    AssertTrue(Code, CheckBarCode(Code) = bcRight);
end;

procedure TBarCodeTests.AnyWrongDigitIsNoticed;
var
  Code, Wrong: string;
  Position: Integer;
  Digit: Char;
begin
  for Code in RightCodes do
    for Position := 1 to Length(Code) do
      for Digit := '0' to '9' do
      begin
        Wrong := Code;
        Wrong[Position] := Digit;
        if Wrong <> Code then
          AssertTrue(Wrong, CheckBarCode(Wrong) = bcMisread);
      end;
end;

procedure TBarCodeTests.OtherTextIsNotABarCode;
var
  Code: string;
begin
  for Code in TStringArray.Create('', '100001', '1234567', '400638133393A', '123456789', '123456789012345',
    ' 96385074') do
    AssertTrue(Code, CheckBarCode(Code) = bcNotABarCode);
end;

procedure TBarCodeTests.ZerosInFrontMakeNoDifference;
begin
  AssertEquals(CanonicalBarCode('036000291452'), CanonicalBarCode('0036000291452'));
  AssertEquals('', CanonicalBarCode('0000'));
end;

procedure TEntryTests.Expect(const Text: string; Quantity: Integer; const Code: string);
var
  Entry: TEntry;
begin
  Entry := ParseEntry(Text);
  AssertEquals(Text, Quantity, Entry.Quantity);
  AssertEquals(Text, Code, Entry.Code);
end;

procedure TEntryTests.ExpectProblem(const Text: string; Problem: Integer);
begin
  try
    ParseEntry(Text);
  except
    on E: EBadEntry do
    begin
      AssertEquals(Text, Problem, Ord(E.Problem));
      Exit;
    end;
  end;
  Fail(Text + ' was accepted');
end;

procedure TEntryTests.ACodeAloneIsOnePiece;
begin
  Expect('2000001000014', 1, '2000001000014');
  Expect('  100001 ', 1, '100001');
end;

procedure TEntryTests.AQuantityComesBeforeTheStar;
begin
  Expect('12*2000001000014', 12, '2000001000014');
  Expect(' 3 * 100001', 3, '100001');
  Expect('0*100001', 0, '100001');
  Expect('-2*100001', -2, '100001');
  Expect('9999*100001', 9999, '100001');
end;

procedure TEntryTests.NonsenseIsRefused;
begin
  ExpectProblem('', Ord(epEmpty));
  ExpectProblem('   ', Ord(epEmpty));
  ExpectProblem('12*', Ord(epNoCode));
  ExpectProblem('*100001', Ord(epQuantity));
  ExpectProblem('-*100001', Ord(epQuantity));
  ExpectProblem('10000*100001', Ord(epQuantity));
  ExpectProblem('99999999999*100001', Ord(epQuantity));
  ExpectProblem('1.5*100001', Ord(epQuantity));
  ExpectProblem('$1F*100001', Ord(epQuantity));
  // Two codes scanned one after the other without Enter in between.
  ExpectProblem('2000001000014*2000001000014', Ord(epQuantity));
end;

initialization
  RegisterTests([TBarCodeTests, TEntryTests]);
end.
