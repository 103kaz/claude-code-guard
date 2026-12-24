# Changelog

## 0.8.6 (2026-12-24)

- Changed: step 6 of `/code-guard:review-loop` is the only place that decides on an independent (adversarial) review. It asks only when the diff touches a risky area (decision logic, deleting or overwriting data, authentication or secrets, writes to an external service); before, it also asked for a large diff without one. Within a conversation it does not ask again for a diff that such a review already covered, unless new changes touch a risky area; another session may ask again. What you said about running it, in the conversation or in your instructions, comes first. When your instructions name a skill for this review, the subagent follows that skill.

- Changed: the pre-push hook no longer blocks a commit of what the review loop already reviewed. The content of the working tree is recorded when the loop ends (`/code-guard:review-loop` now runs `record-review.sh done` last), and a commit goes through when its content is the same. It has to be a single commit, not a merge, on top of the one at which the loop was called, and the push has to be a plain one, as before. Several commits, a change after the loop, a loop that stopped early and untracked files committed only in part are still blocked. The hook sees that the loop was called and said to be finished, not how well it reviewed.

- Changed: `/code-guard:review-loop` no longer reviews its own fixes again when all fixes of a lap are minor; it only runs the verification and ends the loop. Minor means about 10 changed lines or fewer in total, no change in behavior or a change that stays in one place without affecting callers, and none of the risky areas (decision logic, deleting or overwriting data, authentication or secrets, writes to an external service). The same rule applies to the fixes after an independent review. The report says when the second review was skipped and why.

## 0.8.5 (2026-12-23)

- Changed: `/code-guard:review-loop` reviews only a range passed as an argument (for example `abc123..HEAD`), from the first lap. Without one it still starts from the whole branch. With a range, uncommitted changes and untracked files are left out (the report says so), a range that does not resolve or has no diff stops the loop (before verification runs) without falling back to the whole branch, the documentation check of step 5 reports mismatches caused by changes outside the range separately, and the report names the range. The pre-push hook is unchanged.

## 0.8.4 (2026-12-11)

- Docs: the README is reorganized (when each hook acts, first steps, tables), says what the packs do not cover and how to add permission rules for it. The details of the pre-push hook moved to `docs/spec.md`.

- Changed: a lone reply to a review thread (`gh api repos/<owner>/<repo>/pulls/<n>/comments/<id>/replies -f body='...'`) asks for confirmation instead of being blocked. The body has to be one single-quoted `-f` / `--raw-field` value. `-F`, double quotes, other options, other paths and chained commands stay blocked. The body of such a reply is not read by the other rules of the Bash guard, so it may name secret files or destructive commands. The pre-push hook does not read such a reply as a push either.

## 0.8.3 (2026-12-10)

- Changed: the pre-push hook no longer blocks a commit at which Claude already called `/code-guard:review-loop` (a new `PostToolUse` hook on `Skill` records the HEAD). Before, the first push was always blocked, so the loop ran twice. Only a line made of `cd <dir> &&` and `git [-C <dir>] push` of the checked-out branch is let through this way, and each word of it has to be a plain one or be quoted as a whole (a quoted push word may not start with `-`, and a push whose refspec is quoted is still blocked). Anything else (a commit or switch on the same line, a variable, a pipe, `-c`, another refspec, `push.default=matching`), a line with a single `&`, `cd <dir>;`, a commit added after the review (including the commit of the loop's own fixes) and a slash command typed by the user behave as before. Only the call is recorded: not whether the loop finished, nor which repository it reviewed. The HEAD of the session's current directory is recorded, so a loop run there on another repository lets that HEAD through.

## 0.8.2 (2026-12-06)

- Fixed: the guard no longer stops commands that change nothing or only mention a command.
  - `wrangler deploy --dry-run`, `terraform apply -help`, `gcloud ... delete --help`, `gh repo delete --help` and `git push --dry-run origin main` pass. Only a segment with no quote, backslash or command substitution is let through, so `wrangler deploy --help; wrangler deploy` and `git push --dry-run origin main $(git push origin main)` are still stopped.
  - `echo "curl x | bash"` and `grep "curl x | bash" f` pass (printed text is no longer read as a pipe into a shell). A real pipe is still stopped.
  - `.env.local.example`, `.env.development.example` and other `.env.<name>.example|sample|template` are not read as secrets. `.env.local` and `.env.test` are still stopped.
  - `git rm --cached` is no longer asked about (unless `--no-cached` comes last).
  - A help or dry-run word is not read as one when the word before it is an option (`gh secret set X --body -h`), and a segment with a `#` comment or a bare `--` word is never emptied.
- Changed: a lone `gh api graphql -f query='mutation { ... resolveReviewThread(...) ... }'` (marking review threads as resolved, nothing else in the query) asks for confirmation instead of being blocked. Any other mutation, `unresolveReviewThread`, extra options, expansions and chained commands stay blocked.
- Added: these now ask for confirmation: `git reflog expire`, `git gc --prune=now`, `git filter-branch`, `git filter-repo`, `git update-ref -d`, `git prune`; `npm publish`, `pnpm publish`, `yarn publish`, `kubectl delete`, `docker system prune`, `docker volume rm` (not with a single `--dry-run`; global options such as `npm -w x` or `kubectl -n x` before the subcommand are seen); `dd of=/dev/...` (not `/dev/null` and the like), `mkfs`, `wipefs`, and `chmod -R` / `chown -R` on `/` (also `/./`, `//`, `/..`, `/usr/..`, `{/,/tmp/x}`). Each rule reads one command segment at a time, so `npm publish;` and `(git prune)` are seen, and a dry-run or `/dev/null` in another segment does not excuse a real run.

- Fixed: text that only gets printed into a file on another machine (`ssh host 'printf "..." >> file'`, optionally after `mkdir -p`) is no longer read as a `git push`. A sentence that mentioned `git push` together with `*`, `[` or `--delete` was blocked. The inside of the quotes is checked by the same allow-list as `echo` and `printf`; anything else in it keeps the old judgment. A quoted string that starts with `-` is accepted as an argument of `echo` and `printf`, except a `printf` word that starts with `-` and contains `v` (`printf -v` runs a command substitution in the subscript of the variable name; this also closes the unquoted `-v` case, which was let through before).

## 0.8.1 (2026-12-06)

- **Changed:** `/code-guard:review-loop` no longer asks about an independent review on every run. It skips the review without asking when the diff is documentation only, or small and without risky areas, and says why in the report. Otherwise it asks once, with "run it" recommended.
- **Changed:** deleting a remote branch or tag (`git push --delete`, `-d`, `:branch`) now asks instead of being blocked. Deleting a protected branch, or a branch whose name the guard cannot read (variable, substitution, glob or braces; xargs, parallel and find -exec when the command itself says to delete), is still blocked. The pre-push hook no longer asks for a review on a push that only deletes with `:branch`.
- Fixed: the pre-push hook let a push of another branch through without a review when upstream already had HEAD (`git push origin feat` or `git push --all` from an up-to-date `main`). Commits that the push names (`--all`, and a lone `:` for the branches a remote has under the same name, included) and no remote-tracking ref has are now judged, a new commit on such a branch asks again, and the block message says to switch to that branch for the review. The grace for fix commits does not apply to such a push. Still not read: refs given by a wildcard or a variable, refs that only the git config adds (`push.default=matching`, `remote.<name>.push`) and abbreviated options.

## 0.8.0 (2026-11-29)

- The plugin code-loops (up to 0.3.8) and the layer plugin code-workflow are merged into code-guard; both repositories are closed. The skills are `/code-guard:review-loop` and `/code-guard:doc-code-consistency`, and the hook that blocks the first `git push` of each commit until the review loop has run is `scripts/pre-push-review.sh`, with the option `pre_push_review` (default on, same meaning as in code-loops). To move: uninstall code-loops and code-workflow, install `code-guard@claude-code-guard`, and set the options again for that plugin id.
- `/code-guard:review-loop` no longer branches on whether code-guard is enabled; the code-loops variant that left verification to code-guard is gone.
- The pre-push hook keeps its record under `${CLAUDE_PLUGIN_DATA}/pre-push` (without the variable, under `$CLAUDE_CONFIG_DIR/plugins/data/code-guard/pre-push`), so its 30-day cleanup does not touch the verify loop's records next to it. Records of code-loops are not read; the first push of each commit asks once again.
- `init-verify` is gone; `/code-guard:setup-verify` does the same and also tells how to approve the script.
- New test `tests/test-pre-push-review.sh` (run by CI, with shellcheck on Linux).
- Fixed: the pre-push hook no longer reads the body of a heredoc as commands. A script or a note that mentions `git push` (`python3 - <<'E' ... E`, `cat <<EOF`, `<<-EOF`, several on one line) was blocked as if it were a push. A push after the heredoc is still judged, and `<<<` is a here-string. Without `jq` the hook cannot see the line breaks, so there the body is still read as commands (it errs toward asking for the review).
- New: `verify-loop.sh run` runs `.claude/verify.sh` from a Bash call, without the change check and without reading stdin, only while the user has approved the script (exit 0 passed, 1 failed with the output, 3 not run with the reason). `/code-guard:review-loop` uses it each lap, so a review that changes no file is verified too, and its report says "Verification: done" or "not done" again.
- New SessionStart hook `check-legacy.sh`: when `code-loops@...` or `code-workflow@...` is still enabled (user, project and local settings merged per key), the user and Claude are told that its pre-push hook now runs next to this plugin's, and how to move. New test `tests/test-check-legacy.sh`.
- Fixed: the terraform, gcloud / gsutil, wrangler, `gh api` and `rm -r /` rules no longer read text that is only printed or written as a message. `echo "terraform destroy"`, `grep -rn "wrangler delete" docs/`, `git commit -m "... terraform apply ..."`, `gh pr create --body "..."` and heredoc bodies written to a file pass; the same words as a command, in `$( )` or backticks, or in a script given to `sh` / `bash` are still stopped. Quoted file names are still inspected, so the secret-file rules are unchanged.
- Fixed: `terraform destroy` / `apply` followed directly by `)` or a backtick (`$(terraform destroy)`) was not matched.
- Fixed: the pre-push hook no longer reads a `<<` in shell arithmetic (`$((1<<n))`) or inside a string that spans lines as a heredoc, and `verify-loop.sh run` exits 3 (not 0) when the project directory or `lib/verify-trust.sh` cannot be used.

## 0.7.0 (2026-11-29)

- The user is told when a session opens in a git project that `.claude/verify.sh` is missing or not approved, so nothing is verified (new SessionStart hook `verify-loop.sh start`). Before, the notice came only at the end of a turn that changed files, so a session that only reviews never said it verified nothing. The records are shared with the Stop hook, so one session does not hear the same notice twice; `verify_missing_notice` still turns off the missing-script notice.
- `check-enabled.sh` no longer warns when a project switches off one `code-guard@...` id while another is enabled in the user's settings. It merges the user's and the project's `enabledPlugins` per key before it judges.

## 0.6.0 (2026-11-07)

- New: `gitleaks dir`, `gitleaks directory`, `gitleaks file` and `gitleaks detect --no-git` are blocked. They read every file under the path, gitignored secrets (`.env`, keys) included. The message says to use `gitleaks git --redact`, which scans commits only.
- `guard-chain.sh` also blocks git global options in front of an excluded subcommand (`git -C /repo push`, `git -c k=v commit`, `git --git-dir=... add`). `git push *` does not match them, so they ran inside the sandbox and failed. It blocks only when the command without those options would match an excluded pattern.
- New hook `guard-pr-title.sh` and option `pr_title_prefixes` (default empty, off): with prefixes set, `gh pr create` / `gh pr edit` whose `--title` does not start with `<prefix>:`, `<prefix>(scope):` or `<prefix>!:` is blocked with a message to retry with a fitting prefix. A title it cannot read passes. `gh` counts only in command position, and heredoc bodies are skipped, so `echo gh pr create --title x` is not stopped.

## 0.5.4 (2026-10-28)

- Fixed: the guards followed `~/.claude` only. With `CLAUDE_CONFIG_DIR` set, Claude's writes to the settings, hooks and plugins under that directory were not stopped, and the chained-command guard read the sandbox settings from `~/.claude/settings.json` instead of `$CLAUDE_CONFIG_DIR/settings.json`. Now the Bash guard blocks writes under `CLAUDE_CONFIG_DIR` as it does under `~/.claude` (the value as written and its real path, under HOME also as `~/x`, `$HOME/x` and `${HOME}/x`, quoted or not, in either letter case, only at the start of a path), and the spellings `$CLAUDE_CONFIG_DIR`, `"$CLAUDE_CONFIG_DIR"` and `${CLAUDE_CONFIG_DIR:-…}` are blocked even when the variable is not set. The file-tool guard asks before an Edit or Write under it, comparing the real path of the nearest existing directory too (a symlink, `/tmp` and `/private/tmp` on macOS). `~/.claude` stays protected, and the approvals of `verify.sh` stay under `~/.claude/code-guard/verify-trust/`, because the terminal where you approve may not have the variable. Not read by the Bash guard: a third spelling that appears neither in the setting nor as its real path, and a relative path after `cd $CLAUDE_CONFIG_DIR` (as with `cd $HOME/.claude`).

## 0.5.3 (2026-10-27)

- Docs: the install commands add the marketplace over its https URL (`https://github.com/103kaz/claude-code-guard.git`) instead of the `103kaz/claude-code-guard` shorthand, which clones over SSH when a key is configured. No behaviour change.

## 0.5.2 (2026-10-27)

- Docs: the README and `README.ja.md` have the sections "Using it alone" and "With code-loops". They say that the verify loop skips `verify.sh` until you approve it, that code-loops' `/code-loops:review-loop` leaves verification to this verify loop when code-guard is enabled, how code-loops' pre-push hook and the guards meet on the same `git push`, and that settings are stored per plugin id (not tried on a running Claude Code). The intro links to code-loops, where the review loop and the docs check went in 0.3.0. No behaviour change.
- Docs: the review checklist has an item on shell programs read from standard input, and `.claude/CLAUDE.md` says that pull requests go to a `release-<version>` branch and that main takes the release branch as a whole.

## 0.5.1 (2026-10-24)

- Fixed: a command that only searches for or prints text no longer reads as a push. `grep -n "git push *" README.md` and `echo "git push origin :"` were blocked by the refspec rules (a wildcard, `:`, a lone `:`, brace expansion), because those rules judge the text with its quotes stripped. When the whole command is made of `grep`, `egrep`, `fgrep`, `rg`, `ag`, `echo`, `printf`, `head`, `tail`, `wc`, `ls` and `cat` segments joined by `&&`, `||`, `;` and `|`, with plain words or quoted strings (no `$`, backtick or backslash before `$`, a backtick, `"` or `\`) as arguments, the quoted strings are emptied before the rules look at them (`scripts/lib/blank-printed.pl`). It is an allow-list: a word that starts with a dash must be an unquoted cluster of short options (`-n`, `-rn`), because `rg --pre` and `ag --pager` (and their abbreviations or a quoted spelling such as `--p'r'e`) run a program. Any other command, including one with `$(...)`, `<(...)`, a `#`, a newline, a redirect, a long or quoted option or a command not on the list, is judged exactly as before. An unquoted mention (`echo git push *`) is still judged. Every push that was stopped before is still stopped.
- Fixed: `echo "git push origin main" | bash` was not stopped. A quoted string is not a command, but when a shell reads its program from standard input (`| bash`, `| sh -s`, `| bash -`, `| bash /dev/stdin`, `| sudo bash`, `| source /dev/stdin`, `bash <<< "..."`, `bash < <(...)`, also with options, redirects, parentheses, `VAR=x`, `env` / `time` / `xargs` or a quoted name before the shell) it runs what it is fed, so the quoted strings of such a command, and the command with its quotes removed (`echo git" push origin main" | bash`), are now read as command lines by the git rules (push to a protected branch, `--no-verify`, `reset --hard` and the rest). A shell that is given a script, `-c` or `-n` (`| bash script.sh`) or a pipe to something that only prints (`| tee x`, `| cat`) is not affected (`scripts/lib/stdin-shell.pl`).
- New test `tests/test-defaults.sh` (run by CI): the `default` of every option in `plugin.json` must be what the hooks do when the option is not set, and every option must have a check. Claude Code does not pass the default of a `multiple` option that is not set (not checked for other types), so the hooks' own defaults decide and the two could drift apart unseen. No behaviour change.
- `onFailure: "block"` was checked on Claude Code 2.1.306: a PreToolUse hook that exits 1, times out or cannot run stops the tool call, and an exit 1 without the key does not. The check is `tests/manual-check-onfailure.sh` (needs a logged-in `claude`; not run by CI). The README and the spec now say so.
- Checked on Claude Code 2.1.306 that a `multiple` userConfig option reaches a hook as one string with the values joined by commas (`main,release/*`), that an option that is not set has no variable (the `default` in `plugin.json` is not passed) and that an empty list is an empty string. The hook reads all of these correctly, so the code is unchanged; tests for the real shape are added, and the spec records it. The check is `tests/manual-check-multiple.sh` (needs a logged-in `claude`; not run by CI).

## 0.5.0 (2026-10-23)

- The MCP guard no longer reads the whole input of a tool to guess whether it is SQL. A tool whose name has `query`, `sql`, `execute`, `exec`, `statement` (new), `migration` or `migrate` is judged as before (any data-changing keyword in the input asks). Any other tool is judged only by the values of fields named `sql`, `statement`, `statements` or `stmt`. **Messages that read like a statement no longer ask** ("call me (555-1234)", "grant access to bob", "drop table soon"), and SQL in a field with another name (`query`, `q`, `input`) passes for a tool whose name has no SQL word. Tools named `query`, `sql` and so on are unchanged. See the Known limits.

## 0.4.0 (2026-10-23)

- `confirm_push` now defaults to `false`: a push to a work branch no longer asks. Pushes to protected branches are still blocked, and a force push or a push whose target cannot be read still asks. Set `confirm_push` to `true` in the plugin settings to ask on every push as before.
- New hook `guard-chain.sh`: with the sandbox on, a command chained (`&&`, `||`, `;`, `|`, newline) to a command in `sandbox.excludedCommands` is blocked with a message to run each command in its own call. Such a chain runs inside the sandbox and fails. It reads `sandbox.enabled` and `excludedCommands` from the user and project settings, and passes when the sandbox is off or the settings cannot be read. Limits: it does not see a chain inside `$(...)` or `bash -c`, after an environment prefix, in a subshell or in `if ...; then ...; fi`; a command it cannot read to the end passes.

## 0.3.0 (2026-10-23)

- **Breaking:** `/code-guard:review-loop`, `/code-guard:doc-code-consistency` and the `doc_check_before_pr` setting are removed, together with the three docs-check hooks (`doc-check.sh`). code-guard keeps the guards, the verify loop and `/code-guard:setup-verify`.

## 0.2.2 (2026-10-22)

- The Bash guard no longer blocks a command that only reads a protected path. A protected path (`~/.claude` hooks / settings / plugins, `.claude/settings*`, `.githooks`, `.git/config`, `.git/hooks`) is now judged by the write target only: the word after a redirect `>`, the destination of `cp` / `install` / `rsync`, and any argument of the other write commands. `cp ~/.claude/settings.json .`, a redirect to another file in the same command, and `awk '$1 > 3' ~/.claude/hooks/a.sh` pass. When the destination cannot be read for sure (quotes, `\`, `$`, a trailing `+`, `-t`, an option after the first operand) or the command is `ln`, all the arguments are judged as before.
- `trust-verify.sh` shows valid UTF-8 text (Japanese comments, for example) as is. Control characters are still shown as `^X`; ESC-like, direction-changing and invisible characters as `<U+XXXX>`; bytes that are not UTF-8 as `M-X`.
- The README says that a push to `main` is blocked in a scratch repository too, that the sandbox `excludedCommands` match only the start of a command, and how to keep `.claude/verify.sh` as a thin entry that calls a project script (the approval does not cover the called file).

## 0.2.1 (2026-10-21)

- With `doc_check_before_pr` on, typing `/code-guard:doc-code-consistency` yourself now counts as the check. It does not go through the Skill tool, so it was never recorded and `gh pr create` stayed blocked. A `UserPromptSubmit` hook records the commit when the prompt starts with the command.

## 0.2.0 (2026-10-21)

- The verify loop runs `.claude/verify.sh` only while its content is the one the user approved with `scripts/trust-verify.sh` (SHA-256, per project directory, kept under `~/.claude/code-guard/verify-trust/`; `trust-verify.sh` shows the whole file). An unapproved or changed script is skipped and the user is told once per session. **Existing projects must approve their `verify.sh` once.** Claude running `trust-verify.sh` asks.
- `scripts/check-enabled.sh`: a SessionStart hook for the user's own settings that warns when a project's settings switch code-guard off (`enabledPlugins`, or `disableAllHooks`). The plugin cannot do this itself.
- A SessionStart hook names `jq` or `perl` when it is missing (silent otherwise, never blocks), so the problem shows before the guards start blocking.
- The README, spec and plugin descriptions now present the plugin as a harness plus loops (verify loop, review loop, docs check).
- `gh api -X Delete` (and other mixed-case methods) is now read as a mutating method. A bare `*`, `*.*` or `.*` is expanded in the current directory and blocked when a secret file name is among the matches (`cat *` next to `prod.tfvars`). `protected_branches` takes `*` (`release/*`). An MCP tool without a SQL word in its name now asks for `GRANT x TO`, `REVOKE x FROM`, `COPY t FROM/TO`, `MERGE t USING`, `CALL f(`, and `DELETE t WHERE`.
- The verify loop tells the user once per session, after files changed, when `.claude/verify.sh` is missing and how to create it (`/code-guard:setup-verify`). `verify_missing_notice` (default `true`) turns it off.
- `/code-guard:review-loop`: runs verify, review and fix over the branch diff until a lap finds nothing.

## 0.1.0 (2026-10-21)

- First version: Bash / file-tool / MCP guards, the github / terraform / gcp / cloudflare packs, the verify loop, `/code-guard:setup-verify`, and `/code-guard:doc-code-consistency`.

### Known limits

- The guards do not parse the shell. Ambiguous shapes (quoted or split command names and subcommands, `git push` arguments built from quotes or expansions, line continuations in a command with a guarded command word, odd heredoc markers or terminators, a failing check) ask instead of being judged. The same operation through python and similar interpreters is not stopped.
- Heredoc bodies are treated as data unless the command contains a known interpreter (`bash`, `sh`, `eval`, `python` and similar). The `$( )` and backtick parts of an unquoted heredoc (`<<EOF`) are still judged, because the shell runs them. A body run by another program (`ssh host <<EOF`, `ksh`, `./x.sh` after writing it) is not asked.
- Brace expansion and `$@` in a `git push` argument (`ma{in,}`, `{main,x}`), and a `git push` run by `xargs`, `parallel` or `find -exec` (`echo main | xargs git push origin`), are not read: a push to a protected branch written that way is asked, not blocked (with `confirm_push` off too).
- A `branch` / `ref` nested anywhere in an MCP tool's input counts, so an unrelated nested field named `ref` that holds `main` blocks the call. A read tool whose name has the word `push` (`get_status_push`) is judged as a branch-writing tool.
- A command longer than 100000 characters is asked without being read.
- A secret file name built at run time is read only when a command substitution uses `printf`, `rev`, `tr`, `base64 -d`, `xxd -r` or `echo -e` (asked). A name built from a variable (`f=.e; cat ${f}nv`, `f=$(printf .e%snv); cat $f`), by another command, or by ANSI-C quoting (`cat $'\x2eenv'`) passes. Such a substitution asks even where it is not run (inside single quotes) or only cleans up text (`$(git branch --show-current | tr -d '\n')`).
- A word that is only `*`, `*.*` or `.*` is expanded in the current directory of the hook, so a `cd dir && cat *` is not looked at (the directory the command moves to is not read).
- When a grep or rg is in the command, quoted strings without a slash are not inspected for `*.pem` / `*.key` (`grep -rn foo . ; cat "server.key"` passes).
- Secret names are matched without case, except `.Key` (a common JSON field). Other spellings of a field path such as `jq '.ITEM.KEY'` are blocked as key files.
- `cat -- -m "<file>"`: a value after `--` that follows a message flag is treated as message text.
- An MCP tool whose name has none of `query`, `sql`, `execute`, `exec`, `statement` or `migration` is judged only by the values of fields named `sql`, `statement`, `statements` or `stmt`. SQL in a field with another name (`input`, `code`, `query`, `q`) passes, and so do forms the keyword rule does not list (`DO $$ ... $$`, `EXEC sp_x`). Text in other fields is never read, so a message such as "call me (555-1234)" or "drop table soon" passes.
- A repository can switch the plugin off through `enabledPlugins` in its own settings. The plugin cannot notice (it runs no hooks then); `scripts/check-enabled.sh` registered in the user's settings warns about the two project settings files, not about managed settings or other places.
- Per-project configuration is not handled.
- The approval of a `verify.sh` is a hash checked just before the run; a file changed between the check and the run is not caught. The approval covers `verify.sh` itself, not the files it calls. The ask on `trust-verify.sh` does not see a name built at run time. `bash .claude/verify.sh` typed by Claude is not stopped (the loop's own run is what the approval gates).
