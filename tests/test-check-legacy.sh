#!/bin/bash
# Regression test for scripts/check-legacy.sh. Run it after changing the check.
set -uo pipefail
SCRIPTS="$(cd "$(dirname "$0")/../scripts" && pwd)"
hook="$SCRIPTS/check-legacy.sh"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/test-check-legacy.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT
fail=0
n=0
ng() { echo "FAIL: $1"; fail=1; }

# run <project dir>: result goes to RC / OUT / ERR; the user's settings are $tmp/cfg/settings.json
run() {
  n=$((n + 1))
  OUT="$(CLAUDE_CONFIG_DIR="$tmp/cfg" CLAUDE_PROJECT_DIR="$1" bash "$hook" 2>"$tmp/err" </dev/null)"
  RC=$?
  ERR="$(cat "$tmp/err")"
}
user() { mkdir -p "$tmp/cfg"; printf '%s\n' "$1" >"$tmp/cfg/settings.json"; }
proj() { mkdir -p "$tmp/$1/.claude"; printf '%s\n' "$3" >"$tmp/$1/.claude/$2"; }
quiet() { [ "$RC" = 0 ] && [ -z "$OUT" ] && [ -z "$ERR" ] || ng "$1 (rc=$RC out=$OUT err=$ERR)"; }
warns() {
  [ "$RC" = 0 ] || ng "$1: exit $RC (a warning must not fail the session)"
  grep -q 'systemMessage' <<<"$OUT" && grep -q "$2" <<<"$OUT" || ng "$1: no warning naming $2 (out=$OUT)"
}

mkdir -p "$tmp/none"
run "$tmp/none"; quiet "spoke with no settings"

# code-guard alone: silent
user '{"enabledPlugins":{"code-guard@claude-code-guard":true}}'
run "$tmp/none"; quiet "spoke although only code-guard is enabled"

# An old code-loops or code-workflow enabled in the user's settings: warn the user and the context
user '{"enabledPlugins":{"code-guard@claude-code-guard":true,"code-loops@claude-code-loops":true}}'
run "$tmp/none"; warns "code-loops enabled" 'code-loops@claude-code-loops'
jq -e '.hookSpecificOutput.hookEventName == "SessionStart" and (.hookSpecificOutput.additionalContext | length > 0)' <<<"$OUT" >/dev/null 2>&1 || ng "the warning is not valid SessionStart output (out=$OUT)"
grep -q 'review-loop' <<<"$OUT" || ng "the warning does not name the new skill"
user '{"enabledPlugins":{"code-workflow@claude-code-workflow":true,"code-guard@claude-code-workflow":true,"code-loops@claude-code-workflow":true}}'
run "$tmp/none"; warns "code-workflow layer enabled" 'code-workflow@claude-code-workflow'

# Switched off, or false: silent
user '{"enabledPlugins":{"code-loops@claude-code-loops":false}}'
run "$tmp/none"; quiet "spoke although code-loops is off"

# Enabled by the project settings, or switched off there after the user enabled it (the merge decides)
user '{}'
proj p1 settings.json '{"enabledPlugins":{"code-loops@x":true}}'
run "$tmp/p1"; warns "project enables code-loops" 'code-loops@x'
user '{"enabledPlugins":{"code-loops@claude-code-loops":true}}'
proj p2 settings.local.json '{"enabledPlugins":{"code-loops@claude-code-loops":false}}'
run "$tmp/p2"; quiet "spoke although the project switched code-loops off"

# Broken settings: silent, never a failure
user '{not json'
run "$tmp/none"; quiet "spoke on broken settings"

# HOME unset (set -u must not end the hook with an error), and a relative CLAUDE_CONFIG_DIR is read from where the session started
mkdir -p "$tmp/rel/cfgrel" "$tmp/rel/proj"
printf '%s\n' '{"enabledPlugins":{"code-loops@claude-code-loops":true}}' >"$tmp/rel/cfgrel/settings.json"
n=$((n + 1))
OUT="$(cd "$tmp/rel" && env -u HOME -u CLAUDE_CONFIG_DIR CLAUDE_PROJECT_DIR="$tmp/rel/proj" bash "$hook" 2>"$tmp/err" </dev/null)"; RC=$?
{ [ "$RC" = 0 ] && [ -z "$(cat "$tmp/err")" ] && [ -z "$OUT" ]; } || ng "HOME unset: rc=$RC out=$OUT err=$(cat "$tmp/err")"
n=$((n + 1))
OUT="$(cd "$tmp/rel" && env CLAUDE_CONFIG_DIR=cfgrel CLAUDE_PROJECT_DIR="$tmp/rel/proj" bash "$hook" 2>"$tmp/err" </dev/null)"; RC=$?
{ [ "$RC" = 0 ] && grep -q 'code-loops@claude-code-loops' <<<"$OUT"; } || ng "a relative CLAUDE_CONFIG_DIR was not read (rc=$RC out=$OUT)"

if [ "$fail" = 0 ]; then echo "all $n legacy check runs passed"; fi
exit "$fail"
