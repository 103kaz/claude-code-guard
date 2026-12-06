# code-guard

[日本語](README.ja.md)

A Claude Code plugin that adds a harness to stop dangerous operations.

- Guards: hooks that block a dangerous operation or ask the user first.
- Verify loop: runs the project's `.claude/verify.sh` before Claude finishes a turn. `/code-guard:setup-verify` creates it.
- Review: `/code-guard:review-loop` reviews the diff and fixes what it finds, and `/code-guard:doc-code-consistency` checks documentation against the code. A hook asks for the review before the first push of each commit.

Since 0.8.0 this includes what the separate code-loops plugin (up to 0.3.8) did. See [Moving from code-loops](#moving-from-code-loops).

The exact rules are in [docs/spec.md](docs/spec.md) (Japanese).

## Install

Run these in your shell, then start a new session:

```bash
claude plugin marketplace add https://github.com/103kaz/claude-code-guard.git
claude plugin install code-guard@claude-code-guard
```

- Requires bash 3.2+, `jq` and `perl`, on macOS or Linux. Windows is not supported.
- If `jq` or `perl` is missing, the guards block everything they cover and say how to install the tool. A SessionStart hook names it too.
- Steps for the terminal and the desktop app, how to check the install, update and uninstall: [docs/setup.md](docs/setup.md).

## What is guarded

Each decision is one of three.

| Decision | Effect |
|---|---|
| block | stops with exit 2; approving does not let it through |
| ask | shows a confirmation to the user |
| pass | anything else |

### Core rules (cannot be turned off)

| Area | Block | Ask |
|---|---|---|
| Protected branches | push to a protected branch, a lone `:` or a wildcard refspec | first push to an empty remote |
| Push shape | `--no-verify`, `--mirror`, `--prune`, `--all`, deleting a protected branch or one whose name cannot be read | force push, deleting a remote branch or tag (`--delete` / `-d` / `:ref`), every work-branch push when `confirm_push` is on |
| Hook bypass | changing `core.hooksPath`, `git -c`, alias / include settings, `commit --no-verify` | |
| Secrets | `.env`, `*.tfvars`, `*.tfstate`, `*.pem`, `*.key`, `~/.ssh`, CLI and git credentials, keychain values, `gitleaks dir` | a command substitution that builds a string (`cat $(printf .e%snv)`) |
| Harness | Bash writes to `~/.claude` settings and hooks, `.claude/settings*`, `.githooks`, `.git/config`, `.git/hooks` | Bash writes to `.claude/hooks`, `.claude/verify.sh`, `.github/workflows` |
| Fetched code | `curl` / `wget` piped to a shell or an interpreter | process substitution, `bash -c "$(curl ...)"`, `eval` |
| Deleting | `rm -r` on `/` or `~` | `rm -r` outside build directories, `git clean`, `reset --hard`, `restore`, `stash drop`, `branch -D`, `xargs rm`, `find -delete` |
| Machine settings | | `sudo`, `launchctl` registration, `crontab`, `defaults write` |

- Protected branches are judged by branch name. A push to `main` in a scratch repository is blocked too; use a work branch to test pushing.
- Text that only appears in a commit message or PR body is not judged, unless the command also contains `bash -c`, `eval` or python.
- Commands that only search or print (`grep`, `echo` ...) do not read quoted text as a push. The conditions are in "Core rules" of [docs/spec.md](docs/spec.md).
- The full list for each area is in the spec's tables.

### Other guards

| Target | What it does |
|---|---|
| File tools | Read and Grep block secret files. Edit and Write block `*.tfvars` and `.git/config` and similar, and ask for `~/.claude`, `.claude/settings*` and similar |
| MCP tools | A tool whose name means delete, deploy, publish, change a secret, merge or write to a branch asks. Writing to a protected branch blocks. SQL that changes data asks |
| Sandbox-excluded commands | Chaining a command from `sandbox.excludedCommands` with `&&`, `;` and the like makes it run inside the sandbox and fail, so it is blocked and Claude is told to run one command per call |
| PR titles | Only when `pr_title_prefixes` is set: `gh pr create` / `gh pr edit` with a title that does not start with such a prefix (`feat:` ...) is blocked |

### Packs

All on by default. Turn one off when its policy does not fit how you work. Secret reads stay blocked in the core when a pack is off.

| Pack | Decisions |
|---|---|
| `github` | block: `gh secret set/delete`, `gh repo delete`, `gh release delete`, `gh pr merge --admin/--auto`, changing `gh api` calls. ask: `gh pr merge`, `gh workflow run`, `gh release create` |
| `terraform` | block: `destroy`, `import`, `taint`, state changes, `-auto-approve`. ask: `apply` of a saved plan. Runs `terraform fmt` after a `.tf` file is edited |
| `gcp` | block: deleting disks, instances, projects, storage, `gsutil rm/rb`, printing Secret Manager values |
| `cloudflare` | block: `wrangler` deploy / delete / rollback / secret changes |

## Verify loop

When files changed during a turn and the project has `.claude/verify.sh`, the Stop hook runs it.

- On failure, the last 80 lines of output go back to Claude. After `verify_max_retry` failures (default 3) in one turn, the user is told and the turn ends.
- Without `.claude/verify.sh` the loop does not run. You are told so once per session.
- `/code-guard:setup-verify` creates the script. It looks at your build files, proposes a fast lint and test, and writes it only after you agree.

### Approval

A `verify.sh` from a cloned repository is someone else's code, so the loop runs it only while its content is the one you approved. Read it, then approve it in a terminal:

```bash
bash <plugin dir>/scripts/trust-verify.sh [project dir]
```

- It shows the whole file and its SHA-256, and approves only when you type `yes`.
- The approval is kept per project under `~/.claude/code-guard/verify-trust/` and ends when the file changes.
- Until you approve it, the script is not run, and you are told when the session opens and once at the end of a turn.
- It covers `verify.sh` itself, not the files it calls (`make`, `npm test`).

### Calling it from pre-push or CI

To run the same check from `.githooks/pre-push` or CI, keep `.claude/verify.sh` as a thin entry and put the check in `scripts/verify.sh`:

```bash
#!/bin/bash
exec "${CLAUDE_PROJECT_DIR:-.}/scripts/verify.sh"
```

If `scripts/verify.sh` changes after you approved the entry, it runs without a new confirmation. Use this only in repositories whose content you trust. In a cloned repository, write the check directly in `.claude/verify.sh`.

## Review and the push reminder

- `/code-guard:review-loop` reviews the branch diff, fixes what it finds and repeats until a lap finds nothing. Each lap runs the approved `.claude/verify.sh`.
- A hook on `git push` blocks the first push of each commit. After the review loop has run, the retry goes through. Commits that the loop's fixes add go through once on the same push. The rules are in the comment at the top of `scripts/pre-push-review.sh`.
- A push to a protected branch and `confirm_push` are judged separately. If any of them stops the push, it does not run.
- The option `pre_push_review` (default on) turns the reminder off. The skills are not affected.

## Moving from code-loops

code-loops (0.3.8 and earlier) and code-workflow are closed.

1. Uninstall both.
2. Install `code-guard@claude-code-guard`.
3. Use `/code-guard:review-loop` instead of `/code-loops:review-loop`.
4. Settings are stored per plugin id, so set `pre_push_review` and the other options again for `code-guard@claude-code-guard`.

If an old code-loops or code-workflow stays enabled, the same hook runs twice. A SessionStart hook warns about it. `claude plugin list` shows what is installed.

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
- The guards do not parse the shell. Shapes they cannot read (a command name split by quotes, a `git push` argument built by expansion ...) are sent to a confirmation (ask) instead of being judged. See [Known limits](CHANGELOG.md#known-limits).
- Grep is stopped only when its `path` is a secret file. A directory search whose results include secret files cannot be stopped.
- The verify loop makes Claude fix failures. It is not enforcement: a turn can still end without running `verify.sh`.
- The hook input format and the plugin mechanism can change between Claude Code versions. See [Tested versions](#tested-versions).
- A repository can switch the plugin off. See the next section.

## When a repository switches the plugin off

`enabledPlugins` in the project's `.claude/settings.json` overrides the user's settings. Claude's own edits to that file are stopped, but a setting that arrived with a cloned repository is not. A switched-off plugin runs no hooks, so code-guard cannot notice this itself.

To notice, register `scripts/check-enabled.sh` as a SessionStart hook in your own settings. It warns (it does not block) only in one of these cases:

- the project's settings turn `code-guard@...` off and no other enabled `code-guard@...` remains
- the project's settings set `disableAllHooks` to true

To register it:

1. Copy `scripts/check-enabled.sh` to `~/.claude/hooks/code-guard-check-enabled.sh`.
2. Add this to `~/.claude/settings.json`:

```json
{
  "hooks": {
    "SessionStart": [
      { "hooks": [ { "type": "command", "command": "bash \"$HOME/.claude/hooks/code-guard-check-enabled.sh\"" } ] }
    ]
  }
}
```

- Claude cannot write to `~/.claude`, so do this yourself. It needs `jq`.
- It reads only the project's two settings files, not managed settings. To make the setting impossible to override, put `enabledPlugins` in managed settings.

## Using it with the sandbox

The sandbox limits writes and network at the OS level; code-guard stops operations by what they mean. They do different jobs, so they work together. A plugin cannot configure the sandbox, so put it in your own settings:

```json
{
  "sandbox": {
    "enabled": true,
    "allowUnsandboxedCommands": false,
    "excludedCommands": ["gh pr *", "gh issue *", "gh api *", "gh run *", "gh auth status"],
    "network": { "allowedDomains": ["github.com"] }
  }
}
```

- Whether a remote is empty is decided with `git ls-remote`. If the remote host is not in `allowedDomains`, it fails and the guard blocks.
- Adjust `excludedCommands` to the `gh` subcommands you use. A pattern matches only at the start of a command. A compound command such as `cd x && gh pr view` runs inside the sandbox, so run an excluded command on its own.
- Checked with Claude Code 2.1.293 and the settings above.

## Token cost

It is built not to eat context.

- The guards and the hook that records the start of a turn print nothing when they pass. Only a block or an ask adds a few lines.
- The only thing always in a session is the one-line description of the skill `/code-guard:setup-verify`. Its steps load only when it runs.
- A failing `verify.sh` returns at most 80 lines and 6000 bytes. Keep `verify.sh` quiet on success and fast.

## Tested versions

Developed against Claude Code 2.1.293. The hooks set `onFailure: "block"`, which Claude Code 2.1.295 and later support. It was checked on 2.1.306 with `tests/manual-check-onfailure.sh`.

- When a PreToolUse hook exits 1, times out or cannot start, the tool call is stopped.
- 2.1.295 to 2.1.305 were not tried. On older versions the key is ignored and the exit code decides.

## Development

```bash
bash tests/test-guard.sh    # guards, packs, settings (checks run in parallel; GUARD_TEST_JOBS sets the number, at most 8)
bash tests/test-verify.sh   # verify loop
bash tests/test-check-deps.sh  # dependency check at session start
bash tests/test-check-enabled.sh  # warning when a project switches the plugin off
bash tests/test-chain.sh  # chaining to a sandbox-excluded command
bash tests/test-pr-title.sh  # PR title prefixes
bash tests/test-defaults.sh  # plugin.json defaults match the hooks' defaults
bash tests/test-pre-push-review.sh  # the pre-push review hook
bash tests/test-check-legacy.sh  # warning when an old plugin is still enabled
bash tests/manual-check-onfailure.sh  # needs a logged-in claude; not run by CI
bash tests/manual-check-multiple.sh  # needs a logged-in claude; not run by CI
```

When you change a guard decision, add the case to `tests/test-guard.sh` first.

## License

MIT
