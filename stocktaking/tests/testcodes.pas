{ Bar codes, the item list, and what people type. }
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

  TCatalogueTests = class(TTestCase)
  published
    procedure AnItemIsFoundByItsCodeAndByItsNumber;
    procedure AMisreadCodeIsNotAnUnknownOne;
    procedure ACodeOfTwoItemsIsNotGuessed;
    procedure VariantsHaveCodesOfTheirOwn;
    procedure TheAmericanCodeIsFoundWithAndWithoutItsZero;
    procedure SixThousandItemsAreListedInNoTime;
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
  SysUtils, testregistry, Counts, BarCodes, Catalogue, ScanEntry, TestItems;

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

procedure CheckFound(Test: TTestCase; List: TCatalogue; const Code, ItemNo, VariantCode: string);
var
  Item: TItem;
begin
  Test.AssertTrue(Code, List.Find(Code, Item) = frFound);
  Test.AssertEquals(Code, ItemNo + '/' + VariantCode, Item.ItemNo + '/' + Item.VariantCode);
end;

procedure CheckNotFound(Test: TTestCase; List: TCatalogue; const Code: string; Expected: TFindResult);
var
  Item: TItem;
begin
  Test.AssertEquals(Code, Ord(Expected), Ord(List.Find(Code, Item)));
end;

procedure TCatalogueTests.AnItemIsFoundByItsCodeAndByItsNumber;
var
  List: TCatalogue;
begin
  List := TCatalogue.Create([MakeBarCoded('100001', '2000001000014'), MakeBarCoded('100001', '96385074'),
    MakeBarCoded('AB-7', '')]);
  try
    CheckFound(Self, List, '2000001000014', '100001', '');
    CheckFound(Self, List, '96385074', '100001', '');
    CheckFound(Self, List, '100001', '100001', '');
    CheckFound(Self, List, 'ab-7', 'AB-7', '');
    AssertEquals(2, List.Count);
    AssertEquals('Іграшки 100001', List.Describe('100001'));
    AssertEquals('', List.Describe('999999'));
  finally
    List.Free;
  end;
end;

procedure TCatalogueTests.AMisreadCodeIsNotAnUnknownOne;
var
  List: TCatalogue;
begin
  List := TCatalogue.Create([MakeBarCoded('100001', '2000001000014')]);
  try
    CheckNotFound(Self, List, '2000001000015', frMisread);
    CheckNotFound(Self, List, '4006381333931', frUnknown);
    CheckNotFound(Self, List, '100002', frUnknown);
    CheckNotFound(Self, List, '', frUnknown);
  finally
    List.Free;
  end;
end;

procedure TCatalogueTests.ACodeOfTwoItemsIsNotGuessed;
var
  List: TCatalogue;
begin
  List := TCatalogue.Create([MakeBarCoded('100001', '96385074'), MakeBarCoded('100002', '96385074'),
    MakeBarCoded('100003', '96385074')]);
  try
    CheckNotFound(Self, List, '96385074', frAmbiguous);
    CheckFound(Self, List, '100002', '100002', '');
  finally
    List.Free;
  end;
end;

procedure TCatalogueTests.VariantsHaveCodesOfTheirOwn;
var
  List: TCatalogue;
begin
  List := TCatalogue.Create([MakeBarCoded('200001', '2000001000014', '104'),
    MakeBarCoded('200001', '2000001000021', '110')]);
  try
    CheckFound(Self, List, '2000001000014', '200001', '104');
    CheckFound(Self, List, '2000001000021', '200001', '110');
    CheckFound(Self, List, '200001', '200001', '');
  finally
    List.Free;
  end;
end;

procedure TCatalogueTests.TheAmericanCodeIsFoundWithAndWithoutItsZero;
var
  List: TCatalogue;
begin
  List := TCatalogue.Create([MakeBarCoded('100001', '036000291452')]);
  try
    CheckFound(Self, List, '036000291452', '100001', '');
    CheckFound(Self, List, '0036000291452', '100001', '');
  finally
    List.Free;
  end;
end;

procedure TCatalogueTests.SixThousandItemsAreListedInNoTime;
var
  Items: TBarCodedItems;
  List: TCatalogue;
  Index: Integer;
  Started: QWord;
begin
  SetLength(Items, 6000);
  for Index := 0 to High(Items) do
    Items[Index] := MakeBarCoded(IntToStr(100001 + Index), IntToStr(4000000 - Index));
  Started := GetTickCount64;
  List := TCatalogue.Create(Items);
  try
    AssertTrue('took too long', GetTickCount64 - Started < 1000);
    CheckFound(Self, List, '3994001', '106000', '');
  finally
    List.Free;
  end;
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
  RegisterTests([TBarCodeTests, TCatalogueTests, TEntryTests]);
end.
