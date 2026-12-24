{ The tests of everything but the windows: stocktakingtests --all --format=plain }
program StocktakingTests;

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX} cthreads, cwstring, {$ENDIF}
  consoletestrunner, TestCodes, TestCounting, TestExchange, TestResults, TestSqlServer;

var
  Runner: TTestRunner;
begin
  Runner := TTestRunner.Create(nil);
  Runner.Initialize;
  Runner.Title := 'stocktaking';
  Runner.Run;
  Runner.Free;
end.
