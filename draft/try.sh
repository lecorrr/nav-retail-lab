#!/bin/bash
# The accounts of a month on a company of the size that is asked for, with the time of every step
set -u
scale=${SCALE:-small}
make load SCALE=$scale 2>&1 | tail -3
run() { echo "== $*"; s=$(date +%s.%N); "$@" > /tmp/out 2>&1; code=$?; e=$(date +%s.%N); grep -v "^docker compose exec" /tmp/out | tail -${LINES_SHOWN:-14} | cut -c1-230; printf -- '-- %s ended with %s after %.1f s\n' "$*" $code "$(echo "$e - $s" | bc)"; }
run make receipts
run make tills
run make till-causes
run make invoices
run make exchange
run make late-receipts
run make tills
run make till-causes
run make invoices
run make exchange
run make exchange
run make exchange-drill
run make exchange
run make exchange CLOSED=2026-11-30
run make verify
pw=$(grep MSSQL_SA_PASSWORD .env | cut -d= -f2)
sql() { docker compose exec -T -e LC_ALL=C.UTF-8 -e SQLCMDPASSWORD="$pw" sql /opt/mssql-tools18/bin/sqlcmd -C -I -r1 -W -s '|' -S localhost -U sa -d nav_lab -Q "$1"; }
sql "SELECT OBJECT_SCHEMA_NAME(object_id) AS s, OBJECT_NAME(object_id) AS t, SUM(CASE WHEN index_id < 2 THEN row_count END) AS n, SUM(reserved_page_count) / 128 AS mb FROM sys.dm_db_partition_stats WHERE OBJECT_SCHEMA_NAME(object_id) IN ('till', 'vat', 'bas') OR OBJECT_NAME(object_id) = 'TillPackage' GROUP BY object_id ORDER BY 1, 2; SELECT COUNT(*) AS files, AVG(DATALENGTH(Content)) AS bytes, MAX(DATALENGTH(Content)) AS largest FROM sim.TillPackage"
sql "SET STATISTICS TIME ON; EXEC till.TakeDocuments 0x3c446f63756d656e74732f3e" 2>&1 | tail -3
ls -la accounting/invoices/2026-11 | sed -n 2,4p; ls -la accounting/exchange
head -c 1500 accounting/exchange/Message_NAV_BAS.xml
sql "SELECT TOP (12) SUBSTRING(t.text, s.statement_start_offset / 2 + 1, 100) AS statement, s.execution_count AS n, s.total_elapsed_time / 1000 AS ms, s.total_logical_reads AS reads FROM sys.dm_exec_query_stats AS s CROSS APPLY sys.dm_exec_sql_text(s.sql_handle) AS t WHERE t.text LIKE '%TakeDocuments%' OR t.text LIKE '%RegisterChanges%' OR t.text LIKE '%MakeInvoices%' ORDER BY s.total_elapsed_time DESC" | tr -s ' \n' ' ' | cut -c1-6000
exit 0
