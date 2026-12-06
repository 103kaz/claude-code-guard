#!/bin/bash
# code-guard の検証ループが走らせる。tests/ の全テストを流す (約 90 秒)。失敗したテストは、その出力を末尾に出して止める
set -euo pipefail
cd "$(dirname "$0")/.."
for t in test-guard test-verify test-pre-push-review test-check-deps test-check-enabled test-chain test-pr-title test-defaults test-check-legacy; do
  out="$(bash "tests/$t.sh" 2>&1)" || { printf '%s\n' "$out" | tail -40; echo "FAILED: tests/$t.sh" >&2; exit 1; }
done
