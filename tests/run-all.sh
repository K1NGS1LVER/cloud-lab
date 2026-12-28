#!/usr/bin/env bash
# Run every Cloud Lab test suite. Start the emulators first: ./emu start
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source "$ROOT/env.sh"

fail=0
run() {
  echo
  echo "================================================================"
  echo "== $1"
  echo "================================================================"
  shift
  "$@" || fail=1
}

run "App self-tests (Swift)" app/CloudLab --selftest
run "Python unit tests" python3 tests/test_units.py
run "Metamorphic tests" python3 tests/test_metamorphic.py
run "Adversarial tests" python3 tests/test_adversarial.py
run "Floci feature tests" python3 floci-feature-test.py
if [ -x "$ROOT/.venv-sdk/bin/python" ]; then
  run "Performance tests" "$ROOT/.venv-sdk/bin/python" tests/test_performance.py
  run "Integration tests" "$ROOT/.venv-sdk/bin/python" tests/test_integration.py
  run "SDK smoke test" "$ROOT/.venv-sdk/bin/python" sdk-smoke-test.py
else
  echo "SKIP performance/integration/sdk-smoke: create .venv-sdk with pip install -r requirements-sdk.txt"
fi

echo
if [ "$fail" -eq 0 ]; then echo "ALL SUITES PASSED"; else echo "ONE OR MORE SUITES FAILED"; fi
exit "$fail"
