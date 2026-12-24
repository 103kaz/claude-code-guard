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

# reviewed_content_file <top of the repository> <HEAD>: the content of the working tree at the end of the
# review loop called at that commit, as tree hashes, one per line.
reviewed_content_file() {
  local key
  key=$(record_name "$1 $2")
  [ -n "$key" ] || return 1
  printf '%s/content-%s' "$(pre_push_state_dir)" "$key"
}

# worktree_trees <top of the repository>: the tree a commit of the whole working tree would have, without the
# untracked files and then with them. The index and the objects are temporary, so nothing is written to the
# repository (an untracked secret would stay in its objects), except what a clean filter stores by itself. Many or large untracked files are not copied.
worktree_trees() (
  cd "$1" 2>/dev/null || exit 1
  index=$(git rev-parse --git-path index) && objects=$(git rev-parse --git-path objects) || exit 1
  objects=$(cd "$objects" && pwd) || exit 1
  # What a killed run left behind (it may hold a copy of an untracked file).
  find "${TMPDIR:-/tmp}/" -maxdepth 1 -type d -name 'code-guard-review.*' -mmin +60 -exec rm -rf {} +
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/code-guard-review.XXXXXX" 2>/dev/null) || exit 1
  trap 'rm -rf "$tmp"' EXIT
  trap 'exit 1' HUP INT TERM
  # -p: git compares the time of the index with those of the files to find late edits.
  mkdir "$tmp/objects" && cp -p "$index" "$tmp/index" || exit 1
  export GIT_INDEX_FILE=$tmp/index GIT_OBJECT_DIRECTORY=$tmp/objects
  export GIT_ALTERNATE_OBJECT_DIRECTORIES=$objects
  # A split index would write its shared part to the repository. An fsmonitor and the hook for a changed index
  # (a file, or in the config) are programs that the repository can choose.
  tree_git() { git -c core.splitIndex=false -c core.fsmonitor=false -c hook.post-index-change.enabled=false -c core.hooksPath=/dev/null "$@"; }
  tree_git add -u . && tree_git write-tree || exit 1
  tree_git ls-files -z --others --exclude-standard | xargs -0 ls -lnd -- |
    awk '{ n++; size += $5 } END { exit (n > 1000 || size > 50 * 1024 * 1024) }' || exit 0
  tree_git add -A . && tree_git write-tree
) 2>/dev/null

# record_content <top of the repository> <HEAD>: record the content of the working tree for that commit, in
# place of an earlier one.
record_content() {
  local file trees
  file=$(reviewed_content_file "$1" "$2") || return 1
  rm -f "$file" 2>/dev/null
  trees=$(worktree_trees "$1")
  [ -n "$trees" ] || return 1
  { mkdir -p "$(pre_push_state_dir)" && printf '%s\n' "$trees" >"$file"; } 2>/dev/null
}

# content_reviewed <top of the repository> <HEAD>: whether that commit is one commit (not a merge) on top of
# one at which the loop was called, and holds just the content that was recorded there. With more commits, what
# only an earlier one holds would go unseen. The commit is read as it is stored, which is what a push sends:
# a replace ref or a graft makes other commands show another tree or parent.
content_reviewed() {
  local commit parents file tree
  commit=$(git -C "$1" --no-replace-objects cat-file commit "$2" 2>/dev/null) || return 1
  tree=$(printf '%s\n' "$commit" | sed -n -e '/^$/q' -e 's/^tree //p')
  parents=$(printf '%s\n' "$commit" | sed -n -e '/^$/q' -e 's/^parent //p')
  case $parents in '' | *[!0-9a-f]*) return 1 ;; esac # none, or several lines
  file=$(reviewed_content_file "$1" "$parents") && [ -n "$tree" ] && [ -r "$file" ] || return 1
  grep -Fqx -- "$tree" "$file"
}
