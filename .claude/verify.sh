#!/bin/bash
# code-guard の検証ループが走らせる。tests/ の全テストを流す (約 90 秒)。失敗したテストは、その出力を末尾に出して止める
set -euo pipefail
cd "$(dirname "$0")/.."
# CI (.github/workflows/ci.yml) と同じファイルを調べる。数秒で終わるので、テストより先に走らせる
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck scripts/pre-push-review.sh scripts/record-review.sh scripts/lib/review-record.sh scripts/check-legacy.sh
else
  echo "verify: shellcheck が無いので、飛ばした" >&2
fi
for t in test-guard test-verify test-pre-push-review test-check-deps test-check-enabled test-chain test-pr-title test-defaults test-check-legacy; do
  out="$(bash "tests/$t.sh" 2>&1)" || { printf '%s\n' "$out" | tail -40; echo "FAILED: tests/$t.sh" >&2; exit 1; }
done
