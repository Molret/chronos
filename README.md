# chronos

Linux sandboxes where you own the clock. Run anything inside (Postgres, Node, Python, your repo, your crons) and, from the outside, move time forward, read the logs and take snapshots.

Simulating 30 days of a `*/15` cron (2,880 runs) takes about 17 seconds.

## Install

You need Docker (Colima or Docker Desktop work on macOS).

```bash
git clone https://github.com/Molret/chronos ~/chronos
ln -s ~/chronos/chronos /usr/local/bin/chronos
chronos build
```

## For AI agents

Install the skill so any agent (Claude Code, Codex, Cursor, …) knows how to use chronos:

```bash
npx skills add Molret/chronos -y
```

## Usage

```bash
chronos create dev -- -v "$PWD:/work"        # mount your repo at /work
chronos shell dev                             # a normal Linux (Debian)

chronos time dev set "2027-01-01 00:00:00"    # UTC
chronos cron dev add "*/15 * * * * cd /work && npm run sync"
chronos time dev advance 7d                   # runs every cron minute in between
chronos logs dev                              # what ran, when (virtual time), exit code and output

chronos snapshot dev before
chronos restore dev before
chronos destroy dev
```

`chronos help` lists the rest (`advance --skip`, `rewind`, `reset`, `exec`, `cron ls|edit|clear`).

## How it works

- **Clock:** libfaketime is loaded into every process (`/etc/ld.so.preload`) and reads an offset from `/chronos/clock` on every call. Change the offset and every process sees it immediately, including ones that are already running.
- **Crons:** `chronos-agent` reads `/etc/chronos/crontab` (standard syntax, including `@daily` and `@hourly`). `advance` walks through each minute in order, pins the clock to it and runs the jobs that are due. That's why `advance 1d` runs a `*/15` job exactly 96 times, where a regular cron would run it once after a big jump.
- **Without `advance`:** the clock keeps ticking on its own and crons fire in real time. If someone edits `/chronos/clock` by hand, the jump is logged but not replayed.
- **Snapshots:** `docker commit`. They keep files and the clock, not memory, so processes start fresh after a restore.

## Known limits

- **Static binaries** (Go, musl/Alpine) don't see the virtual clock. That's why the image is Debian.
- **External APIs** live in real time (tokens, rate limits). Mock them if they matter.
- **Jobs run one after another** during `advance`. If a real job takes 5 s, 96 runs take about 8 minutes. Per-job timeout: `-e CHRONOS_JOB_TIMEOUT=300` on `create` (default 300 s).
- **The monotonic clock jumps too.** Moving forward fires pending timeouts, like waking a laptop from sleep. `rewind` moves it backwards, so prefer `restore` to go back in time.
- **Editing `/chronos/clock` by hand:** write a temp file and `mv` it into place. A plain overwrite can be read half-written.
- **libfaketime is built from a pinned upstream commit,** because the 0.9.10 package in Debian/Ubuntu breaks Python 3.11+ sleeps.
- **Don't set `FAKETIME_DONT_FAKE_MONOTONIC`:** with it, Python 3.11+ `time.sleep` fails with EINVAL.

## Tests

```bash
tests/run.sh
```

Covers the clock in new and already-running processes, the 96 runs, daily and weekly crons over 30 days, Python sleeps across jumps, job timeouts and snapshot/restore.
