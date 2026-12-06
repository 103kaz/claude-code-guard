# code-guard

[日本語](README.ja.md)

A Claude Code plugin that builds a harness into your project. The harness is hooks that stop dangerous operations. A verify loop runs your project's checks before Claude finishes a turn, and `/code-guard:setup-verify` creates the script it runs. `/code-guard:review-loop` reviews the branch diff and fixes what it finds, `/code-guard:doc-code-consistency` checks documentation against the code, and a hook asks for the review before the first push of each commit. Since 0.8.0 this includes what the separate code-loops plugin (up to 0.3.8) did; see [Moving from code-loops](#moving-from-code-loops).

## What it does not guarantee

- The guards read command strings and file paths. They are not a sandbox. The same operation routed through python or another interpreter is not stopped.
- The guards do not parse the shell. Shapes they cannot read (a quoted or split command name or subcommand, a `git push` argument built from quotes or expansions, a line continuation inside a guarded command, an odd heredoc marker) are sent to a confirmation (ask) instead of being judged. See [Known limits](CHANGELOG.md#known-limits).
- Grep is stopped only when its `path` is a secret file. A directory search whose results include secret files cannot be stopped.
- The verify loop makes Claude fix failures. It is not enforcement: a turn can still end without running `verify.sh`.
- The hook input format and the plugin mechanism can change between Claude Code versions. See [Tested versions](#tested-versions).
- A repository can switch the plugin off: `enabledPlugins` in the project's `.claude/settings.json` overrides the user's settings. Claude's own edits to those files are stopped (asked or blocked), but a setting that arrived with a cloned repository is not. The plugin cannot detect this itself (a switched-off plugin runs no hooks); see [When a repository switches the plugin off](#when-a-repository-switches-the-plugin-off).

## Review loop and push reminder

- `/code-guard:review-loop` reviews the branch diff, fixes what it finds and repeats until a lap finds nothing. Each lap it runs `.claude/verify.sh` through `scripts/verify-loop.sh run`, only once you approved the script (see [Verify loop](#verify-loop)); a missing or unapproved script is reported, not run. `/code-guard:doc-code-consistency` checks the documentation against the code.
- A hook on `git push` blocks the first push of each commit and lets the retry through once the review loop has run after the block. Commits that the loop's fixes add on top of the blocked one go through once on the same push. The rules are in the comment at the top of `scripts/pre-push-review.sh`. The guards decide independently: a push to a protected branch is still blocked, and `confirm_push` still asks. If either blocks, the push does not run.
- The option `pre_push_review` (default on) turns the push reminder off for a user whose own rule already asks for the review before a push. The skills are not affected. When the project has no `.claude/verify.sh`, the block message says so.
- The verify loop runs `.claude/verify.sh` only after you approved its content. Until then the script is skipped, and you are told when a session opens and once per session at the end of a turn. The verify loop runs only at the end of a turn in which files changed.

## Moving from code-loops

code-loops (0.3.8 and earlier) and code-workflow (which only depended on code-guard and code-loops) are closed. Uninstall them, install `code-guard@claude-code-guard`, and use `/code-guard:review-loop` instead of `/code-loops:review-loop`. Settings are stored per plugin id, so set `pre_push_review` and the other options again for `code-guard@claude-code-guard`. Two copies of the same hook (an old code-loops still enabled) run twice; a SessionStart hook warns when `code-loops@...` or `code-workflow@...` is still enabled, and `claude plugin list` shows what is installed.

## Install

See [docs/setup.md](docs/setup.md) for the terminal and the desktop app, how to check the install, settings, update and uninstall. In short, run these in your shell, then start a new session:

```bash
claude plugin marketplace add https://github.com/103kaz/claude-code-guard.git
claude plugin install code-guard@claude-code-guard
```

Requires bash 3.2+, `jq` and `perl`, on macOS or Linux. Windows is not supported. If `jq` or `perl` is missing, the guards block everything they cover and say how to install the tool. A SessionStart hook also names the missing tool when a session opens (silent when both are present).

## What is guarded

Each decision is one of: **block** (exit 2, cannot be approved), **ask** (a confirmation to the user), or pass.

### Core rules (cannot be turned off)

| Area | Block | Ask |
|---|---|---|
| Protected branches | push to a protected branch (a bare `git push` on one, `heads/main`, and a repository reached through `cd` or `GIT_DIR=` included), a lone `:` or a wildcard refspec | first push to an empty remote |
| Push shape | `--no-verify`, `--mirror`, `--prune`, `--all`, deleting a protected branch or one whose name cannot be read | force push (`+ref` included), deleting a remote branch or tag (`--delete` / `-d` / `:ref`), every work-branch push when `confirm_push` is on |
| Hook bypass | `core.hooksPath`, `git -c`, `--config-env`, `GIT_CONFIG_*`, alias / include settings, removing the core / alias / include section, git with `HOME=` / `XDG_CONFIG_HOME=`, writes to `~/.gitconfig` / `~/.config/git/config`, `--no-verify` on commit / merge (`commit -n`) | |
| Secrets | `.env` / `.env.*` (samples excluded), `*.tfvars`, `*.tfstate`, `*token*.txt`, `*.pem`, `*.key`, `~/.ssh`, signing assets, service account keys, CLI credentials, git credentials (`~/.git-credentials`, `git credential fill`), keychain values, `gitleaks dir` / `gitleaks directory` / `gitleaks file` / `gitleaks detect --no-git` (they read gitignored secret files; `gitleaks git --redact` scans commits only). Names after `<`, `rev:` and `--opt=` (except terraform's `-var-file=`), and globs or braces that expand to one (`.en?`, `.e{n,x}v`) are included. Names are matched without case (`.ENV`) | a command substitution that builds a string (`cat $(printf .e%snv)`) |
| Harness | Bash writes to `~/.claude` settings / hooks / plugins (and the same under `CLAUDE_CONFIG_DIR` when it is set), `.claude/settings*`, `.githooks`, `.git/config`, `.git/hooks` (submodules under `.git/modules/` included). Writes are redirects, `sed` / `perl` / `ruby -i`, `awk -i inplace`, file commands, `dd`, `rsync`, `curl -o`, `wget -O`, and `git checkout` / `restore` / `apply` / `am`; relative paths after `cd` count. Only the write target is judged, so reading a protected path (`cp ~/.claude/settings.json .`) is not blocked | Bash writes to `.claude/hooks`, `.claude/verify.sh`, `.github/workflows` |
| Fetched code | `curl` / `wget` piped to a shell (`/bin/sh`, `env bash` ..., at any later stage) or an interpreter (`python3`, `perl`, `node` ...; right after `curl`, or later when it reads its program from stdin) | process substitution, `bash -c "$(curl ...)"`, `eval` |
| Deleting | `rm -r` on `/` or `~` (after `--` and long options too) | `rm -r` outside build directories, `git clean`, `reset --hard`, `restore`, `checkout [<rev>] --`, `stash drop`, `branch -D`, `xargs rm`, `find -delete` / `-exec rm` |
| Machine settings | | `sudo`, `launchctl` registration, `crontab`, `defaults write` |

Protected branches are judged by branch name, not by whether the repository is a throwaway. A push to `main` in a scratch repository is blocked too, unless it is a first push (no force, no remote-tracking branch yet) to a reachable, empty remote; that one asks. To test pushing, use a work branch.

Text that only appears in a commit message or PR body (`-m`, `--body`, heredoc) is not judged, unless the command also contains `bash -c`, `eval`, python and similar. A `$(...)` or backtick inside a double-quoted value or an unquoted heredoc runs, so it is judged. The `git push` refspec rules (`:`, a lone `:`, wildcards, brace expansion) judge the text with its quotes stripped, so a command that only searches for or prints such text (`grep -n "git push *" f`) would read like a push. When the whole command is made of `grep`, `egrep`, `fgrep`, `rg`, `ag`, `echo`, `printf`, `head`, `tail`, `wc`, `ls` and `cat` segments joined by `&&`, `||`, `;` and `|`, and every argument is a plain word or a quoted string without `$`, a backtick or a backslash before `$`, a backtick, `"` or `\`, its quoted strings are not read. A word that starts with a dash (an option) must be an unquoted cluster of short options such as `-n` or `-rn`: long options and quoted ones are not accepted, because some options of `rg` and `ag` run a program (`--pre`, `--pager`, their abbreviations, or `--p'r'e`, which the shell turns into `--pre`). Any other command, including one with `$(...)`, `<(...)`, a `#`, a newline, a redirect, an option that runs a program (`--pre`, `--pager`) or any other command, is judged as before. An unquoted mention (`echo git push *`) is still judged. When a shell reads its program from standard input (`echo "git push origin main" | bash`, `| sh -s`, `| source /dev/stdin`, `bash <<< "..."`), the quoted strings are run, so the git rules read them as command lines.

### File tools (`guard-file.sh`)

Plugins cannot ship permission rules, so these live in a hook.

| Tool | Block | Ask |
|---|---|---|
| Read, Grep | secret files (same patterns as the core secret rules) | |
| Edit, Write, MultiEdit, NotebookEdit | `*.tfvars`, `.git/config`, `.git/hooks`, `~/.gitconfig`, `~/.config/git/config` | `~/.claude`, `CLAUDE_CONFIG_DIR` when set, `.claude/settings*`, `.claude/hooks`, `.claude/verify.sh`, `.githooks`, `.github/workflows` |

### MCP tools (`guard-mcp.sh`)

A tool whose name contains `delete`, `destroy`, `drop`, `purge`, `remove`, `truncate`, `wipe`, `erase`, `deploy`, `publish`, `unpublish`, `rollback` or `secret` asks, and so do `merge_pull_request`, `merge_branch`, `push_files`, `push_branch`, `force_push`, `create_or_update_file`, `update_file`, `create_commit` and `update_ref`. Those that write to a branch (`push_files`, `push_branch`, `force_push`, `create_or_update_file`, `update_file`, `create_commit`, `update_ref`, and `delete_file`, `create_file`, `write_file`, `edit_file`, `commit_files` when given a branch) are blocked when their `branch` or `ref` argument (at any depth of the input) is a protected branch. A tool whose name has the word `push` (`git_push`, `push`) is treated the same way (a `refspec` is read by its destination) and asks when it is given a `branch`, `ref` or `refspec`, or when `push` is the last word of its name (`git_push` with no argument pushes the current branch). Tools named `query`, `sql`, `execute`, `exec`, `statement`, `statements`, `migration`, `migrations` or `migrate` ask when the input contains a data-changing keyword (`DROP`, `DELETE`, `UPDATE`, `INSERT`, `MERGE`, `GRANT`, `REVOKE`, `COPY` and similar; comments are removed first). Any other tool is judged only by the values of fields named `sql`, `statement`, `statements` or `stmt` (at any depth), with the same keyword rule; its other fields (`text`, `message`, `query`, `q`) are not read, so a message that reads like a statement passes, and so does SQL in a field with another name. Tools whose name starts with `get`, `list`, `search`, `read`, `describe`, `fetch`, `find`, `view` or `show` are not judged by their input unless the name also has a word that writes (`get_or_create`, `find_and_replace`: `or`, `and`, `then`, `create`, `update`, `insert`, `upsert`, `set`, `put`, `write`, `add`, `apply`, `replace`, `save`, `edit`, `modify`, `send`). Without `jq` or `perl` the MCP guard blocks every MCP call.

### Commands chained to a sandbox-excluded command (`guard-chain.sh`)

With the sandbox on, a command listed in `sandbox.excludedCommands` runs outside the sandbox only as the whole command. Chained with `&&`, `||`, `;`, `|` or a newline it runs inside the sandbox and fails (a git write under `.git`, a `gh` call). The guard reads `sandbox.enabled` and `sandbox.excludedCommands` from `~/.claude/settings.json` (`$CLAUDE_CONFIG_DIR/settings.json` when that is set), `.claude/settings.json` and `.claude/settings.local.json`, and blocks such a chain with a message to run each command in its own call. Quoted text, redirects such as `2>&1` and heredoc bodies are not separators. A pattern matches a whole segment; a trailing space-star (`git push *`) or `:*` also matches the bare command, and a one-word pattern (`git`) matches only the bare command. A command that cannot be read to the end (an unterminated quote) passes. Not seen: a chain inside `$(...)` or `bash -c "..."`, an environment prefix (`FOO=1 git push && ls`), a subshell, `if ...; then ...; fi`. It does nothing when the sandbox is off, no pattern is set, or the settings cannot be read. It is a usability aid, not a security guard, and has no setting to turn it off.

The same hook also stops git global options in front of an excluded subcommand: `git -C /repo push` does not match `git push *`, so it runs inside the sandbox and fails. The options it looks through are `-C`, `-c`, `--git-dir`, `--work-tree`, `--namespace`, `--exec-path=<path>`, `--super-prefix`, `--attr-source`, `--config-env`, `--no-pager`, `-p` / `--paginate`, `-P`, `--no-optional-locks`, `--no-advice`, `--no-lazy-fetch`, `--bare`, `--no-replace-objects` and `--literal-pathspecs`; an option outside this list, or a value attached to `-C` (`-C/repo`), is not seen. It blocks only when the command with those options removed would match a pattern, and tells Claude to run it from the repository directory without the option. Like the chain check, it reads `git` only at the start of a segment (`sudo git -C ...` and a subshell are not seen).

### PR title prefixes (`guard-pr-title.sh`)

Off until `pr_title_prefixes` names at least one prefix (for example `feat`, `fix`, `docs`). Then `gh pr create` and `gh pr edit` are blocked when their `--title` / `-t` does not start with `<prefix>:`, `<prefix>(scope):` or `<prefix>!:` followed by a space, with a message to retry with a fitting prefix. A title it cannot read passes: none given (`--fill`), built by a variable or `$(...)`, a command that cannot be split into words, or a short option joined to its value (`-tbad`, `-ft bad`). With `--title` given twice, the first one is judged. `gh` counts only as a command (at the start, after `&&` `||` `;` `|`, or after `VAR=x`, `sudo`, `env`, `time` and similar), so `echo gh pr create --title x` and a heredoc body that mentions it pass. Style aid, not a security guard.

### Packs

On by default. Turn one off when its policy does not fit how you work. Secret reads stay in the core even when a pack is off.

| Pack | Decisions |
|---|---|
| `github` | block: `gh secret set/delete`, `gh variable delete`, `gh repo delete`, `gh release delete`, `gh pr merge --admin/--auto`, `gh repo edit --visibility`, mutating `gh api` (a lone call to a repository-settings path asks). ask: `gh pr merge`, `gh workflow run`, `gh release create`, `gh gist create` |
| `terraform` | block: `destroy`, `import`, `taint`, `untaint`, `force-unlock`, state changes, plan + apply in one command, `-auto-approve` and similar. ask: `apply` of a saved plan file. `terraform fmt` runs after Edit / Write of `.tf` files |
| `gcp` | block: deleting disks, instances, projects, storage, SQL instances, `gsutil rm/rb`, Secret Manager values and access tokens |
| `cloudflare` | block: `wrangler` deploy / delete / rollback / secret changes |

## Verify loop

When files changed during a turn and the project has `.claude/verify.sh`, the Stop hook runs it. On failure the last 80 lines of output go back to Claude (exit 2). After `verify_max_retry` failures in one turn (default 3) the user is told and the stop passes. With no `.claude/verify.sh` the loop does not run. The user is told when a session opens in a git project (once per session) that nothing is verified and that the script can be created with `/code-guard:setup-verify`; a script that is not approved gets the same notice (turn the missing-script notice off with `verify_missing_notice`). A session that only reviews and changes no file therefore still says it verified nothing.

"Changed" compares a fingerprint of HEAD, the tracked diff and the untracked files against the one taken when the prompt was submitted, so changes that were already there do not trigger it. Outside git, a file modified, renamed or deleted after the prompt was submitted counts.

A `verify.sh` from a cloned repository is someone else's code, so the loop runs it only while its content is the one you approved. Until then it is skipped and you are told once per session. Read the script, then approve it in a terminal:

```bash
bash <plugin dir>/scripts/trust-verify.sh [project dir]
```

It shows the whole file (control characters made visible; valid UTF-8 text such as Japanese comments is shown as is) and its SHA-256, and approves only when you type `yes`. The approval is kept per project directory under `~/.claude/code-guard/verify-trust/` (also when `CLAUDE_CONFIG_DIR` is set); changing the file takes it away, and a symlinked `verify.sh` is never approved. Claude running `trust-verify.sh` (or the approval code) is asked by the Bash guard, and writing the approval files from Bash is blocked, so a Claude that answers `yes` itself still needs your confirmation. The ask is an aid: a script name built at run time passes. The approval covers `verify.sh` itself, not the files it calls (`make`, `npm test`, `bash scripts/ci.sh`).

Create the script with `/code-guard:setup-verify`. It looks at your build files and proposes a fast lint + test script, and writes it only after you agree.

### Calling the same check from pre-push or CI

The Stop hook runs only `.claude/verify.sh`. To run the same check from somewhere else (a `.githooks/pre-push`, CI), keep `.claude/verify.sh` as a thin entry and put the checks in a script of your project:

```bash
#!/bin/bash
exec "${CLAUDE_PROJECT_DIR:-.}/scripts/verify.sh"
```

`.githooks/pre-push` and CI call `scripts/verify.sh` directly. The approval covers only the content of `.claude/verify.sh`, not the files it calls. After you approve the entry, a change to `scripts/verify.sh` (a `git pull` of someone else's commits, for example) runs without asking again. Use this layout only in a repository whose scripts you trust; in a cloned repository, keep the checks in `.claude/verify.sh` itself.

## Token cost

The plugin is built to stay out of the context window:

- The guards and the hook that marks the start of a turn print nothing when they pass. Only a block or an ask adds a few lines.
- The only text always in the session is the one-line description of the skill `/code-guard:setup-verify`. Its instructions load only when it runs, and it reads build files sparingly.
- A failing `verify.sh` returns at most 80 lines and 6000 bytes. Keep `verify.sh` quiet on success and fast (`--quiet` flags help).

## Settings

Change them in the `/plugin` settings screen. They are read from user and managed settings only; project settings cannot supply them.

| Key | Default | Meaning |
|---|---|---|
| `protected_branches` | `main`, `master` | branches push is blocked for (`*` matches any run of branch-name characters: `release/*`) |
| `confirm_push` | `false` | ask before pushing a work branch |
| `pr_title_prefixes` | empty (off) | prefixes a `gh pr create` / `gh pr edit` title must start with (`feat`, `fix`, ...) |
| `pack_github` / `pack_terraform` / `pack_gcp` / `pack_cloudflare` | `true` | enable the pack |
| `verify_missing_notice` | `true` | tell once per session, when a session opens in a git project or when files changed, that `.claude/verify.sh` is missing |
| `verify_max_retry` | `3` | verify loop retries per turn (1-10) |

Per-project overrides are not supported.

## When a repository switches the plugin off

`enabledPlugins` in a project's `.claude/settings.json` or `.claude/settings.local.json` overrides your settings, and a plugin that is switched off runs no hooks, so code-guard cannot warn about it from the inside. To be told, register `scripts/check-enabled.sh` as a SessionStart hook in your own settings (outside the plugin). It prints a warning only when a project settings file sets a `code-guard@...` entry to `false` and no other `code-guard@...` entry is enabled after your settings and the project's are merged, and never blocks.

Copy `scripts/check-enabled.sh` to `~/.claude/hooks/code-guard-check-enabled.sh`, then add this to `~/.claude/settings.json`:

```json
{
  "hooks": {
    "SessionStart": [
      { "hooks": [ { "type": "command", "command": "bash \"$HOME/.claude/hooks/code-guard-check-enabled.sh\"" } ] }
    ]
  }
}
```

Claude's own edits to `~/.claude` are stopped, so do this yourself. It needs `jq` and does not see a plugin switched off in a place other than those two project files (managed settings, for example). To make the setting impossible to override, put `enabledPlugins` in managed settings.

## Using it with the sandbox

The sandbox limits writes and network at the OS level; code-guard stops operations by meaning (push to main, `terraform destroy`). They complement each other. Plugins cannot configure the sandbox, so add it to your own settings, for example:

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

The guard decides whether a first push to an empty remote is allowed with `git ls-remote`, which makes an outbound request. If the remote's host is not in `allowedDomains`, the request fails and the guard falls back to block. Adjust `excludedCommands` to the `gh` subcommands you use.

`excludedCommands` matches only the start of a command. A compound command such as `cd x && gh pr view` is not excluded and runs inside the sandbox, so run excluded commands on their own.

Checked with Claude Code 2.1.293 and the settings above: both test scripts pass, `git ls-remote` against github.com succeeds, writes outside the project fail with "Operation not permitted", and other hosts get 403.

## Tested versions

Developed against Claude Code 2.1.293. The hooks set `onFailure: "block"`, which Claude Code 2.1.295 and later support. It was checked on 2.1.306 with `tests/manual-check-onfailure.sh`: a PreToolUse hook that exits 1, times out or cannot run stops the tool call, and an exit 1 without the key does not. 2.1.295 to 2.1.305 were not tried. Older versions ignore the key and fall back to the exit-code behaviour.

## Development

```bash
bash tests/test-guard.sh    # guards, packs, settings (checks run in parallel; GUARD_TEST_JOBS sets how many, at most 8)
bash tests/test-verify.sh   # verify loop
bash tests/test-check-deps.sh  # dependency check at session start
bash tests/test-check-enabled.sh  # warning for a project that switches the plugin off
bash tests/test-chain.sh  # command chained to a sandbox-excluded command
bash tests/test-pr-title.sh  # gh pr title without a required prefix
bash tests/test-defaults.sh  # plugin.json defaults match the hooks' defaults
bash tests/manual-check-onfailure.sh  # needs a logged-in claude: checks that onFailure "block" stops a tool call (not run by CI)
bash tests/manual-check-multiple.sh  # needs a logged-in claude: shows the shape a multiple option reaches a hook in (not run by CI)
```

When you change a guard decision, add cases to `tests/test-guard.sh` first.

## License

MIT
