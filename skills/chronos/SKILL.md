---
name: chronos
description: Test anything time-dependent (crons, syncs, expirations, retries, backlogs) in minutes instead of days, using chronos sandboxes with a controllable virtual clock. Use when you need to verify how code behaves after hours, days or weeks of operation.
---

# chronos

chronos gives you Linux sandboxes (Docker, Debian) where you own the clock. Everything inside sees the virtual time: `date`, Python, Node, Postgres, shell scripts. `advance` replays every cron minute in between, so a `*/15` job runs exactly 96 times per simulated day.

Use it to turn "this might break after a few days" into "I simulated 7 days, reproduced it N times, fixed it, and it no longer happens".

## Setup (once)

Requires Docker (Colima or Docker Desktop on macOS).

```bash
command -v chronos || {
  [ -d ~/chronos ] || git clone https://github.com/Molret/chronos ~/chronos
  ~/chronos/chronos install          # links into /usr/local/bin or ~/.local/bin
  export PATH="$HOME/.local/bin:$PATH"
}
chronos build
```

If `chronos build` fails because Docker isn't running, tell the user. Don't try to work around it.

## Core workflow

```bash
chronos create exp -- -v "$PWD:/work"           # mount the project at /work (must be under $HOME on Colima)
chronos exec exp -- sh -c 'cd /work && <install deps>'
chronos service exp add db "<start cmd>" --ready "<check cmd>"   # long-running services
chronos cron exp add "*/15 * * * * cd /work && <sync command>"
chronos time exp set "2027-01-01 00:00:00"      # UTC; set it right before the snapshot
chronos snapshot exp baseline                   # saves files, crons, services and the exact time
chronos time exp advance 7d                     # replays every due cron run, in order
chronos logs exp --summary                      # runs per exit code; --failed shows only failures
chronos exec exp -- <query the resulting state>
chronos destroy exp                             # always clean up
```

To compare a fix against the original: `chronos restore exp baseline` (same mounts, exact time, services restarted and ready), apply the change, run the same `advance`, then compare the summaries and the state.

## Postgres

```bash
chronos exec exp -- sh -c 'apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq postgresql'
chronos service exp add pg 'pg_ctlcluster $(ls /etc/postgresql) main start' \
  --ready "su postgres -c 'psql -tAc \"select 1\"'"
chronos exec exp -- su postgres -c "psql -c 'select now()'"   # virtual time
```

Start services with `chronos service add`, not with `chronos exec -- ... &`: services are restarted after `restore`, and chronos waits until `--ready` passes before returning.

## Commands

| Command | What it does |
|---|---|
| `chronos create <n> [-- docker args]` | New sandbox. Pass `-v`, `-p` or `-e` after `--` |
| `chronos exec <n> -- <cmd>` | Run a command inside |
| `chronos shell <n>` | Interactive bash (humans only) |
| `chronos time <n> now` | Current virtual time and offset |
| `chronos time <n> set "<YYYY-MM-DD HH:MM:SS>"` | Jump to a date, without running crons in between |
| `chronos time <n> advance <dur>` | Move forward and run every due cron minute (`90s`, `15m`, `24h`, `7d`, `1d12h`) |
| `chronos time <n> advance <dur> --skip` | Move forward without running crons |
| `chronos time <n> rewind <dur>` / `reset` | Move back, or return to real time |
| `chronos cron <n> add "<5-field spec> <cmd>"` | Add a job. `@daily` and `@hourly` work |
| `chronos cron <n> ls` / `clear` | List or remove jobs |
| `chronos service <n> add <svc> "<start>" [--ready "<check>"]` | Long-running service, restarted after `restore` |
| `chronos logs <n> [-f\|--failed\|--summary]` | Job log with virtual timestamps, failures only, or counts per exit code |
| `chronos snapshot <n> <tag>` / `restore <n> <tag>` | Save or restore files, exact time and services, with the same mounts |
| `chronos destroy <n>` | Delete the sandbox |

## Rules

- **Files you write inside a mount live on the host**, not in the snapshot. A restore doesn't bring back their previous content. Keep experiment state inside the sandbox (or in the database).
- **Never load changes before `--ready` passes.** `chronos service add` and `chronos restore` already wait for it.
- **Prefer `restore` over `rewind`** to go back in time. The monotonic clock jumps too, and going backwards can stretch pending sleeps.
- **Real time cost:** jobs run sequentially during `advance`, so the real time is runs × job duration. Estimate it before advancing 30 days with a slow job. Per-job timeout: `-e CHRONOS_JOB_TIMEOUT=<s>` on `create` (default 300).
- **Outside the virtual clock:**
  - External APIs live in real time. Mock or stub them, and never point a sandbox at production credentials or databases.
  - Static binaries (Go, musl/Alpine) don't see the virtual clock.
- **Report evidence, not guesses:** simulated span, number of runs, failures from `chronos logs`, and the state you queried at the end.
- **Clean up:** `chronos destroy` every sandbox you created, unless the user asked to keep it.
