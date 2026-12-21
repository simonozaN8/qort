#!/usr/bin/env bash
# Paleidžia 20261222000005_friendly_match_results migraciją + testus produkcijoje VIENOJE
# transakcijoje, kuri visada baigiasi klaida (ALL_TESTS_PASSED = sėkmė), todėl
# niekas neišsaugoma. Naudojimas: supabase/tests/run_friendly_match_results_test.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -t friendly_match_results_test).sql"
trap 'rm -f "$tmp"' EXIT
{
  echo "BEGIN;"
  cat supabase/migrations/20261222000005_friendly_match_results.sql
  cat supabase/tests/20261222000005_friendly_match_results_test.sql
  echo "ROLLBACK;"
} > "$tmp"
out="$(supabase db query --remote --yes -f "$tmp" 2>&1 || true)"
echo "$out"
if grep -q "ALL_TESTS_PASSED" <<<"$out"; then
  echo ">>> ALL_TESTS_PASSED (transakcija atšaukta)"
else
  echo ">>> TESTAI NEPRAĖJO" >&2
  exit 1
fi
