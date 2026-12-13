#!/usr/bin/env bash
# End-to-end tests. Needs Docker. Usage: tests/run.sh
set -uo pipefail
cd "$(dirname "$0")/.."
C=./chronos
N=chronos-test-$$
fail=0
ok()  { echo "  ok   $*"; }
bad() { echo "  FAIL $*"; fail=1; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected '$3', got '$2')"; fi; }

trap '$C destroy $N >/dev/null 2>&1; $C destroy $N-t >/dev/null 2>&1' EXIT
$C build >/dev/null || { echo "build failed"; exit 1; }
$C create $N >/dev/null

echo "1. every process sees the virtual clock"
$C time $N set "2027-01-01 00:00:00" >/dev/null
check "date"    "$($C exec $N -- date -u +%F)" "2027-01-01"
check "python sleep far in the future" "$($C exec $N -- python3 -c 'import time;time.sleep(0.2);print(1)' 2>&1 | tail -1)" "1"
check "python3" "$($C exec $N -- python3 -c 'import datetime;print(datetime.datetime.now(datetime.timezone.utc).date())')" "2027-01-01"

echo "2. advance 1d runs a */15 cron exactly 96 times, each at its own virtual time"
$C cron $N add '*/15 * * * * date -u +%FT%H:%M >> /tmp/ticks' >/dev/null
$C time $N advance 1d >/dev/null
check "runs"  "$($C exec $N -- sh -c 'wc -l < /tmp/ticks')" "96"
check "first" "$($C exec $N -- head -1 /tmp/ticks)" "2027-01-01T00:15"
check "last"  "$($C exec $N -- tail -1 /tmp/ticks)" "2027-01-02T00:00"

echo "3. a long-running process sees the jump live"
$C exec $N -- sh -c 'nohup sh -c "while :; do date -u +%F > /tmp/live; sleep 0.2; done" >/dev/null 2>&1 &'
$C time $N advance 30d --skip >/dev/null
sleep 1
check "live process" "$($C exec $N -- cat /tmp/live)" "2027-02-01"
check "--skip ran no crons" "$($C exec $N -- sh -c 'wc -l < /tmp/ticks')" "96"

echo "3b. Python sleeps and subprocess timeouts survive clock jumps"
out=$($C exec $N -- python3 -c '
import os,time,threading,subprocess
def bump():
  time.sleep(0.3)
  open("/chronos/clock.tmp","w").write("+99999999\n"); os.replace("/chronos/clock.tmp","/chronos/clock")
t=threading.Thread(target=bump); t.start(); time.sleep(1); t.join()
subprocess.run(["sleep","0.2"], timeout=5); print("ok")' 2>&1 | tail -1)
check "python sleep" "$out" "ok"
$C time $N set "2027-02-01 00:00:00" >/dev/null

echo "4. daily + weekly crons over 30 days"
$C exec $N -- sh -c 'rm -f /tmp/d /tmp/w'
$C cron $N clear
$C cron $N add '@daily echo d >> /tmp/d' >/dev/null
$C cron $N add '0 9 * * 1 echo w >> /tmp/w' >/dev/null
$C time $N set "2027-03-01 00:00:00" >/dev/null       # a Monday
$C time $N advance 30d >/dev/null                     # Mar 1 00:01 .. Mar 31 00:00
check "daily"  "$($C exec $N -- sh -c 'wc -l < /tmp/d')" "30"
check "weekly" "$($C exec $N -- sh -c 'wc -l < /tmp/w')" "5"

echo "4b. a job that hangs is killed by the timeout"
$C create $N-t -- -e CHRONOS_JOB_TIMEOUT=2 >/dev/null
$C cron $N-t add '* * * * * sleep 60' >/dev/null
t0=$(date +%s); $C time $N-t advance 1m >/dev/null; took=$(( $(date +%s) - t0 ))
check "timeout logged" "$($C logs $N-t | grep -c 'exit=timeout')" "1"
check "killed fast" "$([ $took -lt 10 ] && echo yes || echo "no (${took}s)")" "yes"
$C destroy $N-t >/dev/null

echo "5. snapshot / restore brings back files and clock"
$C snapshot $N before >/dev/null
$C exec $N -- sh -c 'echo changed > /tmp/marker'
$C time $N advance 52w --skip >/dev/null
$C restore $N before >/dev/null
check "marker gone" "$($C exec $N -- sh -c 'test -e /tmp/marker && echo yes || echo no')" "no"
check "clock back"  "$($C exec $N -- date -u +%F)" "2027-03-31"
docker rmi "chronos-snap/$N:before" >/dev/null 2>&1

echo "6. Postgres as a service: survives exec, sees virtual time, comes back after restore"
$C destroy $N >/dev/null 2>&1
$C create $N >/dev/null
$C exec $N -- sh -c 'apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq postgresql >/dev/null 2>&1'
$C service $N add pg 'pg_ctlcluster $(ls /etc/postgresql) main start' --ready "su postgres -c 'psql -tAc \"select 1\"'" >/dev/null
$C time $N set "2027-05-10 00:00:00" >/dev/null
$C exec $N -- su postgres -c "psql -qc 'create table ticks(ts timestamptz)'"
check "pg now()" "$($C exec $N -- su postgres -c "psql -tAc 'select now()::date'")" "2027-05-10"
$C cron $N add "*/15 * * * * su postgres -c \"psql -qc 'insert into ticks values (now())'\"" >/dev/null
$C time $N set "2027-05-10 00:00:00" >/dev/null
$C time $N advance 1d >/dev/null
check "pg rows" "$($C exec $N -- su postgres -c "psql -tAc 'select count(*) from ticks'")" "96"
check "pg last" "$($C exec $N -- su postgres -c "psql -tAc \"select to_char(max(ts) at time zone 'UTC','YYYY-MM-DD HH24:MI') from ticks\"")" "2027-05-11 00:00"
check "summary" "$($C logs $N --summary)" "runs: 96  exit=0: 96"
$C time $N set "2027-06-01 12:00:00" >/dev/null
$C snapshot $N pg >/dev/null
sleep 3
$C restore $N pg >/dev/null
check "exact time after restore" "$($C exec $N -- date -u '+%F %H:%M')" "2027-06-01 12:00"
check "pg back after restore" "$($C exec $N -- su postgres -c "psql -tAc 'select count(*) from ticks'")" "96"
docker rmi "chronos-snap/$N:pg" >/dev/null 2>&1

[ $fail = 0 ] && echo "ALL PASSED" || { echo "SOME TESTS FAILED"; exit 1; }
