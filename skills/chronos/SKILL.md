---
name: chronos
description: Test anything time-dependent (crons, syncs, expirations, retries, backlogs) in minutes instead of days, using chronos sandboxes with a controllable virtual clock. Use when you need to verify how code behaves after hours, days or weeks of operation, or to compare a fix against the original under the same simulated time.
---

# chronos

chronos gives you Linux sandboxes (Docker, Debian) where you own the clock. Everything inside sees the virtual time: `date`, Python, Node, Postgres, shell scripts. `advance` replays every cron minute in between, so a `*/15` job runs exactly 96 times per simulated day. A full year with a daily job takes about a second.

Use it to turn "this might break after a few days" into "I simulated 7 days, reproduced it N times, fixed it, and it no longer happens".

## Setup (once)

Requires Docker (Colima or Docker Desktop on macOS).

```bash
command -v chronos || {
  [ -d ~/chronos ] || git clone https://github.com/Molret/chronos ~/chronos
  ~/chronos/chronos install          # links into /usr/local/bin or ~/.local/bin
  export PATH="$HOME/.local/bin:$PATH"
}
chronos pull || chronos build       # prebuilt image, or build it locally
chronos version
```

If `chronos pull`/`build` fails because Docker isn't running, tell the user. Don't try to work around it.

## Core workflow

```bash
chronos create exp -- -v "$PWD:/work"           # mount under $HOME on Colima; create warns if the mount is empty
chronos exec exp -- sh -c 'cd /work && <install deps>'
chronos service exp add db "<start cmd>" --ready "<check cmd>"
chronos cron exp add "*/15 * * * * cd /work && <sync command>"   # rejected if invalid
chronos time exp set "2027-01-01 00:00:00"      # UTC; set it right before the snapshot
chronos snapshot exp baseline                   # files, crons, services and the exact time
chronos time exp advance 7d --dry-run           # how many runs: estimate the real cost first
chronos time exp advance 7d --stop-on-error     # exit code 3 = a job failed; the clock stays there
                                                # add --frozen when results must be identical across runs
chronos inspect exp --json                      # time, jobs with next run, services, run counts
chronos logs exp --summary                      # runs per exit code
chronos logs exp --json                         # one JSON object per run: at, started, job, cmd, exit, seconds, output
chronos logs exp --since 6h --job 2 --json      # narrow it down (job ids come from `cron ls`)
chronos exec exp -- <query the resulting state>
chronos destroy exp                             # always clean up (also deletes its snapshots)
```

## Comparing a fix against the original

Fork both sandboxes from the same snapshot, so they start from the same files, data and instant:

```bash
chronos fork exp baseline exp-fix               # same files, data, crons, services and time
chronos exec exp-fix -- <apply the fix>
chronos time exp advance 7d
chronos time exp-fix advance 7d
chronos logs exp --summary; chronos logs exp-fix --summary
chronos exec exp -- <query>; chronos exec exp-fix -- <same query>
chronos destroy exp-fix
```

Within one comparison, both sandboxes start from the same snapshot. If you need the same numbers when you rerun the whole experiment later, advance with `--frozen`: without it, a job's `now()` drifts a few milliseconds with real time, which can move an event across a minute boundary. In `--frozen` mode jobs must not sleep (the clock doesn't move while they run).

Mounted folders are shared between forks. Apply the fix inside the sandbox (or copy the project into it) instead of editing the shared mount.

## Postgres

```bash
chronos exec exp -- sh -c 'apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq postgresql'
chronos service exp add pg 'pg_ctlcluster $(ls /etc/postgresql) main start' \
  --ready "su postgres -c 'psql -tAc \"select 1\"'" \
  --stop 'pg_ctlcluster $(ls /etc/postgresql) main stop'
chronos exec exp -- su postgres -c "psql -c 'select now()'"   # virtual time
```

Ignore `could not change directory to "/root"` from `su postgres`; it's harmless. Services that daemonize, like this one, need `--stop`.

## Simulating outages

Schedule them as crons with a fixed date inside the simulated window, then advance through them:

```bash
chronos time exp set "2027-01-01 00:00:00"
chronos cron exp add "0 0 3 1 * chronos-agent service stop pg"    # Jan 3, 00:00: Postgres goes down
chronos cron exp add "0 6 3 1 * chronos-agent service start pg"   # Jan 3, 06:00: it comes back
chronos time exp advance 7d
```

Then check how the system recovered: `logs --summary`, `logs --since`, and the state you query. By hand: `chronos service exp stop|start|restart|status <svc>`.

## Commands

| Command | What it does |
|---|---|
| `chronos create <n> [--offline] [-- docker args]` | New sandbox. `--offline`: no network at all |
| `chronos fork <n> <tag> <new> [--offline]` | New sandbox from a snapshot |
| `chronos exec <n> -- <cmd>` | Run a command inside; returns its exit code |
| `chronos time <n> now [--json]` | Current virtual time |
| `chronos time <n> set "<YYYY-MM-DD HH:MM:SS>"` | Jump to a date, without running crons in between |
| `chronos time <n> advance <dur> [--dry-run] [--frozen] [--stop-on-error] [--until "<cmd>"] [--skip]` | Move forward running every due cron minute (`90s`, `15m`, `24h`, `7d`, `1d12h`) |
| `chronos time <n> rewind <dur>` / `reset` | Move back, or return to real time |
| `chronos cron <n> add "<5-field spec> <cmd>"` | Add a job; `@daily` and `@hourly` work |
| `chronos cron <n> ls` / `next [n]` / `remove <id>` / `validate` / `clear` | Manage jobs (ids come from `ls`) |
| `chronos service <n> add <svc> "<start>" [--ready "<check>"] [--stop "<stop>"]` | Long-running service, restarted after `restore`/`fork` |
| `chronos service <n> stop\|start\|restart\|status <svc>` | Control a service; `start` waits for `--ready` |
| `chronos logs <n> [-f\|--failed\|--summary]` | Job log with virtual timestamps |
| `chronos logs <n> [--since <dur>] [--job <id>] [--json]` / `--service <svc>` | Filtered runs, or a service's output |
| `chronos inspect <n> [--json]` | Time, jobs with next run, services, run counts |
| `chronos snapshot <n> <tag>` / `restore <n> <tag>` | Save, or safely go back to, files, crons, services and the exact time |
| `chronos snapshots <n> [rm <tag>]` | List or delete snapshots |
| `chronos destroy <n> [--keep-snapshots]` | Delete the sandbox and its snapshots |
| `chronos gc` | Remove snapshots and containers left behind by deleted sandboxes |

## Rules

- **Start long-running processes with `chronos service add`,** not with `exec ... &`. Services restart after `restore` and `fork`, and chronos waits for `--ready` before returning. Never load changes before that.
- **Isolate from production.**
  - Never mount production credentials or point a sandbox at production databases or APIs.
  - Use `--offline` when the experiment doesn't need the network: install what you need, snapshot, then `fork <n> <tag> <new> --offline`.
  - External APIs live in real time. Mock or stub them.
- **Late runs are flagged.** If a job runs longer than the gap to the next scheduled minute, the next jobs run late (the clock never goes backwards). Check `late` in the logs and the `started` field in JSON before drawing conclusions about timing.
- **Prefer `restore` over `rewind`** to go back in time.
- **Estimate the real cost first** with `advance <dur> --dry-run`. Jobs run one after another, so the real time is roughly runs × job duration. Timeouts, set with `-e` on `create`: `CHRONOS_JOB_TIMEOUT` (300 s), `CHRONOS_READY_TIMEOUT` (120 s).
- **Static binaries** (Go, musl/Alpine) don't see the virtual clock.
- **Report evidence, not guesses.**
  - Report the simulated span, the number of runs and the failures (`logs --summary` / `--json`), and the state you queried at the end.
  - Say if any run was `late`.
- **Clean up:** `chronos destroy` every sandbox you created (it deletes its snapshots too; snapshots are hundreds of MB each) unless the user asked to keep them.
- **If `create`, `restore` or `fork` reports "did not boot",** include its diagnostic output in your report: container state, agent log and processes.
