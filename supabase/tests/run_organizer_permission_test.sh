#!/usr/bin/env bash
# Paleidžia 20261222000008_organizer_permission migraciją + testus produkcijoje VIENOJE
# transakcijoje, kuri visada baigiasi klaida (ALL_TESTS_PASSED = sėkmė), todėl
# niekas neišsaugoma. Naudojimas: supabase/tests/run_organizer_permission_test.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -t organizer_permission_test).sql"
trap 'rm -f "$tmp"' EXIT
{
  echo "BEGIN;"
  cat supabase/migrations/20261222000008_organizer_permission.sql
  cat supabase/tests/20261222000008_organizer_permission_test.sql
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
