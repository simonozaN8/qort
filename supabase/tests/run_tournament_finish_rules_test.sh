#!/usr/bin/env bash
# Paleidžia 20261222000009_tournament_finish_rules migraciją + testus produkcijoje VIENOJE
# transakcijoje, kuri visada baigiasi klaida (ALL_TESTS_PASSED = sėkmė), todėl
# niekas neišsaugoma. Naudojimas: supabase/tests/run_tournament_finish_rules_test.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -t tournament_finish_rules_test).sql"
trap 'rm -f "$tmp"' EXIT
{
  echo "BEGIN;"
  cat supabase/migrations/20261222000009_tournament_finish_rules.sql
  cat supabase/tests/20261222000009_tournament_finish_rules_test.sql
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
