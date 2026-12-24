{ What the program says while it works, in the language of the stores. The labels of the windows are in the windows. }
unit Texts;

{$mode objfpc}{$H+}

interface

resourcestring
  SNo = 'Ні';
  SUnderstood = 'Зрозуміло';

  // Signing in
  SNoServer = 'Немає зв''язку із сервером %s. Перевірте мережу й адресу.';
  SNoServerNow = 'Немає зв''язку із сервером. Спробуйте ще раз за хвилину.';
  SLoginRefused = 'Сервер не прийняв користувача або пароль.';
  SNoDriver = 'На цьому комп''ютері немає драйвера для SQL Server. Установіть пакунок tdsodbc.';
  SServerSaid = 'Сервер відмовив: %s';
  SNameNeeded = 'Напишіть своє ім''я. Воно стоятиме біля кожного сканування.';
  SOpenCount = '%s  %s,  почато %s, %s';
  SNothingOpen = 'Зараз ніде не рахують. Підрахунок починає керівник.';
  SChooseCount = 'Виберіть підрахунок зі списку.';
  SChoosePlace = 'Виберіть місце, яке будете рахувати.';
  SFileInUse = 'Цей підрахунок уже відкрито в іншому вікні на цьому комп''ютері.';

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

  // Where a scan is
  SWaiting = 'чекає';
  SStored = 'надіслано';
  SRefused = 'відхилено';
  SRefusedItem = 'відхилено: такого товару вже немає';

  // The connection
  SConnecting = 'З''єднуюся із сервером';
  SAllSent = 'Усе надіслано';
  SSending = 'Надсилаю: %d';
  SOffline = 'Немає зв''язку. Рахуйте далі: сканування зберігаються тут і надійдуть пізніше. Чекають: %d';
  SCountEnded = 'Підрахунок закінчено, дякуємо.';
  SCountEndedWithout = 'Підрахунок закінчено без %d ваших сканувань. Скажіть про це керівникові.';
  SSomeRefused = 'Відхилено сканувань: %d';
  SLeaveUnsent = 'Ще не надіслано сканувань: %d. Вони збережені на цьому комп''ютері й надійдуть, '
    + 'коли ви знову відкриєте цей підрахунок.';

  // The supervisor
  SDoLeave = 'Вийти';
  SDoClose = 'Закрити підрахунок';
  SDoTakeForZero = 'Їх немає';
  SDoCancel = 'Скасувати підрахунок';
  SDoSave = 'Зберегти';
  SNotCounted = 'не пораховано';
  SMoved = 'був рух, порахувати ще раз';
  SSummary = 'Нестача: %s шт. на %s грн.   Надлишок: %s шт. на %s грн.   Не пораховано: %d на %s грн.';
  SNoDifferences = 'Розбіжностей немає.';
  SConfirmClose = 'Закрити підрахунок? Після цього його вже не можна змінити.' + LineEnding + LineEnding
    + 'Перевірте, що в усіх, хто рахує, написано «Усе надіслано».';
  SConfirmZero = 'Ніхто не сканував товарів, які є за книгами: %d, на %s грн.' + LineEnding + LineEnding
    + 'Вважати, що їх немає?';
  SMovedStops = 'Поки рахували, змінився залишок цих товарів: %s.' + LineEnding + LineEnding
    + 'Їх треба порахувати ще раз.';
  SConfirmCancel = 'Скасувати весь підрахунок? Усе, що нараховано, не матиме наслідків.';
  SClosed = 'Підрахунок закрито. Зберегти розбіжності для журналу інвентаризації Navision?';
  SSaved = 'Збережено: %s';

implementation

end.
