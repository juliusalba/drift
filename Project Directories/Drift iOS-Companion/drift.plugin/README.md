# Drift

Drift opens every screen of your React or SwiftUI app, saves a capture of each one, and records the console errors and failed requests it sees on that screen. A local dashboard shows the results and copies a ready-made fix prompt for Claude.

## Commands

| Command | What it does |
|---|---|
| `/drift:check` | Starts your dev server (or builds the iOS app), opens each route or screen, and writes `drift-reports/run-<id>/` with captures, `data.json` and `report.md`. |
| `/drift:dashboard` | Opens the dashboard for the current project at `http://127.0.0.1:4747`. `--stop` shuts it down. |
| `/drift:fix` | Fixes the problems from the latest check (visual code only). |
| `/drift:loop` | Repeats check and fix until the screens are clean. |
| `/drift:report` | Summarises the latest report. |
| `/drift:inspire`, `/drift:assets` | Design references and image assets for a screen. |

## The dashboard

- The latest check opens first, with a one-line verdict and a bar per screen.
- Screens with errors are listed first, each with its counts.
- Each screen opens in a side panel with its full capture and Console, Network and Problems tabs. **Copy fix prompt** puts the route, the errors and the capture path on your clipboard.
- **Run check** in the top bar starts a new check and shows its progress.
- A check that captured nothing says why and gives no score.

The dashboard installs and builds itself into `~/.cache/drift/dashboard-app` the first time it starts, which takes about a minute. It only listens on `127.0.0.1`.

## Requirements

Python 3 and Node. Web checks install Playwright into `~/.cache/drift/runtime` on first use, so your project doesn't need it. iOS checks need Xcode and `idb`.

## Install (local)

```bash
claude plugin marketplace add "<path to Drift iOS-Companion>"
claude plugin install drift@drift-local
```

## Today: what to work on next

`assistant/` turns Drift into a development assistant for the whole Mac. DriftBar's Today tab and the `/drift:today` command read the same files.

| Script | What it does | Calls Claude |
|---|---|---|
| `snapshot.py` | Collects jobs, Claude sessions, dev servers, repos, pull requests (every `gh` account) and the doctor's list into `~/.cache/drift/assistant/snapshot.json` | No |
| `prioritize.py` | Ranks up to 8 next steps from the snapshot, cached by a hash of it | Yes, one call |
| `run.py` | Starts a ranked item's brief as a headless session, reported through `job` | Yes, one session |
| `cleanup.py` | Plans cleanup (old jobs, landed worktrees, idle servers, old logs), and applies a step only when asked | No |
| `stats.py` | Numbers for the Activity window: totals, per day, per project, why jobs failed | No |
| `ledger.py` | The job history and Drift's own activity log | No |
| `today.py` | The entry point DriftBar uses: `refresh`, `cleanup-plan`, `show` | Through the scripts above |

Drift picks the Claude login the same way the `claude` shell wrapper does. Work inside a repo (checks, fixes, sessions, reruns) uses the nearest `.claude-account` file above it, where `default` means `~/.claude`, and `~/.claude-personal` when there is none. The Today ranking isn't tied to one repo, so it uses `claude_config_dir` in `~/.config/drift/config.json` (default `~/.claude-work`). API-billing variables are always removed. DriftBar takes a snapshot every 30 minutes and ranks again only when something changed and the last ranking is older than `auto_rank_minutes` (default 120).

### When a job fails

Jobs started with `job run <id> "<title>" -- <command>` keep their log, and `job-failure` reads the reason from it without a model: errors with file and line, failing tests, and a narrowed rerun. DriftBar shows that in a panel with three actions: open the log, rerun only what failed (`run.py --rerun-job`, no tokens), and fix with Claude (`run.py --fix-job`, a short brief built from the failure). Drift's own ranking calls skip user settings and skills (`--setting-sources ""`, `--disable-slash-commands`), and every session it starts stops at a token cap (`session_token_cap`, 500,000 fresh tokens). Every Drift call runs on a Claude subscription login, never an API key. The Activity window shows the tokens they used.

## Storage: what is using the disk

DriftBar's Storage tab lists what takes space on this Mac, largest first, with whether it is safe to delete. `assistant/storage.py scan` measures it (a few minutes, shown as the `drift-storage` job) and `assistant/storage.py delete <id>` deletes one item.

| Label | Meaning | Examples |
|---|---|---|
| Safe | Comes back by itself | Build output untouched for 2 days, Xcode DerivedData, package caches, half-deleted simulators, merged worktrees (branches kept) |
| Check first | Can be recreated, but something is lost | Simulators unused for 7 days (their test data) |
| Yours | Never deleted here, only shown in Finder | Google Drive folders kept on the Mac, Downloads, Xcode archives, worktrees with unmerged work |

Delete checks the item again first and skips any folder with a file written in the last 2 days, so a running build is never touched. The freed space is recorded in the Activity window. The same rules run unattended in `storage-guard` when free space drops below 150 GB.
