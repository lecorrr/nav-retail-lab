{ Message boxes with buttons that say what they do, in the language of the stores. }
unit Questions;

{$mode objfpc}{$H+}

interface

{ The first button does it, and the second one, which Enter and Escape press, leaves everything as it is. }
function Confirmed(const Question, DoIt: string): Boolean;
procedure Inform(const Message: string);

implementation

uses
  Forms, Controls, Dialogs, Texts;

function Confirmed(const Question, DoIt: string): Boolean;
begin
  Result := QuestionDlg(Application.Title, Question, mtConfirmation,
    [mrYes, DoIt, mrNo, SNo, 'IsDefault', 'IsCancel'], 0) = mrYes;
end;

procedure Inform(const Message: string);
begin
  QuestionDlg(Application.Title, Message, mtInformation, [mrOK, SUnderstood, 'IsDefault'], 0);
end;

end.
