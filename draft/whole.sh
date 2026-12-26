#!/bin/bash
# The accounts on the largest company: how long every step takes, and which statements take the time
set -u
make load SCALE=${SCALE:-full} 2>&1 | tail -2
pw=$(grep MSSQL_SA_PASSWORD .env | cut -d= -f2)
sql() { docker compose exec -T -e LC_ALL=C.UTF-8 -e SQLCMDPASSWORD="$pw" sql /opt/mssql-tools18/bin/sqlcmd -C -I -r1 -W -s '|' -S localhost -U sa -d nav_lab -Q "$1"; }
stats() { sql "SELECT TOP (${1:-10}) OBJECT_NAME(t.objectid) AS o, REPLACE(REPLACE(SUBSTRING(t.text, s.statement_start_offset / 2 + 1, 90), CHAR(10), ' '), CHAR(13), ' ') AS statement, s.execution_count AS n, s.total_elapsed_time / 1000 AS ms, s.total_logical_reads AS reads FROM sys.dm_exec_query_stats AS s CROSS APPLY sys.dm_exec_sql_text(s.sql_handle) AS t WHERE OBJECT_SCHEMA_NAME(t.objectid) IN ('sim', 'till', 'vat', 'bas', 'rpt') ORDER BY s.total_elapsed_time DESC; ALTER DATABASE SCOPED CONFIGURATION CLEAR PROCEDURE_CACHE" 2>&1 | tr -s ' '; }
run() { echo "== $*"; s=$(date +%s.%N); "$@" > /tmp/out 2>&1; code=$?; e=$(date +%s.%N); grep -v "^docker compose exec" /tmp/out | tail -8 | cut -c1-200; printf -- '-- %s ended with %s after %.1f s\n' "$*" $code "$(echo "$e - $s" | bc)"; }
stats 0 > /dev/null
run make receipts; stats 14
run make invoices; stats 6
run make exchange; stats 10
run make exchange; stats 10
run make late-receipts
run make invoices; run make exchange; stats 8
run make exchange-drill; stats 6
run make exchange
run make receipts MONTH=2026-12; stats 8
run make tills MONTH=2026-12
run make invoices MONTH=2026-12
run make exchange; run make exchange
run make verify
exit 0
