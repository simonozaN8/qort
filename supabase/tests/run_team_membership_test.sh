#!/usr/bin/env bash
# Paleidžia 20261222000017_team_membership migraciją + testus produkcijoje VIENOJE
# transakcijoje, kuri visada baigiasi klaida (ALL_TESTS_PASSED = sėkmė), todėl
# niekas neišsaugoma. Naudojimas: supabase/tests/run_team_membership_test.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -t team_membership_test).sql"
trap 'rm -f "$tmp"' EXIT
{
  echo "BEGIN;"
  # Migracijos BEGIN/COMMIT išmetami, kad viskas liktų vienoje transakcijoje.
  grep -vxE 'BEGIN;|COMMIT;' supabase/migrations/20261222000017_team_membership.sql
  cat supabase/tests/20261222000017_team_membership_test.sql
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
