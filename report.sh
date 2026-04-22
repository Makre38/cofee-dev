#!/usr/bin/env bash

set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  ./report.sh balance
  ./report.sh collected-people [--days N] [--since YYYY-MM-DD] [--until YYYY-MM-DD]

Reports:
  balance           Show current balance from balance.dat
  collected-people  Show people with collection entries in the selected period
EOF
}

error() {
  echo "Error: $*" >&2
  exit 1
}

ensure_files() {
  if [[ ! -f ledger.tsv ]]; then
    error "ledger.tsv not found"
  fi
  if [[ ! -f balance.dat ]]; then
    error "balance.dat not found"
  fi
}

subcommand="${1:-}"
if [[ -z "$subcommand" ]]; then
  usage
  exit 1
fi
shift || true

case "$subcommand" in
  balance)
    ensure_files
    printf 'Current balance: %s yen\n' "$(cat balance.dat)"
    ;;
  collected-people)
    ensure_files

    days=""
    since=""
    until=""

    while [[ $# -gt 0 ]]; do
      case "$1" in
        -d|--days)
          [[ $# -ge 2 ]] || error "--days requires a value"
          days="$2"
          shift 2
          ;;
        -s|--since)
          [[ $# -ge 2 ]] || error "--since requires a value"
          since="$2"
          shift 2
          ;;
        -u|--until)
          [[ $# -ge 2 ]] || error "--until requires a value"
          until="$2"
          shift 2
          ;;
        --help|-h)
          usage
          exit 0
          ;;
        *)
          error "Unknown argument: $1"
          ;;
      esac
    done

    [[ -z "$days" || "$days" =~ ^[0-9]+$ ]] || error "--days must be a non-negative integer"
    [[ -z "$since" || "$since" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || error "--since must be YYYY-MM-DD"
    [[ -z "$until" || "$until" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || error "--until must be YYYY-MM-DD"

    if [[ -n "$days" ]]; then
      if [[ -n "$since" ]]; then
        error "--days cannot be combined with --since"
      fi
      range_end="$until"
      if [[ -z "$range_end" ]]; then
        range_end="$(date +%F)"
      fi
      computed_since="$(date -d "$range_end - $days days" +%F)"
      since="$computed_since"
    fi

    declare -A latest=()
    declare -A count_map=()
    declare -A total_map=()
    declare -A seen=()
    declare -a people=()

    while IFS=$'\t' read -r row_id row_date row_kind row_category row_amount row_title row_person row_key row_note; do
      if [[ "$row_id" == "entry_id" ]]; then
        continue
      fi
      if [[ "$row_category" != "collection" || -z "$row_person" ]]; then
        continue
      fi
      if [[ -n "$since" && "$row_date" < "$since" ]]; then
        continue
      fi
      if [[ -n "$until" && "$row_date" > "$until" ]]; then
        continue
      fi

      count_map["$row_person"]=$(( ${count_map["$row_person"]:-0} + 1 ))
      total_map["$row_person"]=$(( ${total_map["$row_person"]:-0} + row_amount ))

      if [[ -z "${latest["$row_person"]:-}" || "$row_date" > "${latest["$row_person"]}" ]]; then
        latest["$row_person"]="$row_date"
      fi

      if [[ -z "${seen["$row_person"]:-}" ]]; then
        seen["$row_person"]=1
        people+=("$row_person")
      fi
    done < ledger.tsv

    if [[ ${#people[@]} -eq 0 ]]; then
      echo "No collection records found in the selected period."
      exit 0
    fi

    printf 'person_name\tlatest_collection\tcount\ttotal_amount\n'
    for person in "${people[@]}"; do
      printf '%s\t%s\t%s\t%s\n' \
        "$person" "${latest["$person"]}" "${count_map["$person"]}" "${total_map["$person"]}"
    done
    ;;
  --help|-h|help)
    usage
    ;;
  *)
    error "Unknown report: $subcommand"
    ;;
esac
