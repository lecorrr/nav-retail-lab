#!/bin/bash
# deadlock.sh old|new: one test, many times
set -u
[ "$1" = old ] && git show 7834dcb:tests/test_deadlocks.py > tests/test_deadlocks.py
PYTEST_ADDOPTS="-q tests/test_deadlocks.py" make test 2>&1 | tail -3
set -a; . ./.env; set +a; export NAVLAB_PORT=14330
failed=0
for i in $(seq 45); do
  uv run pytest -q -x tests/test_deadlocks.py -k opposite > /tmp/out 2>&1 || { failed=$((failed + 1)); grep -E "^E  " /tmp/out | tail -1 | cut -c1-200; }
done
echo "== $1: $failed of 45 failed"
