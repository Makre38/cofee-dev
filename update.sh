#!/usr/bin/env bash

set -euo pipefail

readonly LEDGER_HEADER=$'entry_id\tdate\tkind\tcategory\tamount\ttitle\tperson_name\tperson_key\tnote'
readonly LEGACY_LEDGER_HEADER=$'date\tkind\tcategory\tamount\ttitle\tperson_name\tperson_key\tnote'

usage() {
  cat <<'EOF'
Usage:
  ./update.sh add --category collection --amount 1000 --title "Spring collection" --person "Sato" [--date YYYY-MM-DD] [--key KEY] [--note TEXT]
  ./update.sh add --category expense --amount 800 --title "Notebook purchase" [--date YYYY-MM-DD] [--note TEXT]
  ./update.sh add --category other --kind income --amount 500 --title "Donation" [--person "Tanaka"] [--date YYYY-MM-DD] [--key KEY] [--note TEXT]
  ./update.sh amend --id 2604.001 [--date YYYY-MM-DD] [--amount N] [--title TEXT] [--person TEXT] [--key KEY] [--note TEXT]
  ./update.sh --category collection --amount 1000 --title "Spring collection" --person "Sato"

Subcommands:
  add        Add a new ledger entry
  amend      Amend an existing entry by entry_id

Options:
  -h          Show this help
  --id        Entry ID for amend (YYMM.NNN)
  -c          Short for --category
  --category  collection | expense | other
  --kind      income | expense
  -a          Short for --amount
  --amount    Positive integer amount in yen
  -t          Short for --title
  --title     Short description
  -p          Short for --person
  --person    Required for collection
  --key       Optional person key
  --note      Optional note
  --date      YYYY-MM-DD (defaults to today for add)
  --no-commit Update files but skip git commit even inside a git repository
  --help      Show this help
EOF
}

error() {
  echo "Error: $*" >&2
  exit 1
}

ensure_file() {
  local path="$1"
  local content="$2"
  if [[ ! -f "$path" ]]; then
    printf '%s\n' "$content" > "$path"
  fi
}

is_valid_date() {
  [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]
}

validate_text_fields() {
  local value
  for value in "$@"; do
    if [[ "$value" == *$'\t'* ]]; then
      error "Tabs are not allowed in text fields"
    fi
  done
}

normalize_entry() {
  local category_ref="$1"
  local -n kind_ref="$2"
  local -n person_name_ref="$3"

  case "$category_ref" in
    collection)
      kind_ref="income"
      [[ -n "$person_name_ref" ]] || error "--person is required for collection"
      ;;
    expense)
      kind_ref="expense"
      ;;
    other)
      [[ "$kind_ref" == "income" || "$kind_ref" == "expense" ]] || error "--kind must be income or expense for other"
      ;;
    *)
      error "--category must be collection, expense, or other"
      ;;
  esac
}

validate_entry() {
  local entry_date="$1"
  local amount="$2"
  local category="$3"
  local kind="$4"
  local title="$5"
  local person_name="$6"
  local person_key="$7"
  local note="$8"

  [[ -n "$category" ]] || error "--category is required"
  [[ -n "$amount" ]] || error "--amount is required"
  [[ -n "$title" ]] || error "--title is required"
  [[ "$amount" =~ ^[0-9]+$ ]] || error "--amount must be a positive integer"
  is_valid_date "$entry_date" || error "--date must be YYYY-MM-DD"
  validate_text_fields "$title" "$person_name" "$person_key" "$note"
  case "$category" in
    collection)
      [[ "$kind" == "income" ]] || error "collection entries must use kind=income"
      [[ -n "$person_name" ]] || error "--person is required for collection"
      ;;
    expense)
      [[ "$kind" == "expense" ]] || error "expense entries must use kind=expense"
      ;;
    other)
      [[ "$kind" == "income" || "$kind" == "expense" ]] || error "--kind must be income or expense for other"
      ;;
    *)
      error "--category must be collection, expense, or other"
      ;;
  esac
}

recalculate_balance() {
  awk -F '\t' '
    NR == 1 { next }
    $3 == "income" { sum += $5 }
    $3 == "expense" { sum -= $5 }
    END { print sum + 0 }
  ' ledger.tsv > balance.dat
}

format_commit_value() {
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  if [[ -z "$value" ]]; then
    printf '""'
  elif [[ "$value" =~ ^[A-Za-z0-9._-]+$ ]]; then
    printf '%s' "$value"
  else
    printf '"%s"' "$value"
  fi
}

next_entry_id() {
  local target_date="$1"
  local prefix seq max_seq row_id

  prefix="$(date -d "$target_date" +%y%m)"
  max_seq=0

  while IFS=$'\t' read -r row_id _rest; do
    [[ "$row_id" == "entry_id" ]] && continue
    [[ "$row_id" =~ ^${prefix}\.[0-9]{3}$ ]] || continue
    seq="${row_id#*.}"
    seq=$((10#$seq))
    if (( seq > max_seq )); then
      max_seq="$seq"
    fi
  done < ledger.tsv

  printf '%s.%03d' "$prefix" $((max_seq + 1))
}

migrate_legacy_ledger() {
  local header tmp_file

  ensure_file "ledger.tsv" "$LEDGER_HEADER"
  ensure_file "balance.dat" "0"

  header="$(head -n 1 ledger.tsv)"
  if [[ "$header" == "$LEDGER_HEADER" ]]; then
    return
  fi
  if [[ "$header" != "$LEGACY_LEDGER_HEADER" ]]; then
    error "Unsupported ledger.tsv header"
  fi

  tmp_file="$(mktemp)"
  printf '%s\n' "$LEDGER_HEADER" > "$tmp_file"
  awk -F '\t' -v OFS='\t' '
    function make_id(date_str, seq, yymm) {
      gsub(/-/, "", date_str)
      yymm = substr(date_str, 3, 4)
      seq = ++counts[yymm]
      return sprintf("%s.%03d", yymm, seq)
    }
    NR == 1 { next }
    { print make_id($1), $1, $2, $3, $4, $5, $6, $7, $8 }
  ' ledger.tsv >> "$tmp_file"
  mv "$tmp_file" ledger.tsv
}

git_commit_if_needed() {
  local commit_message="$1"

  if [[ $skip_commit -eq 1 ]]; then
    return
  fi

  if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git add ledger.tsv balance.dat
    git commit -m "$commit_message"
  else
    echo "Not inside a git repository; files were updated without a commit." >&2
  fi
}

subcommand="${1:-add}"
if [[ $# -gt 0 ]]; then
  case "$1" in
    add|amend)
      subcommand="$1"
      shift
      ;;
    --help|-h|help)
      usage
      exit 0
      ;;
    --*)
      subcommand="add"
      ;;
    *)
      error "Unknown subcommand: $1"
      ;;
  esac
fi

skip_commit=0
migrate_legacy_ledger

case "$subcommand" in
  add)
    category=""
    kind=""
    amount=""
    title=""
    person_name=""
    person_key=""
    note=""
    entry_date="$(date +%F)"

    while [[ $# -gt 0 ]]; do
      case "$1" in
        -c|--category)
          [[ $# -ge 2 ]] || error "--category requires a value"
          category="$2"
          shift 2
          ;;
        --kind)
          [[ $# -ge 2 ]] || error "--kind requires a value"
          kind="$2"
          shift 2
          ;;
        -a|--amount)
          [[ $# -ge 2 ]] || error "--amount requires a value"
          amount="$2"
          shift 2
          ;;
        -t|--title)
          [[ $# -ge 2 ]] || error "--title requires a value"
          title="$2"
          shift 2
          ;;
        -p|--person)
          [[ $# -ge 2 ]] || error "--person requires a value"
          person_name="$2"
          shift 2
          ;;
        --key)
          [[ $# -ge 2 ]] || error "--key requires a value"
          person_key="$2"
          shift 2
          ;;
        --note)
          [[ $# -ge 2 ]] || error "--note requires a value"
          note="$2"
          shift 2
          ;;
        --date)
          [[ $# -ge 2 ]] || error "--date requires a value"
          entry_date="$2"
          shift 2
          ;;
        --no-commit)
          skip_commit=1
          shift
          ;;
        --help|-h)
          usage
          exit 0
          ;;
        *)
          error "Unknown argument for add: $1"
          ;;
      esac
    done

    normalize_entry "$category" kind person_name
    validate_entry "$entry_date" "$amount" "$category" "$kind" "$title" "$person_name" "$person_key" "$note"
    entry_id="$(next_entry_id "$entry_date")"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
      "$entry_id" "$entry_date" "$kind" "$category" "$amount" "$title" "$person_name" "$person_key" "$note" \
      >> ledger.tsv

    recalculate_balance
    balance="$(cat balance.dat)"
    commit_message="$category $amount円 $title | balance $balance円"
    if [[ "$category" == "other" ]]; then
      commit_message="other $kind $amount円 $title | balance $balance円"
    fi
    if [[ -n "$person_name" ]]; then
      commit_message="$commit_message | $person_name"
    fi
    git_commit_if_needed "$commit_message"
    printf 'Recorded entry %s. Current balance: %s yen\n' "$entry_id" "$balance"
    ;;
  amend)
    target_id=""
    new_date=""
    new_amount=""
    new_title=""
    new_person_name=""
    new_person_key=""
    new_note=""

    while [[ $# -gt 0 ]]; do
      case "$1" in
        --id)
          [[ $# -ge 2 ]] || error "--id requires a value"
          target_id="$2"
          shift 2
          ;;
        --date)
          [[ $# -ge 2 ]] || error "--date requires a value"
          new_date="$2"
          shift 2
          ;;
        -a|--amount)
          [[ $# -ge 2 ]] || error "--amount requires a value"
          new_amount="$2"
          shift 2
          ;;
        -t|--title)
          [[ $# -ge 2 ]] || error "--title requires a value"
          new_title="$2"
          shift 2
          ;;
        -p|--person)
          [[ $# -ge 2 ]] || error "--person requires a value"
          new_person_name="$2"
          shift 2
          ;;
        --key)
          [[ $# -ge 2 ]] || error "--key requires a value"
          new_person_key="$2"
          shift 2
          ;;
        --note)
          [[ $# -ge 2 ]] || error "--note requires a value"
          new_note="$2"
          shift 2
          ;;
        --no-commit)
          skip_commit=1
          shift
          ;;
        --help|-h)
          usage
          exit 0
          ;;
        *)
          error "Unknown argument for amend: $1"
          ;;
      esac
    done

    [[ -n "$target_id" ]] || error "--id is required for amend"
    [[ "$target_id" =~ ^[0-9]{4}\.[0-9]{3}$ ]] || error "--id must match YYMM.NNN"

    declare -A old_entry=()
    found=0
    while IFS=$'\t' read -r row_id row_date row_kind row_category row_amount row_title row_person row_key row_note; do
      if [[ "$row_id" == "entry_id" ]]; then
        continue
      fi
      if [[ "$row_id" == "$target_id" ]]; then
        old_entry[date]="$row_date"
        old_entry[kind]="$row_kind"
        old_entry[category]="$row_category"
        old_entry[amount]="$row_amount"
        old_entry[title]="$row_title"
        old_entry[person_name]="$row_person"
        old_entry[person_key]="$row_key"
        old_entry[note]="$row_note"
        found=1
        break
      fi
    done < ledger.tsv

    (( found == 1 )) || error "Entry not found: $target_id"
    [[ -n "$new_date$new_amount$new_title$new_person_name$new_person_key$new_note" ]] || error "No changes specified for amend"

    updated_date="${old_entry[date]}"
    updated_kind="${old_entry[kind]}"
    updated_category="${old_entry[category]}"
    updated_amount="${old_entry[amount]}"
    updated_title="${old_entry[title]}"
    updated_person_name="${old_entry[person_name]}"
    updated_person_key="${old_entry[person_key]}"
    updated_note="${old_entry[note]}"

    [[ -z "$new_date" ]] || updated_date="$new_date"
    [[ -z "$new_amount" ]] || updated_amount="$new_amount"
    [[ -z "$new_title" ]] || updated_title="$new_title"
    [[ -z "$new_person_name" ]] || updated_person_name="$new_person_name"
    [[ -z "$new_person_key" ]] || updated_person_key="$new_person_key"
    [[ -z "$new_note" ]] || updated_note="$new_note"

    normalize_entry "$updated_category" updated_kind updated_person_name
    validate_entry "$updated_date" "$updated_amount" "$updated_category" "$updated_kind" "$updated_title" "$updated_person_name" "$updated_person_key" "$updated_note"

    declare -a changed_fields=()
    declare -a field_order=(date amount title person_name person_key note)
    declare -A new_entry=(
      [date]="$updated_date"
      [amount]="$updated_amount"
      [title]="$updated_title"
      [person_name]="$updated_person_name"
      [person_key]="$updated_person_key"
      [note]="$updated_note"
    )

    for field in "${field_order[@]}"; do
      if [[ "${old_entry[$field]}" != "${new_entry[$field]}" ]]; then
        changed_fields+=("$field:$(format_commit_value "${old_entry[$field]}")->$(format_commit_value "${new_entry[$field]}")")
      fi
    done

    [[ ${#changed_fields[@]} -gt 0 ]] || error "No effective changes for amend"

    tmp_file="$(mktemp)"
    while IFS= read -r line; do
      if [[ "$line" == "$target_id"$'\t'* ]]; then
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
          "$target_id" "$updated_date" "$updated_kind" "$updated_category" "$updated_amount" "$updated_title" "$updated_person_name" "$updated_person_key" "$updated_note" \
          >> "$tmp_file"
      else
        printf '%s\n' "$line" >> "$tmp_file"
      fi
    done < ledger.tsv
    mv "$tmp_file" ledger.tsv

    recalculate_balance
    balance="$(cat balance.dat)"
    commit_message="amend id=$target_id ${changed_fields[*]} balance=$balance"
    git_commit_if_needed "$commit_message"
    printf 'Amended entry %s. Current balance: %s yen\n' "$target_id" "$balance"
    ;;
  *)
    error "Unknown subcommand: $subcommand"
    ;;
esac
