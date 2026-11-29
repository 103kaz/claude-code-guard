#!/bin/bash
# code-guard: verify loop. Called from two hooks.
#   verify-loop.sh start  SessionStart: say at once when nothing will be verified (no verify.sh, or one not approved)
#   verify-loop.sh mark   UserPromptSubmit: record the working tree state at the start of the turn and reset the failure count
#   verify-loop.sh        Stop: when the tree changed since the start of the turn, run the project's .claude/verify.sh.
#                         On failure, exit 2 with the output on stderr so Claude fixes it
#   verify-loop.sh run    Not a hook: Claude (the review loop) runs it from a Bash call. Runs .claude/verify.sh now, without the change
#                         check and without reading stdin, only while the user approved its content. Exit 0 passed, 1 failed (output
#                         shown), 3 not run (missing or not approved, with the reason on stderr)
#
# - "Changed" compares a fingerprint of HEAD, tracked diffs and untracked files. Commits made in the turn count;
#   changes that were already there (not made by Claude) do not. Without a mark, run when the tree has changes.
#   Outside git, a file modified after the mark, or a change in the list of files (a rename, a delete), counts;
#   without a mark it runs
# - Stops at most VERIFY_MAX_RETRY times in one turn (userConfig verify_max_retry, default 3). The last round tells Claude to
#   report to the user if it cannot fix it. If it still fails the user is told through systemMessage and the stop passes
# - No .claude/verify.sh: after a change, say once per session how to create it (userConfig verify_missing_notice, default true)
# - A self-reporting aid, not enforcement
set -uo pipefail

MAX_RETRY="${CLAUDE_PLUGIN_OPTION_VERIFY_MAX_RETRY:-3}"
case "$MAX_RETRY" in ''|*[!0-9]*) MAX_RETRY=3 ;; esac
{ [ "$MAX_RETRY" -ge 1 ] && [ "$MAX_RETRY" -le 10 ]; } || MAX_RETRY=3
TIMEOUT_SEC="${CODE_GUARD_VERIFY_TIMEOUT:-600}"   # the override exists for tests
case "$TIMEOUT_SEC" in ''|*[!0-9]*) TIMEOUT_SEC=600 ;; esac
TIMEOUT_SEC=$((10#$TIMEOUT_SEC))
[ "$TIMEOUT_SEC" -ge 1 ] || TIMEOUT_SEC=600
mode="${1:-stop}"

if [ "$mode" = run ]; then input=""; else input="$(cat)"; fi
session="$(jq -r '.session_id // "nosession"' <<<"$input" 2>/dev/null || echo nosession)"
root="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
if [ "$mode" = run ]; then
  cd "$root" || { echo "code-guard: cannot enter the project directory $root; verification did not run." >&2; exit 3; }
else
  cd "$root" || exit 0
fi

state_dir="${CLAUDE_PLUGIN_DATA:-${TMPDIR:-/tmp}/code-guard}/verify"
mkdir -p "$state_dir" 2>/dev/null || state_dir="${TMPDIR:-/tmp}/code-guard-verify" && mkdir -p "$state_dir"
key="$(printf '%s' "$session" | tr -c 'A-Za-z0-9_-' '_')"
count_file="$state_dir/$key.count"
mark_file="$state_dir/$key.mark"

in_git() { git rev-parse --git-dir >/dev/null 2>&1; }

# Fingerprint of the working tree: HEAD, tracked diffs, untracked files (name and content)
fingerprint() {
  {
    git rev-parse -q --verify HEAD 2>/dev/null
    # With no commit yet there is no HEAD to diff against: take the index and the working tree separately
    if git rev-parse -q --verify HEAD >/dev/null 2>&1; then
      git diff HEAD --binary 2>/dev/null
    else
      git diff --cached --binary 2>/dev/null
      git diff --binary 2>/dev/null
    fi
    git ls-files -o --exclude-standard -z 2>/dev/null | while IFS= read -r -d '' f; do
      printf '%s ' "$f"
      git hash-object -- "$f" 2>/dev/null
    done
  } | git hash-object --stdin
}

# Checksum of the names of the files under the project (outside git)
file_list_sum() { find . -type f -not -path './.git/*' 2>/dev/null | LC_ALL=C sort | cksum; }

# Notice shown to the user (not passed to Claude)
system_message() {
  if command -v jq >/dev/null; then
    jq -n --arg m "$1" '{systemMessage: $m}'
  else
    echo "$1" >&2
  fi
}

if [ "$mode" = mark ]; then
  rm -f "$count_file"
  # Outside git the mark holds a checksum of the file list, and its modification time is the start of the turn
  if in_git; then fingerprint >"$mark_file"; else rm -f "$mark_file"; file_list_sum >"$mark_file"; fi
  exit 0
fi

verify="$root/.claude/verify.sh"

# A verify.sh from a cloned repository is someone else's code: run it only while its content is the one the user approved
# (scripts/trust-verify.sh). Otherwise skip it and tell the user how to approve, once per session
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/verify-trust.sh
if ! . "$script_dir/lib/verify-trust.sh"; then
  [ "$mode" = run ] && echo "code-guard: cannot load lib/verify-trust.sh; verification did not run." >&2 && exit 3
  exit 0
fi

# tell_not_approved: the notice that .claude/verify.sh was not run. Said once per session for the same content; a different
# content (an edit, a pull) is said again, so a skipped check is not mistaken for a pass
tell_not_approved() {
  local notice_file="$state_dir/$key.notice" now
  now="$(verify_sha "$verify")"
  [ -n "$now" ] || now="unreadable"
  [ "$(cat "$notice_file" 2>/dev/null)" != "$now" ] || return 0
  printf '%s' "$now" >"$notice_file" 2>/dev/null
  if [ -L "$verify" ]; then
    system_message "code-guard: .claude/verify.sh was not run: it is a symlink, which is never approved. Make it a regular file."
  elif ! command -v perl >/dev/null 2>&1; then
    system_message "code-guard: .claude/verify.sh was not run: perl is needed to check its approval and was not found."
  else
    system_message "code-guard: .claude/verify.sh was not run because its content has not been approved. Read it, then approve it yourself in a terminal: bash \"$script_dir/trust-verify.sh\" \"$root\""
  fi
}

missing_notice_off() {
  case "$(printf '%s' "${CLAUDE_PLUGIN_OPTION_VERIFY_MISSING_NOTICE:-}" | tr '[:upper:]' '[:lower:]')" in
    false|0|no|off) return 0 ;;
  esac
  return 1
}

# Run even when the execute bit is missing. Time out (perl alarm; timeout is missing on macOS) so a hung check cannot block the turn forever
run_verify() {
  # verify.sh runs in its own process group. On time-out the group gets TERM, then KILL after 2 seconds, so a child that
  # ignores TERM or a background process cannot keep the output pipe open. A leftover background process is killed on exit too
  perl -e 'my $pid = fork(); if (!$pid) { setpgrp(0, 0); exec @ARGV or exit 127 }
    $SIG{ALRM} = sub { kill "TERM", -$pid; select(undef, undef, undef, 2); kill "KILL", -$pid;
      print "\ncode-guard: verify.sh was cut off after $ENV{CG_TIMEOUT} seconds.\n"; exit 124 };
    alarm $ENV{CG_TIMEOUT}; waitpid($pid, 0); my $st = $?; alarm 0; kill "KILL", -$pid;
    exit($st & 127 ? 128 + ($st & 127) : $st >> 8)' bash "$verify" 2>&1
}
# run: see the header. The user's approval is still needed, so running it here does not skip it
if [ "$mode" = run ]; then
  if [ ! -f "$verify" ]; then
    echo "code-guard: .claude/verify.sh is missing, so nothing was verified. Create it with /code-guard:setup-verify." >&2
    exit 3
  fi
  if ! verify_trusted "$root" "$verify"; then
    if [ -L "$verify" ]; then
      echo "code-guard: .claude/verify.sh was not run: it is a symlink, which is never approved. It must be a regular file." >&2
    elif ! command -v perl >/dev/null 2>&1; then
      echo "code-guard: .claude/verify.sh was not run: perl is needed to check its approval and was not found." >&2
    else
      echo "code-guard: .claude/verify.sh was not run because its content has not been approved. The user approves it in a terminal: bash \"$script_dir/trust-verify.sh\" \"$root\"" >&2
    fi
    exit 3
  fi
  out="$(CG_TIMEOUT="$TIMEOUT_SEC" run_verify)"
  rc=$?
  if [ "$rc" = 0 ]; then echo "code-guard: .claude/verify.sh passed."; exit 0; fi
  echo "code-guard: .claude/verify.sh failed (exit $rc). Output (last 80 lines, at most 6000 bytes):"
  tail -n 80 <<<"$out" | tail -c 6000
  exit 1
fi

# SessionStart: tell the user at once, before any work, when nothing will be verified in this git project (no
# .claude/verify.sh, or one that is not approved). Without this the user hears of it only after files changed, so a
# session that only reviews (the review loop changes nothing) never says that it verified nothing. The records are the
# ones the Stop hook uses, so the Stop hook does not say it again in this session
if [ "$mode" = start ]; then
  in_git && command -v jq >/dev/null || exit 0
  if [ ! -f "$verify" ]; then
    ! missing_notice_off || exit 0
    missing_file="$state_dir/$key.missing"
    [ ! -e "$missing_file" ] || exit 0
    { : >"$missing_file"; } 2>/dev/null || exit 0
    system_message "code-guard: .claude/verify.sh is missing in this project, so nothing is verified. Create it with /code-guard:setup-verify (turn this notice off with the verify_missing_notice setting)."
  elif ! verify_trusted "$root" "$verify"; then
    tell_not_approved
  fi
  exit 0
fi

# No .claude/verify.sh: the loop is off. Leave early (before the change check, which costs a fingerprint) when the notice
# is switched off, cannot be shown (without jq a notice would only reach stderr, which nobody sees on a passing stop)
# or was already shown in this session
missing_notice=0
if [ ! -f "$verify" ]; then
  ! missing_notice_off || exit 0
  command -v jq >/dev/null || exit 0
  missing_file="$state_dir/$key.missing"
  [ -e "$missing_file" ] && exit 0
  missing_notice=1
fi

# Do not verify when nothing changed since the start of the turn
if in_git; then
  if [ -f "$mark_file" ]; then
    [ "$(fingerprint)" != "$(cat "$mark_file")" ] || exit 0
  else
    [ -n "$(git status --porcelain 2>/dev/null)" ] || exit 0
  fi
elif [ -f "$mark_file" ]; then
  # Outside git: a file modified after the mark, or a file renamed / deleted (the list changed)
  [ -n "$(find . -type f -newer "$mark_file" -not -path './.git/*' -print 2>/dev/null | head -n 1)" ] \
    || [ "$(file_list_sum)" != "$(cat "$mark_file")" ] || exit 0
fi

# Say it once per session, and only after a change (so a read-only session stays quiet). When the record of having said it
# cannot be written, say nothing: the notice would come back on every stop
if [ "$missing_notice" = 1 ]; then
  { : >"$missing_file"; } 2>/dev/null || exit 0
  system_message "code-guard: .claude/verify.sh is missing, so the verify loop is not running. Create it with /code-guard:setup-verify (turn this notice off with the verify_missing_notice setting)."
  exit 0
fi

if ! verify_trusted "$root" "$verify"; then
  tell_not_approved
  exit 0
fi

out="$(CG_TIMEOUT="$TIMEOUT_SEC" run_verify)"
rc=$?

if [ "$rc" = 0 ]; then
  rm -f "$count_file"
  exit 0
fi

count="$(cat "$count_file" 2>/dev/null || true)"
case "$count" in ''|*[!0-9]*) count=0 ;; esac
count=$((count + 1))

if [ "$count" -gt "$MAX_RETRY" ]; then
  rm -f "$count_file"
  system_message "code-guard: .claude/verify.sh failed ${MAX_RETRY} times in a row and the turn was ended anyway."
  exit 0
fi
if ! { echo "$count" >"$count_file"; } 2>/dev/null; then
  # Cannot keep the count (unwritable state directory): stop here instead of looping forever
  system_message "code-guard: .claude/verify.sh failed but the retry count cannot be saved (state directory not writable), so the turn was ended without retries. Last output: $(tail -n 20 <<<"$out" | tail -c 1500)"
  exit 0
fi

{
  echo "code-guard verify loop: .claude/verify.sh failed (attempt ${count}/${MAX_RETRY}). Fix the cause before finishing."
  if [ "$count" = "$MAX_RETRY" ]; then
    echo "This is the last verification. If you cannot fix it, report the failing check and the remaining problem to the user, then finish."
  fi
  echo "--- output (last 80 lines, at most 6000 bytes) ---"
  tail -n 80 <<<"$out" | tail -c 6000
} >&2
exit 2
