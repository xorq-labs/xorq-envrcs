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
# recurse into the files it finds. (1) sees a path only as a word holding a
# `/`, split at whitespace, at ( ) < > | & ; = : , and the backtick, with one
# leading `./` or `$GITHUB_WORKSPACE/` (quoted or braced) removed;
# `cd scripts && bash x.sh` names no such word, and neither does a path under
# any other variable (`"$DIR"/x.sh`). A path it misses is unchecked and the
# suite still passes: it fails open there. Nor does it see a `uses: ./<dir>`
# local action, whose files are inputs it never derives. It reads no
# `paths-ignore:` filter on either event, and no step's `working-directory:`,
# under which a slash-free path in `run:` names a repo file (1) never sees:
# each of those edits passes. It does not parse a `branches:` filter, but the
# exclusion check below sees a negated block item under `branches:` as it sees
# one under `paths:`, and fails on it.
#
# Spellings: the paths lists are read by line shape, not parsed. An entry may
# be bare, 'single-quoted' or "double-quoted". A `./` prefix, a trailing
# comment, a blank line inside a list, or a flow list (`paths: [a, b]`) is read
# differently from how GitHub reads it, so a covered path can show as not
# covered: the suite goes red and blames the paths. The exclusion check does
# not depend on that reading: it takes every `- ` item line in the file. A
# flow list hides its items from it, and fails "both paths lists were found"
# instead. A glob other than `dir/**` (`tests/*.sh`) is read as a literal
# path, so a file it covers shows as not covered. The exclusion check sees a
# `!` written bare, quoted, or as the double-quoted escape `\x21`; another
# escape of it (`\u0021`) is not seen. On the run-step side, (1) takes a word
# that is not a file but looks like a relative path (`application/json`,
# `repos/owner/x`, or `out/x.txt` in `echo hi >out/x.txt`) for a repo path, and
# fails "<word> is a trigger path".
#
# Mutation pair (ADR-0005 §2 in xorq-labs/devcontainer; runs of 2027-01-02):
#   FORM-ONLY: swap `nix/kenn/**` and `bin/bump-kenn` in BOTH lists, add a
#   comment line between them, and fold the guard's `run:` into `run: >-` on
#   the next line: green, 24 passed, unchanged.
#   SEMANTIC, in a form this suite does not write: comment out
#   `- bin/bump-kenn` in both lists (`# - bin/bump-kenn`): red, 23 passed,
#   1 failed, on "bin/bump-kenn is a trigger path".
#   The counts are for a tree holding nix/kenn: the suite derives one
#   assertion per input path it finds, so a tree with fewer inputs passes
#   fewer. Compare a rerun against a clean run of the same tree.
#   The exclusion refusal: `- "!nix/kenn/sources.json"` after `- bin/bump-kenn`
#   in both lists is red on "no list item in the workflow is a `!` exclusion".
#   With the readers as they were before the fixture cases (single quotes
#   only, exclusions read from the parsed lists) that check stayed green on
#   the same edit, and the three fixture cases failed.
#   Those runs are the only pin on the decision arms (covered, push equal to
#   pull_request, the exclusion refusal, this suite being a run step, the final
#   exit): CI runs fixture cases for the two readers and the word split only,
#   so an arm's deletion stays green in CI against the real workflow. Accepted
#   as decision kenn-guard-arms-manual-pairs (xorq-envrcs#t1zg); rerun the pair
#   after editing an arm.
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

# One entry per line from an `on:` event's `paths:` list, one layer of single
# or double quotes removed. Not a YAML parse: the file's shape is fixed
# (two-space event, four-space key, six-space items).
event_paths() { # <event> [file]
    awk -v event="  $1:" '
        $0 == event { in_event = 1; next }
        in_event && /^  [a-z_]+:/ { in_event = 0 }
        in_event && /^    paths:/ { in_paths = 1; next }
        in_paths && /^      #/ { next }
        in_paths && /^      - / { sub(/^      - /, ""); gsub(/^['"'"'"]|['"'"'"]$/, ""); print; next }
        in_paths { in_paths = 0 }
    ' "${2:-$workflow}"
}

# Every YAML list item in the file whose value starts with `!`, bare or
# quoted, or with the escape `\x21` that a double-quoted scalar decodes to
# `!`. It reads every line rather than event_paths' output, so an entry that
# parser stops short of (after a blank line, a comment at another indent) is
# still seen.
exclusions_in() { # <file>
    grep -E '^[[:space:]]*-[[:space:]]+["'"'"']?(!|\\x21)' "$1" | sed -E 's/^[[:space:]]*-[[:space:]]+//' || true
}

# The two readers above, against a fixture: a parse that drops or keeps a
# quote is otherwise seen only when the real workflow happens to use it.
fixture=$(mktemp)
trap 'rm -f "$fixture"' EXIT
cat >"$fixture" <<'EOF'
on:
  push:
    paths:
      - "nix/kenn/**"
      - 'bin/bump-kenn'

      - '!nix/kenn/a.json'
  pull_request:
    paths:
      - "!nix/kenn/b.json"
      - "\x21nix/kenn/c.json"
EOF
if [ "$(event_paths push "$fixture" | head -n 2 | tr '\n' ' ')" = "nix/kenn/** bin/bump-kenn " ]; then
    pass "the paths reader removes single and double quotes"
else
    fail "the paths reader removes single and double quotes" "got: $(event_paths push "$fixture" | tr '\n' ' ')"
fi
if exclusions_in "$fixture" | grep -qF 'nix/kenn/b.json'; then
    pass "a double-quoted exclusion is found"
else
    fail "a double-quoted exclusion is found" "got: $(exclusions_in "$fixture" | tr '\n' ' ')"
fi
if exclusions_in "$fixture" | grep -qF 'nix/kenn/a.json'; then
    pass "an exclusion after a blank line is found"
else
    fail "an exclusion after a blank line is found" "got: $(exclusions_in "$fixture" | tr '\n' ' ')"
fi
if exclusions_in "$fixture" | grep -qF 'nix/kenn/c.json'; then
    pass "an exclusion escaped as \\x21 is found"
else
    fail "an exclusion escaped as \\x21 is found" "got: $(exclusions_in "$fixture" | tr '\n' ' ')"
fi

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
    ' "${1:-$workflow}"
}

# (1)'s words: run-step text split at whitespace, at the shell's
# metacharacters ( ) < > | & ; and the backtick, and at = : , so that
# `$(bash x/y.sh)`, `cmd x/y.py>out`, `--config=x/y.toml`, `x/y.py:main` and
# `x/a.sh,x/b.sh` yield the path; a leading "$GITHUB_WORKSPACE"/ (the repo
# root), then quotes and one leading `./`, removed; kept when the rest is a
# repo-relative path holding a `/`.
run_words() { # [file]
    run_lines "$@" | tr -s ' \t()<>|&;`=:,' '\n' \
        | sed -E -e 's|^"?\$\{?GITHUB_WORKSPACE\}?"?/||' \
        | sed -e 's/^["'"'"']//' -e 's/["'"'"';]*$//' -e 's|^\./||' \
        | grep -E '^[A-Za-z0-9_.][A-Za-z0-9_.-]*(/[A-Za-z0-9_.-]+)+$' | sort -u || true
}

# The word split against a fixture: each shape is seen only when the real
# workflow happens to use it.
run_fixture=$(mktemp)
trap 'rm -f "$fixture" "$run_fixture"' EXIT
cat >"$run_fixture" <<'EOF'
jobs:
  j:
    steps:
      - run: out=$(bash scripts/a.sh)
      - run: python3 scripts/b.py>out.txt
      - run: bash ./scripts/c.sh
      - run: check --config=scripts/d.toml
      - run: CHECK=scripts/e.sh make
      - run: python3 -m x scripts/f.py:main
      - run: lint scripts/g.sh,scripts/h.sh
      - run: bash "$GITHUB_WORKSPACE"/scripts/i.sh
EOF
for c in "scripts/a.sh inside \$(...)" "scripts/b.py before a redirect" "scripts/c.sh after a ./ prefix" \
    "scripts/d.toml after =" "scripts/e.sh in an assignment" "scripts/f.py before :" \
    "scripts/g.sh before ," "scripts/h.sh after ," "scripts/i.sh under \$GITHUB_WORKSPACE"; do
    if run_words "$run_fixture" | grep -qxF "${c%% *}"; then
        pass "a run-step path is found: $c"
    else
        fail "a run-step path is found: $c" "got: $(run_words "$run_fixture" | tr '\n' ' ')"
    fi
done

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
excl=$(exclusions_in "$workflow")
if [ -z "$excl" ]; then
    pass "no list item in the workflow is a \`!\` exclusion (paths: or branches:)"
else
    fail "no list item in the workflow is a \`!\` exclusion (paths: or branches:)" "found: $(echo "$excl" | sort -u | tr '\n' ' ')" \
        "this suite cannot tell which inputs an exclusion drops; list the kept paths instead"
fi

# (1) run_words' output: repo-relative words holding a `/`, not a variable,
# an absolute path, an option or an annotation.
mapfile -t run_paths < <(run_words)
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
