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
  git clone https://github.com/Molret/chronos ~/chronos
  ln -sf ~/chronos/chronos /usr/local/bin/chronos 2>/dev/null || export PATH="$HOME/chronos:$PATH"
}
chronos build
```

If `chronos build` fails because Docker isn't running, tell the user. Don't try to work around it.

## Core workflow

```bash
chronos create exp -- -v "$PWD:/work"           # mount the project at /work
chronos exec exp -- sh -c 'cd /work && <install deps>'
chronos time exp set "2027-01-01 00:00:00"      # UTC, deterministic start
chronos cron exp add "*/15 * * * * cd /work && <sync command>"
chronos snapshot exp baseline                   # so you can repeat the experiment
chronos time exp advance 7d                     # replays every due cron run, in order
chronos logs exp                                # virtual timestamp, exit code, output per run
chronos exec exp -- <query the resulting state>
chronos destroy exp                             # always clean up
```

To compare a fix against the original: `chronos restore exp baseline`, apply the change, run the same `advance`, then compare the logs and state.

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
| `chronos logs <n> [-f]` | Job log with virtual timestamps |
| `chronos snapshot <n> <tag>` / `restore <n> <tag>` | Save or restore files and clock (processes restart) |
| `chronos destroy <n>` | Delete the sandbox |

## Rules

- **Long-running services** (Postgres, Redis, workers) are started inside with `chronos exec <n> -- sh -c '<start> &'`, and must be started again after `restore`.
- **Prefer `restore` over `rewind`** to go back in time. The monotonic clock jumps too, and going backwards can stretch pending sleeps.
- **Real time cost:** jobs run sequentially during `advance`, so the real time is runs × job duration. Estimate it before advancing 30 days with a slow job. Per-job timeout: `-e CHRONOS_JOB_TIMEOUT=<s>` on `create` (default 300).
- **Outside the virtual clock:**
  - External APIs live in real time. Mock or stub them, and never point a sandbox at production credentials or databases.
  - Static binaries (Go, musl/Alpine) don't see the virtual clock.
- **Report evidence, not guesses:** simulated span, number of runs, failures from `chronos logs`, and the state you queried at the end.
- **Clean up:** `chronos destroy` every sandbox you created, unless the user asked to keep it.
