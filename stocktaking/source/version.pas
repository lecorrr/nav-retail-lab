{ Answers --version. It comes before Interfaces in the program, because that one looks for a screen as it starts. }
unit Version;

{$mode objfpc}{$H+}

interface

const
  ProgramVersion = '0.4.0';

implementation

initialization
  if ParamStr(1) = '--version' then
  begin
    WriteLn('stocktaking ', ProgramVersion);
    Halt;
  end;
end.
