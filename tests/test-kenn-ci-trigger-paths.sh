#!/usr/bin/env bash
# Tests that .github/workflows/kenn.yml runs on a change to any input of the
# gate it runs. A path the lists miss is a change that merges with no run, and
# an absent run looks the same as a passing one.
#
# The expected inputs are derived, not listed here:
#   1. every repo-relative path a `run:` step names (the scripts it calls);
#   2. for each of those that exists, every path it names relative to the
#      repo root or to its own directory: `$VAR/<path>` where VAR is assigned
#      from `dirname ... /..` (the root), or `$(dirname ...)/<path>`;
#   3. the workflow file itself, which holds the commands.
# And push's paths must equal pull_request's, so a change is checked before
# merge and not only after it, and no entry may be a `!` exclusion.
#
# Limits: (2) sees only those two spellings, so a path built another way (a
# loop over names, `cd` then a relative path) is not expected, and it does not
# recurse into the files it finds. (1) sees a path only as a bare word holding
# a `/`. A path it misses is unchecked and the suite still passes: it fails
# open there.
#
# Mutation pair (ADR-0005 §2 in xorq-labs/devcontainer; runs of 2027-01-02):
#   FORM-ONLY: swap `nix/kenn/**` and `bin/bump-kenn` in BOTH lists, add a
#   comment line between them, and fold the guard's `run:` into `run: >-` on
#   the next line: green, 10 passed, unchanged.
#   SEMANTIC, in a form this suite does not write: comment out
#   `- bin/bump-kenn` in both lists (`# - bin/bump-kenn`): red, 9 passed,
#   1 failed, on "bin/bump-kenn is a trigger path".
#   The exclusion refusal: `- '!nix/kenn/sources.json'` after `- bin/bump-kenn`
#   in both lists is red on "no paths entry is an exclusion"; the suite without
#   that check stayed green, 9 passed, on the same edit.
#
# Needs bash, awk, grep, sed and GNU realpath. Usage: tests/test-kenn-ci-trigger-paths.sh
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd -P)
workflow_rel=.github/workflows/kenn.yml
workflow=$repo/$workflow_rel
self_rel=tests/$(basename "$0")
failures=0
passes=0

pass() { passes=$((passes + 1)); echo "ok: $1"; }
fail() { failures=$((failures + 1)); echo "FAIL: $1"; shift; for l in "$@"; do echo "    $l"; done; }

[ -f "$workflow" ] || { echo "FAIL: $workflow_rel not found"; exit 1; }

# One entry per line from an `on:` event's `paths:` list. Not a YAML parse:
# the file's shape is fixed (two-space event, four-space key, six-space items).
event_paths() {
    awk -v event="  $1:" '
        $0 == event { in_event = 1; next }
        in_event && /^  [a-z_]+:/ { in_event = 0 }
        in_event && /^    paths:/ { in_paths = 1; next }
        in_paths && /^      #/ { next }
        in_paths && /^      - / { sub(/^      - /, ""); gsub(/^'"'"'|'"'"'$/, ""); print; next }
        in_paths { in_paths = 0 }
    ' "$workflow"
}

# Every line of every `run:` step: the value of `run: <cmd>`, or the lines
# indented under `run: |`.
run_lines() {
    awk '
        in_block {
            match($0, /^ */)
            if ($0 ~ /^ *$/) next
            if (RLENGTH > indent) { print; next }
            in_block = 0
        }
        /^ *(- )?run: *[|>][-+]? *$/ { match($0, /^ */); indent = RLENGTH; in_block = 1; next }
        /^ *(- )?run: / { sub(/^ *(- )?run: */, ""); print }
    ' "$workflow"
}

# Covered = listed, or under a listed `dir/**`, exclusions applied in list
# order: GitHub's matcher is last-match-wins. A directory that exists is
# covered when a file inside it would be.
matches() { # <entry> <needle>
    [ "$1" = "$2" ] && return 0
    case $1 in *'/**') [ "${2#"${1%'/**'}"/}" != "$2" ] && return 0 ;; esac
    return 1
}
covered() { # <path>
    local needle=$1 entry c=1
    [ -d "$repo/$needle" ] && needle=$needle/x
    for entry in "${push_paths[@]}"; do
        case $entry in
            '!'*) matches "${entry#!}" "$needle" && c=1 ;;
            *) matches "$entry" "$needle" && c=0 ;;
        esac
    done
    return "$c"
}

mapfile -t push_paths < <(event_paths push)
mapfile -t pr_paths < <(event_paths pull_request)
if [ "${#push_paths[@]}" -gt 0 ] && [ "${#pr_paths[@]}" -gt 0 ]; then
    pass "both paths lists were found"
else
    fail "both paths lists were found" "push: ${#push_paths[@]} entries, pull_request: ${#pr_paths[@]}"
fi
if [ "$(printf '%s\n' "${push_paths[@]}")" = "$(printf '%s\n' "${pr_paths[@]}")" ]; then
    pass "push and pull_request trigger on the same paths"
else
    fail "push and pull_request trigger on the same paths" \
        "a path only on push is first checked after it merges"
fi

# An exclusion is refused outright. `covered` checks a directory as one file
# inside it, so `'!nix/kenn/sources.json'` under `nix/kenn/**` would leave the
# directory reported covered while a change to that file runs nothing.
excl=$(printf '%s\n' "${push_paths[@]}" "${pr_paths[@]}" | grep '^!' || true)
if [ -z "$excl" ]; then
    pass "no paths entry is an exclusion"
else
    fail "no paths entry is an exclusion" "found: $(echo "$excl" | sort -u | tr '\n' ' ')" \
        "this suite cannot tell which inputs an exclusion drops; list the kept paths instead"
fi

# (1) Bare words containing a `/`, after stripping quotes, that are not a
# variable, an absolute path, an option or an annotation.
mapfile -t run_paths < <(run_lines | tr -s ' \t' '\n' | sed -e 's/^["'"'"']//' -e 's/["'"'"';]*$//' \
    | grep -E '^[A-Za-z0-9_.][A-Za-z0-9_.-]*(/[A-Za-z0-9_.-]+)+$' | sort -u || true)
if [ "${#run_paths[@]}" -gt 0 ]; then
    pass "run steps name repo paths (${#run_paths[@]})"
else
    fail "run steps name repo paths" "found none, so nothing below would be checked"
fi

# This suite must itself be a run step, or nothing runs it in CI.
if printf '%s\n' "${run_paths[@]}" | grep -qxF "$self_rel"; then
    pass "$self_rel is a run step"
else
    fail "$self_rel is a run step" "no run step calls it, so CI never checks these paths"
fi

# (2) What each existing run-step script reads.
reads_of() { # <repo-relative script>
    local f=$repo/$1 dir
    dir=$(dirname "$1")
    # Paths relative to the script's own directory.
    # `..` is resolved against the repo; anything resolving to the repo root
    # itself or outside it is not a file input.
    grep -oE '\$\(dirname [^/]*\)"?/[A-Za-z0-9_./-]+' "$f" | sed -E 's|.*\)"?/||' \
        | while IFS= read -r r; do
            r=$(realpath -m --relative-to="$repo" "$repo/$dir/$r")
            case $r in . | ..*) ;; *) echo "$r" ;; esac
        done || true
    # Paths relative to a variable holding the repo root.
    grep -oE '^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*=.*dirname.*/\.\.' "$f" \
        | sed -E 's/^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)=.*/\1/' | sort -u \
        | while IFS= read -r var; do
            grep -oE "\\\$\\{?$var\\}?/[A-Za-z0-9_./-]+" "$f" | sed -E 's|^[^/]*/||' || true
        done || true
}
expected=()
for p in "${run_paths[@]}"; do
    expected+=("$p")
    if [ -f "$repo/$p" ]; then
        while IFS= read -r r; do
            [ -n "$r" ] && expected+=("$r")
        done < <(reads_of "$p" | sed -E 's|/+$||')
    else
        echo "note: $p is not in this tree, so what it reads is not checked"
    fi
done
# (3)
expected+=("$workflow_rel")

while IFS= read -r p; do
    if covered "$p"; then
        pass "$p is a trigger path"
    else
        fail "$p is a trigger path" "the kenn workflow's run steps depend on it, but a change to it does not run them"
    fi
done < <(printf '%s\n' "${expected[@]}" | sort -u)

echo "$passes passed, $failures failed"
[ "$failures" -eq 0 ]
