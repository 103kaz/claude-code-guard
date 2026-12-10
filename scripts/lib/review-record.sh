# shellcheck shell=bash
# Shared by pre-push-review.sh and record-review.sh: where the records of the pre-push review live.

pre_push_state_dir() {
  printf '%s' "${CLAUDE_PLUGIN_DATA:-${CLAUDE_CONFIG_DIR:-${HOME}/.claude}/plugins/data/code-guard}/pre-push"
}

# record_name <text>: a short name for a record file.
record_name() {
  printf '%s' "$1" | { shasum || sha1sum || cksum; } 2>/dev/null | cut -d' ' -f1
}

# reviewed_marker <top of the repository> <HEAD>: the record that the review loop was called at that commit.
reviewed_marker() {
  local key
  key=$(record_name "$1 $2")
  [ -n "$key" ] || return 1
  printf '%s/reviewed-%s' "$(pre_push_state_dir)" "$key"
}
