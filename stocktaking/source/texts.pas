{ What the program says while it works, in the language of the stores. The labels of the windows are in the windows. }
unit Texts;

{$mode objfpc}{$H+}

interface

resourcestring
  // Counting
  SCountTitle = '%s, %s';
  SCountFacts = 'Підрахунок № %d, почато %s';
  SCountedBy = 'Рахує: %s';
  SUnknownCode = 'Невідомий код %s. Перевірте етикетку або введіть номер товару.';
  SMisreadCode = 'Код %s зчитано з помилкою. Скануйте ще раз.';
  SAmbiguousCode = 'Код %s мають кілька товарів. Введіть номер товару.';
  SBadQuantity = 'Неправильна кількість. Пишіть так: 12*100001.';
  SNoCode = 'Після зірочки потрібен код.';
  STooMuchBack = 'Ви нарахували лише %d, більше зняти не можна.';
  SNothingToTakeBack = 'Немає чого скасовувати.';
  SNotSaved = 'Сканування не збережено: %s';
  SFound = 'Ви нарахували: %d';
  SNoneFound = 'Записано, що цього товару немає.';
  SCountAgain = 'Порахуйте ще раз: %s';
  SLostLines = 'У файлі сканувань не прочитано рядків: %d. Перевірте останні сканування.';

implementation

end.
