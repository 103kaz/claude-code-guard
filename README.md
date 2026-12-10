# code-guard

[日本語](README.ja.md)

A Claude Code plugin that adds a harness to stop dangerous operations.

- Guards: hooks that block a dangerous operation or ask the user first.
- Verify loop: runs the project's `.claude/verify.sh` before Claude finishes a turn. `/code-guard:setup-verify` creates it.
- Review: `/code-guard:review-loop` reviews the diff and fixes what it finds, and `/code-guard:doc-code-consistency` checks documentation against the code. A hook asks for the review before the first push of each commit.

The exact rules are in [docs/spec.md](docs/spec.md) (Japanese).

## Install

Run these in your shell, then start a new session:

```bash
claude plugin marketplace add https://github.com/103kaz/claude-code-guard.git
claude plugin install code-guard@claude-code-guard
```

- Requires bash 3.2+, `jq` and `perl`, on macOS or Linux.
- Steps for the desktop app, how to check the install, update and uninstall: [docs/setup.md](docs/setup.md).

## What is guarded

A decision is one of two. Block stops with exit 2, and approving does not let it through. Ask shows a confirmation to the user. Anything else passes.

### Core rules (cannot be turned off)

| Area | Block | Ask |
|---|---|---|
| Protected branches | push to `main` and the like | first push to an empty remote |
| Push shape | `--no-verify`, `--mirror`, deleting a protected branch | force push, deleting a remote branch or tag |
| Hook bypass | changing `core.hooksPath`, `commit --no-verify` | |
| Secrets | reading `.env`, `*.tfvars`, `*.pem`, `~/.ssh`, credentials | a command that builds a file name from a string |
| Harness | Bash writes to `~/.claude` settings and hooks, `.githooks` | Bash writes to `.claude/hooks`, `.github/workflows` |
| Fetched code | `curl ... \| sh` | `bash -c "$(curl ...)"`, `eval` |
| Deleting | `rm -r` on `/` or `~` | `git clean`, `reset --hard`, `branch -D`, `rm -r` |
| Machine settings | | `sudo`, `crontab`, `defaults write` |

- Protected branches are judged by branch name. A push to `main` in a scratch repository is blocked too; use a work branch to test pushing.
- Text that only appears in a commit message or PR body is not judged.
- The full list and the conditions are in [docs/spec.md](docs/spec.md).

### Other guards

- File tools: Read and Grep block secret files. Edit and Write block `*.tfvars` and `.git/config`, and ask for `~/.claude` and `.claude/settings*`.
- MCP tools: a name that means delete, deploy, publish, merge or write to a branch asks, and so does SQL that changes data. Writing to a protected branch blocks.
- Sandbox-excluded commands: chaining one from `sandbox.excludedCommands` with `&&` or `;` makes it fail, so it is blocked and Claude is told to run one command per call.
- PR titles: only when `pr_title_prefixes` is set, a title that does not start with such a prefix (`feat:` ...) is blocked.

### Packs

All on by default. Turn one off when its policy does not fit how you work. Secret reads stay blocked in the core when a pack is off.

| Pack | Main decisions |
|---|---|
| `github` | block: `gh repo delete`, `gh secret set`, `gh pr merge --admin`. ask: `gh pr merge`, `gh workflow run` |
| `terraform` | block: `destroy`, `-auto-approve`. ask: `apply` of a saved plan. An edited `.tf` file is formatted with `terraform fmt` |
| `gcp` | block: deleting disks or projects, printing Secret Manager values |
| `cloudflare` | block: `wrangler` deploy / delete / secret changes |

## Verify loop

When files changed during a turn and the project has `.claude/verify.sh`, the Stop hook runs it.

- On failure, the last 80 lines of output go back to Claude. After `verify_max_retry` failures (default 3) in one turn, the user is told and the turn ends.
- Without `.claude/verify.sh` the loop does not run. You are told so once per session.
- `/code-guard:setup-verify` creates the script.

A `verify.sh` from a cloned repository is someone else's code, so the loop runs it only while its content is the one you approved. Read it, then approve it in a terminal:

```bash
bash <plugin dir>/scripts/trust-verify.sh [project dir]
```

- It shows the whole file and its SHA-256, and approves only when you type `yes`. The approval ends when the file changes.
- Until you approve it, the script is not run, and you are told when the session opens and once at the end of a turn.
- It covers `verify.sh` itself, not the files it calls (`make`, `npm test`).
- To run the same check from pre-push or CI, see [docs/setup.md](docs/setup.md#calling-the-verify-check-from-pre-push-or-ci).

## Review and the push reminder

- `/code-guard:review-loop` reviews the branch diff, fixes what it finds and repeats until a lap finds nothing. Each lap runs the approved `.claude/verify.sh`.
- A hook on `git push` blocks the first push of each commit. After the review loop has run, the retry goes through. A commit at which Claude already called the review loop is not blocked (a slash command typed by the user does not count). This applies only to a line made of `cd <dir> &&` and plain pushes of the checked-out branch, with each word plain or quoted as a whole (a push whose branch name, the refspec, is quoted is still blocked); a commit added after the loop was called, including the commit of its fixes, is not covered by this. If the hook had already blocked the push before the loop ran, the commits of its fixes still go through once. The HEAD of the session's current directory is recorded, even if the loop was run on another repository. The rules are in the comment at the top of `scripts/pre-push-review.sh`.
- The option `pre_push_review` (default on) turns the reminder off. The skills are not affected.

## Moving from code-loops

The separate plugins code-loops (up to 0.3.8) and code-workflow have been part of code-guard since 0.8.0. Uninstall both, install `code-guard@claude-code-guard`, and set options such as `pre_push_review` again for it. The steps are in the 0.8.0 entry of [CHANGELOG.md](CHANGELOG.md). If an old one stays enabled, the same hook runs twice, so a warning appears when a session opens.

## Settings

Change them in the `/plugin` settings screen. Only user and managed settings are read; a project cannot override them.

| Key | Default | Meaning |
|---|---|---|
| `protected_branches` | `main`, `master` | branches that a push cannot reach (`*` works: `release/*`) |
| `confirm_push` | `false` | ask before a push to a work branch |
| `pre_push_review` | `true` | ask for the review before the first push of each commit |
| `pr_title_prefixes` | empty (off) | prefixes a PR title must start with (`feat`, `fix` ...) |
| `pack_github` / `pack_terraform` / `pack_gcp` / `pack_cloudflare` | `true` | turn a pack on or off |
| `verify_missing_notice` | `true` | tell once per session when `.claude/verify.sh` is missing |
| `verify_max_retry` | `3` | retries of the verify loop in one turn (1 to 10) |

## What it does not guarantee

- The guards read command strings and file paths. They are not a sandbox. The same operation routed through python or another interpreter is not stopped.
- The guards do not parse the shell. Shapes they cannot read are sent to a confirmation (ask) instead of being judged. See [Known limits](CHANGELOG.md#known-limits).
- Grep is stopped only when its `path` is a secret file. A directory search whose results include secret files cannot be stopped.
- The verify loop makes Claude fix failures. It is not enforcement: a turn can still end without running `verify.sh`.
- A repository can switch the plugin off. See the next section.

## When a repository switches the plugin off

`enabledPlugins` in the project's `.claude/settings.json` overrides the user's settings. A switched-off plugin runs no hooks, so code-guard cannot notice this itself, even when a cloned repository arrives with the setting.

How to register the SessionStart hook (`scripts/check-enabled.sh`) that warns about it: [docs/setup.md](docs/setup.md#when-a-repository-switches-the-plugin-off).

## Tested versions

Developed against Claude Code 2.1.293. The hook option `onFailure: "block"` needs 2.1.295 or later and was checked on 2.1.306; on older versions the key is ignored and the exit code decides. Details are in the section "決めていないこと" of [docs/spec.md](docs/spec.md). Using it with the sandbox: [docs/setup.md](docs/setup.md#using-it-with-the-sandbox).

## Development

Tests are the `test-*.sh` files in `tests/`. The list and how to run them are in [.claude/CLAUDE.md](.claude/CLAUDE.md). When you change a guard decision, add the case to `tests/test-guard.sh` first.

## License

MIT
