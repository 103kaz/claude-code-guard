#!/bin/bash
# code-guard: SessionStart. Warn when the plugins that code-guard replaced in 0.8.0 (code-loops, code-workflow) are still enabled.
# Both would run their own copy of the pre-push hook next to this plugin's, so a push is judged twice, and the old one only
# looks for /code-loops:review-loop. Reads enabledPlugins as Claude Code merges it: the user's settings, then the project's, per key.
# Prints a systemMessage (for the user) and additionalContext (for Claude) only when one is enabled. Never blocks: exit 0.
# When you change this, add cases to tests/test-check-legacy.sh and run it.
set -uo pipefail

command -v jq >/dev/null 2>&1 || exit 0
# The user's settings directory, fixed before the cd below (a relative CLAUDE_CONFIG_DIR is relative to where Claude Code started)
user_cfg="${CLAUDE_CONFIG_DIR:-${HOME:-/nonexistent-home}/.claude}/settings.json"
case $user_cfg in /*) ;; *) user_cfg="$PWD/$user_cfg" ;; esac
cd "${CLAUDE_PROJECT_DIR:-.}" 2>/dev/null || exit 0

merged='{}'
for f in "$user_cfg" .claude/settings.json .claude/settings.local.json; do
  [ -f "$f" ] || continue
  part=$(jq -c '(.enabledPlugins // {}) | if type == "object" then . else {} end' "$f" 2>/dev/null) || continue
  merged=$(jq -nc --argjson a "$merged" --argjson b "$part" '$a + $b' 2>/dev/null) || merged='{}'
done

old=$(jq -r 'to_entries | map(select((.key | test("^(code-loops|code-workflow)@")) and .value == true) | .key) | join(", ")' <<<"$merged" 2>/dev/null) || exit 0
[ -n "$old" ] || exit 0

msg="code-guard 0.8.0 includes code-loops and code-workflow, but ${old} is still enabled, so the pre-push hook runs twice and the old one does not know /code-guard:review-loop. Uninstall it (claude plugin uninstall) and remove it from enabledPlugins; use /code-guard:review-loop instead of /code-loops:review-loop."
jq -n --arg m "$msg" '{systemMessage: $m, hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $m}}'
exit 0
