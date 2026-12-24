#!/usr/bin/env bash
# Fails while any file in a person's task list is missing or still a prompt.
set -euo pipefail
list="docs/tasks/p0-$1.md"
[[ -f $list ]] || { echo "Missing $list"; exit 1; }
bad=0
while IFS= read -r f; do
  if [[ ! -f $f ]]; then
    echo "  missing:         $f"; bad=1
  elif grep -q "PROMPT FOR LLM IMPLEMENTATION" "$f"; then
    echo "  not implemented: $f"; bad=1
  fi
done < <(sed -n 's/^- \[.\] //p' "$list" | tr -d '\r')
if ((bad)); then echo "Finish these files (and delete their prompt blocks)."; fi
exit "$bad"
