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

trap 'for x in $N $N-t $N-f $N-o; do $C destroy $x >/dev/null 2>&1; docker rm -f chronos-$x-previous >/dev/null 2>&1; done' EXIT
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

echo "7. the clock never moves backwards during advance"
$C destroy $N >/dev/null 2>&1; $C create $N >/dev/null
$C time $N set "2027-07-01 00:00:00" >/dev/null
# job at 00:01 runs "long" (we fake it by pushing the clock 1h ahead); job at 00:02 must not pull it back
$C cron $N add '1 0 * * * awk "{printf \"%+.6f\\n\", \$1 + 3600}" /chronos/clock > /chronos/c.tmp && mv /chronos/c.tmp /chronos/clock' >/dev/null
$C cron $N add '2 0 * * * date -u +%H:%M > /tmp/second' >/dev/null
$C time $N set "2027-07-01 00:00:00" >/dev/null
$C time $N advance 5m >/dev/null
second=$($C exec $N -- cat /tmp/second)
check "second job ran at or after the jump" "$([ "$second" \> "01:00" ] && echo yes || echo "no ($second)")" "yes"
check "logged as late" "$($C logs $N | grep -c 'late: started')" "1"

echo "8. invalid crons are rejected, and a bad line never blocks the others"
$C cron $N clear
check "add */0 rejected" "$($C cron $N add '*/0 * * * * echo x' >/dev/null 2>&1 && echo accepted || echo rejected)" "rejected"
$C exec $N -- sh -c 'echo "61 * * * * echo bad" >> /etc/chronos/crontab'
$C cron $N add '*/30 * * * * echo good >> /tmp/good' >/dev/null
check "validate reports it" "$($C cron $N validate >/dev/null 2>&1 && echo ok || echo invalid)" "invalid"
$C time $N set "2027-07-02 00:00:00" >/dev/null
$C time $N advance 1d >/dev/null
check "good job still ran" "$($C exec $N -- sh -c 'wc -l < /tmp/good')" "48"
check "remove the bad line" "$($C cron $N remove 2 >/dev/null && $C cron $N validate | tail -1)" "crontab ok"

echo "9. --stop-on-error and --until"
$C cron $N clear
$C cron $N add '0 * * * * test $(date -u +%H) != 05' >/dev/null
$C time $N set "2027-07-10 00:00:00" >/dev/null
$C time $N advance 1d --stop-on-error >/dev/null 2>&1; code=$?
check "exit code 3" "$code" "3"
check "stopped at 05:00" "$($C exec $N -- date -u +%H:%M)" "05:00"
$C cron $N clear
$C cron $N add '0 8 * * * touch /tmp/done' >/dev/null
$C time $N set "2027-07-11 00:00:00" >/dev/null
$C time $N advance 3d --until 'test -f /tmp/done' >/dev/null
check "until stopped at 08:00" "$($C exec $N -- date -u '+%F %H:%M')" "2027-07-11 08:00"

echo "10. leap year and a full simulated year"
$C cron $N clear
$C exec $N -- sh -c 'rm -f /tmp/days'
$C cron $N add '@daily date -u +%F >> /tmp/days' >/dev/null
$C time $N set "2028-02-28 00:00:00" >/dev/null
$C time $N advance 2d >/dev/null
check "feb 29 exists" "$($C exec $N -- sh -c 'tr "\n" " " < /tmp/days')" "2028-02-29 2028-03-01 "
t0=$(date +%s); $C time $N advance 365d >/dev/null; took=$(( $(date +%s) - t0 ))
check "365 days under 90s" "$([ $took -lt 90 ] && echo yes || echo "no (${took}s)")" "yes"
check "json logs parse" "$($C logs $N --json | python3 -c 'import sys,json;[json.loads(l) for l in sys.stdin];print("ok")')" "ok"

echo "11. services boot with the restored time, fork, and safe restore"
$C destroy $N >/dev/null 2>&1; $C create $N -- -e CHRONOS_READY_TIMEOUT=5 >/dev/null
$C exec $N -- touch /tmp/ok
$C service $N add stamp 'date -u +%F > /tmp/started; exec sleep infinity' --ready 'test -f /tmp/ok' >/dev/null
$C time $N set "2030-01-01 00:00:00" >/dev/null
$C exec $N -- rm -f /tmp/started
$C snapshot $N base >/dev/null
sleep 2
$C restore $N base >/dev/null
check "service started at restored date" "$($C exec $N -- cat /tmp/started)" "2030-01-01"
$C fork $N base $N-f >/dev/null
$C exec $N-f -- touch /tmp/only-in-fork
check "fork has the snapshot time" "$($C exec $N-f -- date -u +%F)" "2030-01-01"
check "fork is independent" "$($C exec $N -- sh -c 'test -e /tmp/only-in-fork && echo shared || echo independent')" "independent"
$C destroy $N-f >/dev/null
$C exec $N -- rm /tmp/ok            # in this snapshot the service never gets ready
$C snapshot $N broken >/dev/null
$C exec $N -- sh -c 'touch /tmp/ok /tmp/after-snapshot'
check "restore of a broken snapshot fails" "$($C restore $N broken >/dev/null 2>&1 && echo restored || echo failed)" "failed"
check "previous sandbox kept" "$($C exec $N -- sh -c 'test -e /tmp/after-snapshot && echo kept || echo lost')" "kept"
docker rmi "chronos-snap/$N:base" "chronos-snap/$N:broken" >/dev/null 2>&1

echo "12. --offline and concurrent advances"
$C create $N-o --offline >/dev/null
check "only loopback" "$($C exec $N-o -- ls /sys/class/net)" "lo"
$C destroy $N-o >/dev/null
$C cron $N add '*/10 * * * * echo t >> /tmp/conc' >/dev/null
$C time $N set "2031-01-01 00:00:00" >/dev/null
$C time $N advance 1h >/dev/null & $C time $N advance 1h >/dev/null & wait
check "two 1h advances add up" "$($C exec $N -- date -u +%H:%M)" "02:00"
check "12 runs, none twice" "$($C exec $N -- sh -c 'wc -l < /tmp/conc')" "12"

echo "13. service control, cron next, dry run, inspect and log filters"
$C destroy $N >/dev/null 2>&1; $C create $N >/dev/null
$C service $N add web 'exec python3 -m http.server 8080' --ready 'curl -sf localhost:8080 >/dev/null' >/dev/null
check "status ready" "$($C service $N status web)" "web: ready"
$C service $N stop web >/dev/null
check "status after stop" "$($C service $N status web)" "web: not ready"
$C service $N start web >/dev/null
check "status after start" "$($C service $N status web)" "web: ready"
$C service $N restart web >/dev/null
check "status after restart" "$($C service $N status web)" "web: ready"
$C cron $N add '*/15 * * * * echo a' >/dev/null
$C cron $N add '@daily echo b' >/dev/null
$C time $N set "2032-01-01 00:00:00" >/dev/null
check "cron next" "$($C cron $N next 2 | cut -c1-19 | tr '\n' ' ')" "2032-01-01 00:15:00 2032-01-01 00:30:00 "
check "dry run" "$($C time $N advance 1d --dry-run | head -1 | grep -o '[0-9]* job runs')" "97 job runs"
check "dry run ran nothing" "$($C logs $N --summary)" "runs: 0  "
$C time $N advance 1d >/dev/null
check "logs --job" "$($C logs $N --job 3 | grep -c 'job#3')" "1"   # line 1 is the crontab header
check "logs --since 1h --json" "$($C logs $N --since 1h --json | wc -l | tr -d ' ')" "5"
check "inspect --json" "$($C inspect $N --json | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d["runs"]["total"], d["services"][0]["status"], d["jobs"][1]["next"])')" "97 ready 2032-01-03T00:00:00Z"
$C cron $N clear
$C cron $N add '0 0 3 1 * chronos-agent service stop web' >/dev/null
$C cron $N add '30 0 3 1 * curl -sf localhost:8080 >/dev/null' >/dev/null
$C cron $N add '0 6 3 1 * chronos-agent service start web' >/dev/null
$C time $N set "2033-01-01 00:00:00" >/dev/null
$C time $N advance 3d >/dev/null
check "outage: request failed while down" "$($C logs $N --job 3 --since 3d --json | python3 -c 'import sys,json;print([json.loads(l)["exit"] for l in sys.stdin])')" "[7]"
check "outage: service back afterwards" "$($C service $N status web)" "web: ready"
check "service log has requests" "$([ "$($C logs $N --service web | grep -c 'GET /')" -ge 1 ] && echo yes || echo no)" "yes"

echo "14. precise minutes, --frozen, and cleanup"
$C destroy $N >/dev/null 2>&1; $C create $N >/dev/null
$C cron $N add '* * * * * date -u +%S.%N | cut -c1-4 >> /tmp/precise' >/dev/null
$C time $N set "2034-01-01 00:00:00" >/dev/null
$C time $N advance 3m >/dev/null
check "jobs start on :00.0" "$($C exec $N -- sh -c 'sort -u /tmp/precise')" "00.0"
$C cron $N clear
$C cron $N add '* * * * * a=$(date +%s.%N); python3 -c "sum(range(3000000))"; b=$(date +%s.%N); [ "$a" = "$b" ] && echo same >> /tmp/fz; date -u +%S.%N >> /tmp/fz2' >/dev/null
$C time $N set "2034-01-02 00:00:00" >/dev/null
$C time $N advance 3m --frozen >/dev/null
check "frozen inside each job" "$($C exec $N -- sh -c 'wc -l < /tmp/fz')" "3"
check "frozen exactly on the minute" "$($C exec $N -- sh -c 'sort -u /tmp/fz2')" "00.000000000"
check "running again after --frozen" "$($C time $N now --json | python3 -c 'import sys,json;print(json.load(sys.stdin)["frozen"])')" "False"
$C snapshot $N one >/dev/null
$C destroy $N >/dev/null
check "destroy removes snapshots" "$(docker images "chronos-snap/$N" -q | wc -l | tr -d ' ')" "0"
$C create $N >/dev/null
$C snapshot $N two >/dev/null
$C destroy $N --keep-snapshots >/dev/null
check "--keep-snapshots keeps them" "$(docker images "chronos-snap/$N" -q | wc -l | tr -d ' ')" "1"
$C gc >/dev/null
check "gc removes orphaned snapshots" "$(docker images "chronos-snap/$N" -q | wc -l | tr -d ' ')" "0"

[ $fail = 0 ] && echo "ALL PASSED" || { echo "SOME TESTS FAILED"; exit 1; }
