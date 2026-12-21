#!/usr/bin/env bash
#
# One-time fix for a Docker Compose database that ran migrations V1-V5 before the
# DB_SCHEMA change. That change edited V1-V5, so the checksums Flyway stored no longer
# match and the flyway service fails with "Migration checksum mismatch".
#
# The script checks the database, then runs `flyway repair` only if the problems it
# finds are the ones this upgrade causes. See resources/db/README.md.
#
# Usage: resources/db/upgrade-configurable-schema.sh [--dev] [--yes]
#   --dev  This is a dev database: let Flyway load the changed sample data again.
#   --yes  Don't ask before running repair.

set -euo pipefail

# Migrations the DB_SCHEMA change edited. A mismatch on any other version is not ours.
EDITED_VERSIONS="1 2 3 4 5"

DEV=false
ASSUME_YES=false
for arg in "$@"; do
  case "$arg" in
    --dev) DEV=true ;;
    --yes | -y) ASSUME_YES=true ;;
    -h | --help)
      sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Unknown option: $arg (see --help)" >&2
      exit 2
      ;;
  esac
done

# Run from the repository root so docker compose reads the deployment's .env.
cd "$(dirname "$0")/../.."

flyway() {
  # -T: no TTY, so the output can be parsed. Flyway prints its errors to stderr, so keep
  # stderr, but drop Compose's own log lines (unset .env variables and the like).
  docker compose run --rm -T flyway "$@" 2>&1 | { grep -v '^time=".*level=' || true; }
}

# Sorts `flyway validate` output into:
#   MISMATCHED  versions with a checksum mismatch
#   SAMPLE_DATA true if the sample data would run again
#   OTHER       any other validation error, one per line
classify() {
  local output="$1"
  MISMATCHED=$(printf '%s\n' "$output" |
    sed -n 's/^Migration checksum mismatch for migration version \([0-9.]*\)$/\1/p' | tr '\n' ' ')
  SAMPLE_DATA=false
  if printf '%s\n' "$output" | grep -q '^Detected .*repeatable migration.*: sample data\.$'; then
    SAMPLE_DATA=true
  fi
  OTHER=$(printf '%s\n' "$output" |
    grep -E '^(Detected|Migration )' |
    grep -v '^Migration checksum mismatch for migration version ' |
    grep -v '^Detected .*repeatable migration.*: sample data\.$' || true)
}

is_edited_version() {
  case " $EDITED_VERSIONS " in *" $1 "*) return 0 ;; *) return 1 ;; esac
}

fail() {
  echo
  echo "Stopped: $1" >&2
  if [ -n "${2:-}" ]; then
    echo >&2
    echo "Flyway output:" >&2
    printf '%s\n' "$2" >&2
  fi
  exit 1
}

sample_data_hint() {
  cat >&2 <<'EOF'
Flyway would load the dev sample data into this database again. If this is not a
dev machine, add this line to .env and run the script again:

    FLYWAY_LOCATIONS=filesystem:/flyway/sql

If it is a dev database, run the script again with --dev.
EOF
}

echo "Checking the database with flyway info and flyway validate..."

info=$(flyway info) || fail "flyway info failed. Check the database settings in .env (DB_HOST, DB_PORT, PG_DB_NAME, DB_SCHEMA)." "$info"
if printf '%s\n' "$info" | grep -q '| Failed '; then
  fail "a migration has failed before. repair would delete its record, so fix it by hand first." "$info"
fi

if validate=$(flyway validate); then
  echo "flyway validate passed. Nothing to do."
  exit 0
fi
classify "$validate"

if [ -z "$MISMATCHED" ] && [ "$SAMPLE_DATA" = false ] && [ -z "$OTHER" ]; then
  fail "flyway validate failed for a reason this script doesn't handle." "$validate"
fi
if [ -n "$OTHER" ]; then
  fail "flyway validate found problems other than the expected checksum mismatches." "$validate"
fi
for version in $MISMATCHED; do
  is_edited_version "$version" ||
    fail "migration V$version has a checksum mismatch, but the DB_SCHEMA change only edited V1-V5." "$validate"
done
if [ "$SAMPLE_DATA" = true ] && [ "$DEV" = false ]; then
  echo >&2
  sample_data_hint
  exit 1
fi
if [ -z "$MISMATCHED" ]; then
  echo "No checksum mismatches. The sample data will load again on the next migrate (--dev)."
  exit 0
fi

echo
echo "Found checksum mismatches for migration versions: $MISMATCHED"
echo "flyway repair will update these checksums in flyway_schema_history."
echo "It doesn't run any migration SQL or change your tables or data."
if [ "$ASSUME_YES" = false ]; then
  if [ ! -t 0 ]; then
    fail "no terminal to confirm on. Run again with --yes."
  fi
  printf 'Run flyway repair now? [y/N] '
  read -r answer
  case "$answer" in
    y | Y | yes | YES) ;;
    *)
      echo "Nothing changed."
      exit 1
      ;;
  esac
fi

repair=$(flyway repair) || fail "flyway repair failed." "$repair"
echo "flyway repair finished."

echo "Checking again with flyway validate..."
if validate=$(flyway validate); then
  echo "Done. flyway validate passes, and the stack can start."
  exit 0
fi
classify "$validate"
if [ -z "$MISMATCHED" ] && [ -z "$OTHER" ] && [ "$SAMPLE_DATA" = true ] && [ "$DEV" = true ]; then
  echo "Done. The checksums match. The sample data will load again when the stack starts (--dev)."
  exit 0
fi
fail "flyway validate still fails after repair." "$validate"
