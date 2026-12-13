# chronos

Linux sandboxes where you own the clock. Run anything inside (Postgres, Node, Python, your repo, your crons) and, from the outside, move time forward, read the logs and take snapshots.

Simulating 30 days of a `*/15` cron (2,880 runs) takes about 17 seconds. A full year with a daily job takes about a second.

## Install

You need Docker (Colima or Docker Desktop work on macOS).

```bash
git clone https://github.com/Molret/chronos ~/chronos
~/chronos/chronos install
chronos pull        # prebuilt image for amd64/arm64; or `chronos build` to build it locally
```

## For AI agents

Install the skill so any agent (Claude Code, Codex, Cursor, …) knows how to use chronos:

```bash
npx -y skills add Molret/chronos
```

## Usage

```bash
chronos create dev -- -v "$PWD:/work"        # mount your repo at /work (under $HOME on Colima)
chronos shell dev                             # a normal Linux (Debian)

chronos service dev add pg 'pg_ctlcluster $(ls /etc/postgresql) main start' \
  --ready "su postgres -c 'psql -tAc \"select 1\"'" \
  --stop 'pg_ctlcluster $(ls /etc/postgresql) main stop'     # restarted and awaited after restore
chronos cron dev add "*/15 * * * * cd /work && npm run sync"   # validated before it's saved

chronos cron dev next 5                       # upcoming runs

chronos time dev set "2027-01-01 00:00:00"    # UTC
chronos time dev advance 30d --dry-run        # what would run, without running it
chronos time dev advance 7d --frozen          # clock stopped during each minute's jobs: reproducible
chronos snapshot dev baseline                 # files, crons, services and the exact time
chronos time dev advance 7d                   # runs every cron minute in between
chronos time dev advance 30d --stop-on-error  # stop at the first failing minute (exit code 3)
chronos time dev advance 7d --until "test -f /work/done"

chronos logs dev --summary                    # runs per exit code
chronos logs dev --failed                     # failures only
chronos logs dev --json                       # one JSON object per run
chronos logs dev --since 6h --job 2           # filter by virtual time and job (ids from `cron ls`)
chronos logs dev --service pg                 # a service's own output
chronos inspect dev --json                    # time, jobs with next run, services, run counts

chronos service dev stop pg                   # simulate an outage by hand...
chronos service dev start pg                  # ...and recovery (waits for --ready)

chronos fork dev baseline dev-fix             # second sandbox from the same snapshot
chronos restore dev baseline                  # keeps the current sandbox if anything fails
chronos destroy dev                           # also deletes its snapshots (--keep-snapshots to keep them)
chronos gc                                    # leftover snapshots and containers
```

`chronos help` lists everything: `create --offline`, `cron remove|validate`, `snapshots rm`, `time now --json`, `version` and the rest.

## Simulating outages

Schedule them as crons with a fixed date, then advance through them:

```bash
chronos time dev set "2027-01-01 00:00:00"
chronos cron dev add "0 0 3 1 * chronos-agent service stop pg"    # Jan 3, 00:00: Postgres goes down
chronos cron dev add "0 6 3 1 * chronos-agent service start pg"   # Jan 3, 06:00: it comes back
chronos time dev advance 7d
chronos logs dev --summary
```

## How it works

- **Clock:** libfaketime is loaded into every process (`/etc/ld.so.preload`) and reads an offset from `/chronos/clock` on every call. Change the offset and every process sees it immediately, including ones that are already running.
- **Crons:** `chronos-agent` reads `/etc/chronos/crontab` (standard syntax, including `@daily` and `@hourly`). `advance` walks through each minute in order, moves the clock to each minute that has due jobs and runs them. That's why `advance 1d` runs a `*/15` job exactly 96 times, where a regular cron would run it once after a big jump.
- **Precise minutes.** The offset is stored with microsecond precision, so each minute's jobs start at `:00.0`.
- **`--frozen`** stops the clock for every process while each minute's jobs run, so two runs of the same experiment see exactly the same times. Jobs must not sleep or wait on timeouts in this mode (the clock doesn't move); the per-job timeout still applies.
- **The clock never moves backwards during `advance`.** If a job runs past the next scheduled minute, the next jobs run late, at the current time, and the log marks them `late`.
- **Concurrent commands are serialized.** Two agents advancing 1h at the same time end up 2h later, with no run done twice.
- **Without `advance`:** the clock keeps ticking on its own and crons fire in real time. If someone edits `/chronos/clock` by hand, the jump is logged but not replayed.
- **Snapshots:** `docker commit`, plus the exact virtual time. A sandbox started from a snapshot (`restore` or `fork`) restores that time first, then starts its services, then waits for their `--ready` checks. Memory isn't saved, so processes start fresh.
- **Safe restore:** the current sandbox is stopped and kept aside. If the restored one doesn't come up, it's put back.
- **Services** are started by the container's entrypoint, so they survive `chronos exec` exiting. libfaketime is compiled with chronos' settings as defaults, so it works even under launchers that wipe the environment (like `pg_ctlcluster`), and its shared memory is disabled, because it crashes processes forked by daemons.

## Known limits

- **Mounts on Colima:** only `$HOME` is shared with the VM by default. `create` warns if a mount comes up empty inside.
- **Files in mounts live on the host,** so `restore` doesn't roll them back, and forks of the same sandbox share them.
- **`--offline` means no network at all,** including package installs. Install what you need, snapshot, then `fork ... --offline`.
- **`--until` is checked after each minute that had runs,** not every minute.
- **Static binaries** (Go, musl/Alpine) don't see the virtual clock. That's why the image is Debian.
- **External APIs** live in real time (tokens, rate limits). Mock them if they matter.
- **Jobs run one after another** during `advance`. If a real job takes 5 s, 96 runs take about 8 minutes. Timeouts, set with `-e` on `create`: `CHRONOS_JOB_TIMEOUT` per job (300 s), `CHRONOS_READY_TIMEOUT` for services (120 s), `CHRONOS_CHECK_TIMEOUT` per check (10 s). On the host, `CHRONOS_BOOT_TIMEOUT` (120 s) bounds how long `create`/`restore`/`fork` wait for a sandbox to boot; if it doesn't, chronos prints the container state, its output, the agent log and the processes.
- **The monotonic clock jumps too.** Moving forward fires pending timeouts, like waking a laptop from sleep. `rewind` moves it backwards, so prefer `restore` to go back in time.
- **No exactly-once guarantee.** If chronos is killed in the middle of a minute, that minute's jobs may run again on the next `advance`.
- **Editing `/chronos/clock` by hand:** write a temp file and `mv` it into place. A plain overwrite can be read half-written.
- **libfaketime is built from a pinned upstream commit,** because the 0.9.10 package in Debian/Ubuntu breaks Python 3.11+ sleeps.
- **Services that daemonize** (like `pg_ctlcluster`) need `--stop`; otherwise `service stop` only stops the process chronos started.
- **After upgrading chronos, refresh the image** (`chronos pull` or `chronos build`). Snapshots from v0.1 don't boot on v0.2+.

## Tests

```bash
tests/run.sh
```

Covers precise minutes, `--frozen`, snapshot cleanup and `gc`, service stop/start/restart, `cron next`, `--dry-run`, `inspect` and log filters, plus the clock in new and running processes, cron replay, Python sleeps across jumps, job timeouts, Postgres as a service, a clock that never goes backwards, invalid crons, `--stop-on-error` and `--until`, leap years, a full simulated year, JSON logs, services booting at the restored time, forks, failed restores, `--offline` and concurrent advances.

## License

MIT
