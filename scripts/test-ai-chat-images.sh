#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT
xcrun swiftc -parse-as-library MyHarness/domain/ai/AIMarkdownContent.swift \
  MyHarness/infra/media/AIChatImageLoader.swift Tests/AIChatImageRegression/Verify.swift \
  -o "$test_dir/check-images"
"$test_dir/check-images"
