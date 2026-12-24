{ Stocktaking in a store, with a bar code scanner. }
program Stocktaking;

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX} cthreads, {$ENDIF}
  Version, Interfaces, SysUtils, Forms, StartWindow;

begin
  // Numbers as they are written in Ukrainian, whatever the computer is set to.
  DefaultFormatSettings.DecimalSeparator := ',';
  DefaultFormatSettings.ThousandSeparator := ' ';
  RequireDerivedFormResource := True;
  Application.Title := 'Інвентаризація';
  Application.Scaled := True;
  Application.Initialize;
  Application.CreateForm(TStartWindow, MainStartWindow);
  Application.Run;
end.
