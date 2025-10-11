#!/usr/bin/env zsh
# macOS zsh script to build a <set_name>.context file from a "context.ini" config.

set -euo pipefail
setopt null_glob extended_glob

usage() {
  cat <<'USAGE'
Usage:
  context <set_name> [--config /path/to/context.ini]

Details:
  - Looks for a file named "context.ini" by searching upward from $PWD, unless --config is provided.
  - File paths in the config are resolved relative to the directory containing the config file.
  - Output is written to ./<set_name>.context (your current working directory).

Config format (INI-style):
  [myset]
  src/index.js
  src/utils/*.js
  # comments and blank lines allowed
USAGE
}

# --- Locate arguments ---
if (( $# < 1 )); then
  usage
  exit 1
fi

SET_NAME=""
CONFIG_ARG=""

for arg in "$@"; do
  if [[ "$arg" == "--help" || "$arg" == "-h" ]]; then
    usage; exit 0
  fi
done

# Parse minimal flags: first non-flag is set name; optional --config PATH
i=1
while (( i <= $# )); do
  case "${@[i]}" in
    --config)
      (( i++ ))
      if (( i > $# )); then
        print -u2 "error: --config requires a path"
        exit 2
      fi
      CONFIG_ARG="${@[i]}"
      ;;
    --help|-h)
      usage; exit 0
      ;;
    -*)
      print -u2 "error: unknown option: ${@[i]}"
      exit 2
      ;;
    *)
      if [[ -z "$SET_NAME" ]]; then
        SET_NAME="${@[i]}"
      else
        print -u2 "error: unexpected extra argument: ${@[i]}"
        exit 2
      fi
      ;;
  esac
  (( i++ ))
done

if [[ -z "$SET_NAME" ]]; then
  print -u2 "error: missing <set_name>"
  usage
  exit 2
fi

# --- Find the config file ---
find_config_upwards() {
  local dir="$PWD"
  while true; do
    if [[ -f "$dir/context.ini" ]]; then
      print -r -- "$dir/context.ini"
      return 0
    fi
    if [[ "$dir" == "/" ]]; then
      return 1
    fi
    dir="$(dirname "$dir")"
  done
}

if [[ -n "$CONFIG_ARG" ]]; then
  CONFIG_FILE="$CONFIG_ARG"
  if [[ ! -f "$CONFIG_FILE" ]]; then
    print -u2 "error: specified --config not found: $CONFIG_FILE"
    exit 3
  fi
else
  if ! CONFIG_FILE="$(find_config_upwards)"; then
    print -u2 "error: could not find a 'context.ini' file starting from $PWD"
    exit 3
  fi
fi

BASE_DIR="$(cd -- "$(dirname "$CONFIG_FILE")" && pwd)"

# --- Extract paths from the requested section ---
get_section_lines() {
  awk -v section="$SET_NAME" '
  function ltrim(s){ sub(/^[ \t\r\n]+/,"",s); return s }
  function rtrim(s){ sub(/[ \t\r\n]+$/,"",s); return s }
  function trim(s){ return rtrim(ltrim(s)) }
  BEGIN { insec=0 }
  {
    line=$0
    sub(/\r$/,"",line)
    if (match(line, /^\s*\[/)) {
      sec=line
      gsub(/[\[\]]/,"",sec)
      sec=trim(sec)
      insec = (sec==section)
      next
    }
    if (!insec) next
    if (match(line, /^\s*#/)) next
    if (match(line, /^\s*$/)) next
    sub(/[ \t]+#.*/, "", line)
    line=trim(line)
    if (length(line)>0) print line
  }' "$CONFIG_FILE"
}

paths=()
while IFS= read -r line; do
  [[ -z "$line" ]] && continue
  paths+=("$line")
done < <(get_section_lines)

if (( ${#paths} == 0 )); then
  print -u2 "error: set [$SET_NAME] not found or empty in $CONFIG_FILE"
  exit 4
fi

# --- Expand globs relative to BASE_DIR and gather files ---
expanded_files=()
cd "$BASE_DIR"

for pattern in "${paths[@]}"; do
  local_matches=(${~pattern})
  if (( ${#local_matches} == 0 )); then
    print -u2 "warning: no matches for pattern: $pattern"
    continue
  fi
  for f in "${local_matches[@]}"; do
    if [[ -f "$f" ]]; then
      expanded_files+=("$f")
    else
      print -u2 "warning: skipping non-regular path: $f"
    fi
  done
done

# Deduplicate while preserving order
unique_files=()
typeset -A seen
for f in "${expanded_files[@]}"; do
  rel="${f/#$BASE_DIR\//}"
  if [[ -z "${seen[$rel]-}" ]]; then
    seen[$rel]=1
    unique_files+=("$rel")
  fi
done

if (( ${#unique_files} == 0 )); then
  print -u2 "error: no files to write for set [$SET_NAME]"
  exit 5
fi

# --- Write output ---
OUT_FILE="$PWD/$SET_NAME.context"
: > "$OUT_FILE"

for rel in "${unique_files[@]}"; do
  # print filename and add a blank line before content
  print -r -- "$rel" >> "$OUT_FILE"
  printf "\n" >> "$OUT_FILE"
  if ! cat -- "$rel" >> "$OUT_FILE" 2>/dev/null; then
    print -u2 "warning: failed to read $rel"
  fi
  # add one blank line after each file’s contents
  printf "\n\n" >> "$OUT_FILE"
done

print "Wrote: $OUT_FILE"
