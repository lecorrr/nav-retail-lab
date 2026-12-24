# Counting a store

Several people count a store at once, each with a bar code scanner and the app in `stocktaking/`. This page says how a
count goes, what happens when something goes wrong, and how the app is built. Its windows are in Ukrainian, like the
stores.

![The counting window](images/counting.png)

## Try it

On Ubuntu 26.04, with the lab running and a company loaded:

```bash
sudo apt install lazarus tdsodbc
make app
make count ROLE=supervisor
```

`make count` fills in the server, the login and the password. Write a name, press Enter, choose a store and start the
count. `make count` in a second terminal opens the app of somebody who only counts, and both can work on the same count.
Without a scanner, type an item's number, such as `100001`.

## How a count goes

1. A supervisor starts it. A store has one open count at a time.
2. Everybody else joins it and scans what is on the shelves. One field takes it all:

   | Scanned or typed | Means |
   |---|---|
   | `2000001000014` | one piece of the item with this bar code |
   | `12*2000001000014` | twelve pieces |
   | `100001` | one piece, by the item's number |
   | `0*100001` | somebody looked, and there is none |
   | `-1*100001` | one piece less |

   F8 takes the last scan back, and pressed again the one before it.
3. The supervisor looks at the differences with F9, the dearest first, and sends doubtful items back. What was scanned
   of them until then no longer counts, and every app shows what is to be counted again.
4. The supervisor closes the count. Items that nobody scanned stop this until the supervisor confirms that they are
   gone.
5. The differences are saved as a file for Navision's physical inventory journal. Posting them there corrects the
   ledger; nothing here writes to it.

![The differences](images/differences.png)

## Goods that move while people count

A count takes hours, and goods may be sold or arrive in the meantime. Every scan therefore carries the number of the
newest ledger entry that the app had heard of. The server compares an item with the ledger as it stood at the item's
first scan. If there are entries after that, nobody can tell whether those goods had left the shelf before the scan or
after it. Such an item is marked and has to be counted again, and the count does not close before that.

A scan can reach the server long after it was made. The number on it still says what the app knew at that moment.

The ledger only knows what has been posted. If the tills post once a day, count before the store opens or after the
posting. Otherwise everything sold that day looks lost.

## When something goes wrong

| What happens | What the app does |
|---|---|
| The connection is lost | Counting goes on. The scans wait in a file and are sent when the connection is back; the app tries every 2 to 30 seconds |
| The app crashes, or the power goes | Every scan was on the disk before the app showed it. Open the same count again on the same computer |
| The server stored the scans and its answer got lost | They are sent again. Each has an id of its own and is stored once |
| The count is closed while scans still wait | They are refused, and the app says how many there were. The supervisor is told to look at every screen before closing |
| A code is misread | The check digit does not agree. The app beeps, and nothing is counted |
| Two items have the same bar code | The app asks for the item's number |
| The disk is full | The scan is refused. Nothing counts that is not on the disk |

![Without a connection](images/offline.png)

After a restart the app needs the server to sign in and to get the list of items. Without it nobody can go on counting
on that computer. The scans from before stay in the file.

## What it keeps on the computer

In `~/.config/stocktaking/`, or in the folder that `--folder` names:

- `settings.ini`: the server, the login and the name from last time. The password is not in it. It is typed in, or comes
  in the environment as `STOCKTAKING_PASSWORD`.
- `count-<number>-<start>.scans`: every scan made in that count on this computer, one line of JSON for each, and what
  the server answered. The app does not delete these files. They are of no more use once the count is closed.

## Who may do what

`nav_counter` can run the six procedures that counting takes. None of them tells what the books say, so nobody can count
until the numbers agree. `nav_supervisor` can run everything in the schema `cnt`. Neither can read a table.

The connection is encrypted, but the server's certificate is not checked, because the lab's is self-signed. Between
stores and an office this belongs inside a VPN.

## How fast it is

Four people count a store. Measured on GitHub's machines for the pipeline, with four cores:

| | `small`, 450,000 ledger entries | `full`, 11 million |
|---|---|---|
| Items in stock | 273 | 935 |
| Pieces | 3,298 | 12,682 |
| Scans | 1,505 | 5,868 |
| Storing 200 scans, on average | 8 ms | 16 ms |
| List of differences | 0.08 s | 1.1 s |
| Closing the count | 0.1 s | 1.1 s |

Every app asks for news every three seconds. That takes the server a tenth of a millisecond.

## The code

Free Pascal 3.2.2 and Lazarus 4.4 from Ubuntu's packages, with nothing else. The windows are Qt's, and SQL Server is
reached over ODBC with FreeTDS. `lazbuild stocktaking/stocktaking.lpi` builds the app, and so does the IDE.

| Unit | What it is for |
|---|---|
| `counts` | what the parts tell each other, and what a server of counts can do |
| `barcodes`, `catalogue`, `scanentry` | check digits, the list of items, and what was typed or scanned |
| `scanqueue` | the scans on the disk, and which of them the server has |
| `exchange` | the thread that sends them and hears the news |
| `counting`, `totals`, `journalfile` | one person's count, the sums, and the file for Navision |
| `sqlserver` | the calls to the procedures; the only unit that knows of a database |
| `startwindow`, `countwindow`, `differenceswindow` | the three windows |

`make app-test` runs the unit tests with a server in memory. Then it runs the calls on the real one, and works the
windows by keyboard on a screen that nobody sees. In between it cuts the connection, kills the app and starts it again.
That takes `sudo apt install xvfb openbox xdotool` as well.
