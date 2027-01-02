#!/usr/bin/env bash
# Verify gate for Foundry: static analysis plus the full test suite.
# Run from anywhere: ./tool/verify.sh
set -euo pipefail

cd "$(dirname "$0")/.."

dart analyze
dart test
