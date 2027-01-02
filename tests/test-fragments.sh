#!/usr/bin/env bash
# Tests .envrcs/.envrc.gitignore and .envrcs/.envrc.from-template, the
# direnv dotenv step of .envrcs/.envrc.sops's use_sops, .envrcs/.envrc.user.kenn
# with a stand-in nix, and .envrcs/.envrc.kata with a refusing or a recording
# sops_wrap, in scratch git repos.
#
# Each fragment case loads it through a source_env that pushd's into .envrcs/
# as direnv's does, so a path missing its $direnv_root prefix fails here as
# it would under direnv. It runs the fragment in direnv's default mode, not
# strict_env, so a failing command inside it reaches the case's checks
# rather than ending the run; the strict_env cases at the end load under
# strict_env as well. With direnv on PATH, each load first evaluates
# `direnv stdlib`, so every stdlib function a fragment calls is direnv's own;
# then watch_file, log_status, log_error, PATH_add and source_env are replaced
# by recording stand-ins (the first records its arguments in
# $direnv_root.watch). Without direnv, or with FRAGMENT_TESTS_STUBS=1 (any
# other value uses direnv's), has, expand_path and direnv_layout_dir are stubs
# written from direnv 2.37.1's stdlib for the paths these cases pass; no case
# reaches expand_path's absolute-path branch or direnv_layout_dir, so those
# two stub lines are unexercised. nix is never needed, so .envrc.user.kenn's
# mkdir -p, which only a real build needs, is unpinned. Needs bash, git, awk
# and install.
#
# Usage: tests/test-fragments.sh   (tests the working tree it sits in)
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd -P)
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'chmod -R u+rw "$work" 2>/dev/null; rm -rf "$work"' EXIT
failures=0
# No host git config and no host excludes file: either would make
# check-ignore pass for a file the repo's own rules do not ignore. With no
# config, git still reads $XDG_CONFIG_HOME/git/ignore, so that points here.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME=$work/xdg

fragments_into() { # <dir>: the fragments and templates under test
    mkdir -p "$1/.envrcs"
    cp "$repo/.gitignore.template" "$1/"
    cp "$repo"/.envrcs/.envrc.{gitignore,from-template,secrets.template,user.template} "$1/.envrcs/"
}

# A main checkout at $1 holding the fragments and templates under test.
# git init, not a clone: the cases need .git as a directory, a file, or
# absent, and nothing else from the repo.
scratch_repo() {
    git init -q "$1"
    git -C "$1" -c user.name=test -c user.email=test@example.invalid \
        commit -q --allow-empty -m init
    fragments_into "$1"
}

# Load fragment $2 with direnv_root=$1, in mode $3 (default: direnv's
# default; "strict" for strict_env); stderr to $1.err. Prints, after the
# load, which of the fragments' own variables are still set. Exits non-zero
# if the load itself did, which only strict mode can do.
#
# A fresh bash process, not a subshell: `check` calls this inside an `if`,
# and bash ignores `set -e` for everything run from an `if` condition,
# subshells included, so a subshell's strict mode would test nothing.
# shellcheck disable=SC2016 # the script is for the inner bash to expand
loader='
    if [ -n "$fragment_tests_stdlib" ]; then
        eval "$fragment_tests_stdlib"
    else
        has() { type "$1" >/dev/null 2>&1; }
        # expand_path PATH [REL_TO] is realpath.absolute against REL_TO, else
        # $PWD; no case here passes a path with . or .. segments.
        expand_path() {
            case $1 in /*) echo "$1" ;; *) echo "${2:-$PWD}/$1" ;; esac
        }
        direnv_layout_dir() { echo "${direnv_layout_dir:-$PWD/.direnv}"; }
    fi
    case $3 in
    strict) set -euo pipefail ;;
    *) set +eu +o pipefail ;;
    esac
    export direnv_root=$1
    watch_file() { printf "%s\n" "$@" >>"$direnv_root.watch"; }
    log_status() { echo "log_status: $*" >&2; }
    log_error() { echo "log_error: $*" >&2; }
    PATH_add() { echo "PATH_add: $*" >&2; }
    source_env() {
        pushd "$(dirname "$1")" >/dev/null
        . "./${1##*/}"
        popd >/dev/null
    }
    cd "$direnv_root"
    source_env ".envrcs/$2"
    # From a child process, so only an exported value shows.
    [ "$2" != .envrc.user.kenn ] || bash -c '"'"'echo "XDG_DATA_DIRS=${XDG_DATA_DIRS-unset}"'"'"' >&2
    for v in _gitignore_tmp _gitignore_rc _from_template_f _from_template_rc _from_template_dirs _from_template_todo; do
        [ -z "${!v+set}" ] || echo "$v"
    done
'
# direnv's stdlib, read once; empty means the stubs above.
fragment_tests_stdlib=
if [ "${FRAGMENT_TESTS_STUBS:-}" != 1 ] && command -v direnv >/dev/null; then
    fragment_tests_stdlib=$(direnv stdlib)
    echo "using $(direnv version | head -1)'s stdlib"
else
    echo "direnv not used: stdlib stubs"
fi
export fragment_tests_stdlib
load() {
    bash -c "$loader" load "$1" "$2" "${3:-}" 2>"$1.err"
}

check() { # <name> <command>...
    if "${@:2}"; then
        echo "ok   $1"
    else
        echo "FAIL $1"
        failures=$((failures + 1))
    fi
}

no_tmp() { test -z "$(find "$1" -maxdepth 1 -name '.gitignore.tmp.*')"; }
ignored() { git -C "$1" check-ignore -q "$2"; }
mode_600() { [ "$(stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1")" = 600 ]; }
no_errors() { ! grep -q '^log_error' "$1"; }

# --- .envrc.gitignore ---

r=$work/g1
scratch_repo "$r"
leaked=$(load "$r" .envrc.gitignore)
check "gitignore: a first build reports nothing" test ! -s "$r.err"
check "gitignore: no .gitignore.local gives the template" cmp -s "$r/.gitignore" "$r/.gitignore.template"
check "gitignore: leaves no variable set" test -z "$leaked"
check "gitignore: the result ignores itself" git -C "$r" check-ignore -q .gitignore
check "gitignore: ... but not a nested .gitignore" eval "! git -C '$r' check-ignore -q sub/.gitignore"
for f in .gitignore.local .gitignore.orig .gitignore.tmp.1; do
    check "gitignore: the result ignores $f at the root" ignored "$r" "$f"
    check "gitignore: ... but not sub/$f" eval "! git -C '$r' check-ignore -q sub/$f"
done
check "gitignore: a rebuild leaves no temp file" no_tmp "$r"
check "gitignore: watches the template and .gitignore.local" test "$(cat "$r.watch")" = \
    "$(printf '%s\n' "$r/.gitignore.template" "$r/.gitignore.local")"

r=$work/g2
scratch_repo "$r"
printf '/one' >"$r/.gitignore.template"
printf '/two\n' >"$r/.gitignore.local"
load "$r" .envrc.gitignore >/dev/null
check "gitignore: template without a final newline, then .gitignore.local" \
    test "$(cat "$r/.gitignore")" = "$(printf '/one\n/two')"

r=$work/g6
scratch_repo "$r"
load "$r" .envrc.gitignore >/dev/null
echo '/added-later' >>"$r/.gitignore.template"
load "$r" .envrc.gitignore >/dev/null
check "gitignore: a template edit reaches an existing .gitignore on reload" \
    cmp -s "$r/.gitignore" "$r/.gitignore.template"
check "gitignore: ... and keeps no .gitignore.orig, since it drops no rule" test ! -e "$r/.gitignore.orig"

# An untracked .gitignore with a rule the rebuild lacks: moved aside, not lost.
r=$work/k1
scratch_repo "$r"
printf '%s\n' '# by hand' '/.gitignore' 'scratch/' >"$r/.gitignore"
load "$r" .envrc.gitignore >/dev/null
check "gitignore: a dropped rule's .gitignore is rebuilt" cmp -s "$r/.gitignore" "$r/.gitignore.template"
check "gitignore: ... and the old one kept as .gitignore.orig" grep -qx 'scratch/' "$r/.gitignore.orig"
check "gitignore: ... and that is reported as status" grep -q '^log_status: .*\.gitignore\.orig' "$r.err"
check "gitignore: ... not as an error" no_errors "$r.err"

# Only comments and blank lines differ: nothing is dropped, nothing kept.
r=$work/k2
scratch_repo "$r"
printf '%s\n' '# an older header' '' '/.gitignore' >"$r/.gitignore"
load "$r" .envrc.gitignore >/dev/null
check "gitignore: a comment-only difference keeps no .gitignore.orig" test ! -e "$r/.gitignore.orig"

# Lines compared as git reads them: CR and trailing blanks are not a dropped
# rule; an indented '#' is a rule, not a comment.
r=$work/k4
scratch_repo "$r"
sed 's/$/\r/' "$r/.gitignore.template" >"$r/.gitignore"
load "$r" .envrc.gitignore >/dev/null
check "gitignore: CRLF line endings keep no .gitignore.orig" test ! -e "$r/.gitignore.orig"
r=$work/k5
scratch_repo "$r"
sed 's/$/  /' "$r/.gitignore.template" >"$r/.gitignore"
load "$r" .envrc.gitignore >/dev/null
check "gitignore: trailing blanks keep no .gitignore.orig" test ! -e "$r/.gitignore.orig"
r=$work/k6
scratch_repo "$r"
printf '%s\n' '/.gitignore' '  # a pattern to git' >"$r/.gitignore"
load "$r" .envrc.gitignore >/dev/null
check "gitignore: an indented '#' line is a rule, kept in .gitignore.orig" test -e "$r/.gitignore.orig"
# A blank line the template lacks is not a rule.
r=$work/k7
scratch_repo "$r"
echo '/.gitignore' >"$r/.gitignore.template"
printf '%s\n' '/.gitignore' '' >"$r/.gitignore"
load "$r" .envrc.gitignore >/dev/null
check "gitignore: a blank line keeps no .gitignore.orig" test ! -e "$r/.gitignore.orig"

# awk that cannot say: exits other than 0 and 1 (here 127, as for no awk),
# or an unreadable .gitignore read as empty (busybox awk exits 1). Either
# way the old file, and its hand rule, are kept.
mkdir "$work/awk-127" "$work/awk-1"
printf '#!/bin/sh\nexit 127\n' >"$work/awk-127/awk"
printf '#!/bin/sh\nexit 1\n' >"$work/awk-1/awk"
chmod +x "$work/awk-127/awk" "$work/awk-1/awk"
r=$work/k8
scratch_repo "$r"
echo 'scratch/' >"$r/.gitignore"
PATH=$work/awk-127:$PATH load "$r" .envrc.gitignore >/dev/null
check "gitignore: awk failing keeps the old .gitignore" test "$(cat "$r/.gitignore")" = scratch/
check "gitignore: ... and says it could not compare" grep -q '^log_error: could not compare' "$r.err"
check "gitignore: ... and leaves no temp file" no_tmp "$r"
r=$work/k9
scratch_repo "$r"
echo 'scratch/' >"$r/.gitignore"
chmod 000 "$r/.gitignore"
if [ -r "$r/.gitignore" ]; then
    echo "skip gitignore: unreadable .gitignore (running as root)"
else
    PATH=$work/awk-1:$PATH load "$r" .envrc.gitignore >/dev/null
    chmod 600 "$r/.gitignore"
    check "gitignore: an unreadable .gitignore is kept" test "$(cat "$r/.gitignore")" = scratch/
    check "gitignore: ... and is reported" grep -q '^log_error: could not compare' "$r.err"
fi

# A rename that fails: an mv shim refuses any move whose arguments contain
# $fail_mv, and runs the real mv otherwise. The old .gitignore survives
# each failure, and no temp file is left.
real_mv=$(command -v mv)
mkdir "$work/mv-fail"
printf '#!/bin/sh\ncase "$*" in *"$fail_mv"*) exit 1 ;; esac\nexec %s "$@"\n' \
    "$real_mv" >"$work/mv-fail/mv"
chmod +x "$work/mv-fail/mv"
r=$work/v1
scratch_repo "$r"
cp "$r/.gitignore.template" "$r/.gitignore"
echo '/added' >>"$r/.gitignore.template"
fail_mv=/.gitignore.tmp. PATH=$work/mv-fail:$PATH load "$r" .envrc.gitignore >/dev/null
check "gitignore: a failed rename keeps the old .gitignore" \
    eval "! grep -qx /added '$r/.gitignore'"
check "gitignore: ... and is reported" grep -q '^log_error: .*rename failed' "$r.err"
check "gitignore: ... and leaves no temp file" no_tmp "$r"
r=$work/v2
scratch_repo "$r"
echo 'scratch/' >"$r/.gitignore"
fail_mv=/.gitignore.tmp. PATH=$work/mv-fail:$PATH load "$r" .envrc.gitignore >/dev/null
check "gitignore: a failed rename after moving the old one aside puts it back" \
    test "$(cat "$r/.gitignore" 2>/dev/null)" = scratch/ -a ! -e "$r/.gitignore.orig"
check "gitignore: ... and is reported" grep -q '^log_error: .*rename failed' "$r.err"
check "gitignore: ... and leaves no temp file" no_tmp "$r"
r=$work/v3
scratch_repo "$r"
echo 'scratch/' >"$r/.gitignore"
fail_mv=/.gitignore.orig PATH=$work/mv-fail:$PATH load "$r" .envrc.gitignore >/dev/null
check "gitignore: failing to move the old one aside keeps it" test "$(cat "$r/.gitignore")" = scratch/
check "gitignore: ... and is reported" grep -q '^log_error: could not move .gitignore to' "$r.err"
check "gitignore: ... and leaves no temp file" no_tmp "$r"

# git that cannot say whether .gitignore is tracked: not rebuilt.
r=$work/v4
scratch_repo "$r"
echo '/old' >"$r/.gitignore"
echo garbage >"$r/.git/index"
load "$r" .envrc.gitignore >/dev/null
check "gitignore: git failing on the tracked check keeps the old .gitignore" test "$(cat "$r/.gitignore")" = /old
check "gitignore: ... and is reported" grep -q '^log_error: git could not say whether .gitignore is tracked' "$r.err"

# A .gitignore that is a directory: not rebuilt into.
r=$work/k10
scratch_repo "$r"
mkdir "$r/.gitignore"
leaked=$(load "$r" .envrc.gitignore)
check "gitignore: ... a refused .gitignore directory leaves no variable set" test -z "$leaked"
check "gitignore: a .gitignore directory gets nothing inside" test -z "$(ls -A "$r/.gitignore")"
check "gitignore: ... and is reported" grep -q 'not a regular file' "$r.err"

# A .gitignore.orig already there: never overwritten; nothing is rebuilt.
r=$work/k3
scratch_repo "$r"
echo 'first/' >"$r/.gitignore.orig"
echo 'second/' >"$r/.gitignore"
load "$r" .envrc.gitignore >/dev/null
check "gitignore: an existing .gitignore.orig is not overwritten" test "$(cat "$r/.gitignore.orig")" = first/
check "gitignore: ... and the .gitignore with the dropped rule is kept" test "$(cat "$r/.gitignore")" = second/
check "gitignore: ... and that is reported" grep -q '^log_error: .*\.gitignore\.orig exists' "$r.err"
check "gitignore: ... and leaves no temp file" no_tmp "$r"

r=$work/g3
scratch_repo "$r"
echo '/old' >"$r/.gitignore"
rm "$r/.gitignore.template"
load "$r" .envrc.gitignore >/dev/null
check "gitignore: no template keeps the repo's own .gitignore" test "$(cat "$r/.gitignore")" = /old
check "gitignore: no template is a silent no-op" test ! -s "$r.err"

r=$work/g4
scratch_repo "$r"
echo '/old' >"$r/.gitignore"
chmod 000 "$r/.gitignore.template"
if [ -r "$r/.gitignore.template" ]; then
    echo "skip gitignore: unreadable template (running as root: chmod 000 does not stop reads)"
else
    load "$r" .envrc.gitignore >/dev/null
    check "gitignore: unreadable template keeps the old .gitignore" test "$(cat "$r/.gitignore")" = /old
    check "gitignore: unreadable template is reported" grep -q 'not rebuilt' "$r.err"
    check "gitignore: unreadable template leaves no temp file" no_tmp "$r"
fi

r=$work/g5
scratch_repo "$r"
echo '/tracked' >"$r/.gitignore"
git -C "$r" add .gitignore
load "$r" .envrc.gitignore >/dev/null
check "gitignore: a tracked .gitignore is not overwritten" test "$(cat "$r/.gitignore")" = /tracked
check "gitignore: a tracked .gitignore is reported" grep -q 'is tracked' "$r.err"

# --- .envrc.from-template ---
# Each case runs .envrc.gitignore first, as the root .envrc does, so the two
# files are ignored unless the case says otherwise.

r=$work/t1
scratch_repo "$r"
load "$r" .envrc.gitignore >/dev/null
leaked=$(load "$r" .envrc.from-template)
for f in secrets user; do
    check "from-template: main checkout creates .envrc.$f from its template" \
        cmp -s "$r/.envrcs/.envrc.$f" "$r/.envrcs/.envrc.$f.template"
    check "from-template: .envrc.$f is mode 600" mode_600 "$r/.envrcs/.envrc.$f"
done
check "from-template: leaves no variable set" test -z "$leaked"
check "from-template: main checkout reports nothing" test ! -s "$r.err"

r=$work/t2
scratch_repo "$r"
git -C "$r" worktree add -q --detach "$work/t2-wt"
mkdir -p "$work/t2-wt/.envrcs"
cp "$r"/.gitignore.template "$work/t2-wt/"
cp "$r"/.envrcs/.envrc.* "$work/t2-wt/.envrcs/"
load "$work/t2-wt" .envrc.gitignore >/dev/null
leaked=$(load "$work/t2-wt" .envrc.from-template)
check "from-template: linked worktree creates neither file" \
    test ! -e "$work/t2-wt/.envrcs/.envrc.secrets" -a ! -e "$work/t2-wt/.envrcs/.envrc.user"
check "from-template: ... and says so" grep -q 'linked git worktree' "$work/t2-wt.err"
check "from-template: ... as status, not as an error" no_errors "$work/t2-wt.err"
check "from-template: ... and leaves no variable set" test -z "$leaked"
cp "$work/t2-wt/.envrcs/.envrc.secrets.template" "$work/t2-wt/.envrcs/.envrc.secrets"
cp "$work/t2-wt/.envrcs/.envrc.user.template" "$work/t2-wt/.envrcs/.envrc.user"
leaked=$(load "$work/t2-wt" .envrc.from-template)
check "from-template: a linked worktree that has both files says nothing" test ! -s "$work/t2-wt.err"
check "from-template: ... and leaves no variable set" test -z "$leaked"
rm -f "$work/t2-wt/.envrcs/.envrc.secrets" "$work/t2-wt/.envrcs/.envrc.user"
GIT_DIR=$r/.git load "$work/t2-wt" .envrc.from-template >/dev/null
check "from-template: a linked worktree under an exported GIT_DIR creates neither file" \
    test ! -e "$work/t2-wt/.envrcs/.envrc.secrets" -a ! -e "$work/t2-wt/.envrcs/.envrc.user"

# Fragments in a subdirectory of a checkout, and in a submodule: each is in
# its repo's main checkout, so both files are created.
r=$work/m1
git init -q "$r"
fragments_into "$r/proj"
load "$r/proj" .envrc.gitignore >/dev/null
load "$r/proj" .envrc.from-template >/dev/null
check "from-template: a subdirectory of a checkout creates both files" \
    test -f "$r/proj/.envrcs/.envrc.secrets" -a -f "$r/proj/.envrcs/.envrc.user"
r=$work/m2
scratch_repo "$work/m2-sub"
git init -q "$r"
git -C "$r" -c protocol.file.allow=always submodule add -q "$work/m2-sub" sm 2>/dev/null
fragments_into "$r/sm"
load "$r/sm" .envrc.gitignore >/dev/null
load "$r/sm" .envrc.from-template >/dev/null
check "from-template: a submodule creates both files" \
    test -f "$r/sm/.envrcs/.envrc.secrets" -a -f "$r/sm/.envrcs/.envrc.user"

r=$work/t3
scratch_repo "$r"
load "$r" .envrc.gitignore >/dev/null
: >"$r/.envrcs/.envrc.user"
load "$r" .envrc.from-template >/dev/null
check "from-template: an existing empty .envrc.user is kept empty" test ! -s "$r/.envrcs/.envrc.user"

r=$work/t4
scratch_repo "$r"
load "$r" .envrc.gitignore >/dev/null
rm "$r/.envrcs/.envrc.secrets.template"
load "$r" .envrc.from-template >/dev/null
check "from-template: a missing template is skipped" test ! -e "$r/.envrcs/.envrc.secrets"
check "from-template: a missing template skips only that file" test -f "$r/.envrcs/.envrc.user"
check "from-template: a missing template reports nothing" test ! -s "$r.err"

r=$work/t5
scratch_repo "$r"
printf '%s\n' '!.envrcs/.envrc.secrets' >"$r/.gitignore.local"
load "$r" .envrc.gitignore >/dev/null
load "$r" .envrc.from-template >/dev/null
check "from-template: a file git would not ignore is not created" test ! -e "$r/.envrcs/.envrc.secrets"
check "from-template: ... and is reported as not ignored" grep -q 'envrc.secrets is not ignored' "$r.err"
check "from-template: ... and the ignored one is still created" test -f "$r/.envrcs/.envrc.user"

r=$work/t6
scratch_repo "$r"
load "$r" .envrc.gitignore >/dev/null
rm -rf "$r/.git"
load "$r" .envrc.from-template >/dev/null
check "from-template: no .git creates neither file" \
    test ! -e "$r/.envrcs/.envrc.secrets" -a ! -e "$r/.envrcs/.envrc.user"
# git's own reason, once per file from check-ignore; none from the guard.
check "from-template: ... and git's error appears once per file" \
    test "$(grep -c '^fatal:' "$r.err")" = 2

# git that cannot answer: a corrupt index makes check-ignore exit 128.
r=$work/t7
scratch_repo "$r"
load "$r" .envrc.gitignore >/dev/null
echo garbage >"$r/.git/index"
load "$r" .envrc.from-template >/dev/null
check "from-template: git failing creates neither file" \
    test ! -e "$r/.envrcs/.envrc.secrets" -a ! -e "$r/.envrcs/.envrc.user"
check "from-template: ... and says git could not tell, not 'not ignored'" \
    grep -q 'git could not say' "$r.err"

# --- .envrc.sops ---

# sops and direnv are stand-ins: sops prints a "decrypted" bundle, and direnv
# rejects it in direnv 2.37.1's words, which quote the line.
# A space in the path: the pointer %q-quotes both paths.
r="$work/p 1"
scratch_repo "$r"
# sops-* is read from the working tree, so an untracked .envrcs/sops-*
# directory would fail this cp under set -e. Nothing in the repo makes one
# (sops_wrap writes under the layout dir); accepted, not guarded.
cp "$repo"/.envrcs/{.envrc.sops,sops-*} "$r/.envrcs/"
mkdir "$r/bin"
printf '%s\n' '#!/bin/sh' 'echo "BAD LINE fake-secret"' >"$r/bin/sops"
printf '%s\n' '#!/bin/sh' 'echo "direnv: error invalid line: $(cat)" >&2' 'exit 1' >"$r/bin/direnv"
chmod +x "$r/bin/sops" "$r/bin/direnv"
: >"$r/bundle"
echo '. ./.envrc.sops; use_sops "$direnv_root/bundle"; echo "use_sops rc=$?" >&2' >"$r/.envrcs/.envrc.probe"
PATH=$r/bin:$PATH load "$r" .envrc.probe >/dev/null
check "sops: a bundle direnv rejects is reported" grep -q '^log_error: direnv dotenv failed' "$r.err"
check "sops: ... and says direnv's stderr is withheld" grep -q 'its stderr is not shown' "$r.err"
check "sops: ... and names the script that finds the line" grep -qF "$(printf '%q %q' "$r/.envrcs/sops-dotenv-check" "$r/bundle"), with the same sops key," "$r.err"
check "sops: ... and use_sops returns 1" grep -qx 'use_sops rc=1' "$r.err"
check "sops: ... without the decrypted line" eval "! grep -q fake-secret '$r.err'"
# A bundle path relative to .envrcs/, as .envrc.secrets.template gives it:
# the pointer names it absolutely, so it runs from wherever it is pasted.
echo '. ./.envrc.sops; use_sops ../bundle' >"$r/.envrcs/.envrc.probe"
PATH=$r/bin:$PATH load "$r" .envrc.probe >/dev/null
check "sops: a relative bundle's pointer is absolute" grep -qF "sops-dotenv-check $(printf '%q' "$r/.envrcs/../bundle"), with" "$r.err"
# Called from the root with a path relative to it: $PWD there is the root.
echo '. ./.envrc.sops; cd "$direnv_root"; use_sops bundle' >"$r/.envrcs/.envrc.probe"
PATH=$r/bin:$PATH load "$r" .envrc.probe >/dev/null
check "sops: ... and from the root, relative to it" grep -qF "sops-dotenv-check $(printf '%q' "$r/bundle"), with" "$r.err"

# The clean-input twin: a stand-in direnv that accepts the bundle and prints
# what direnv 2.37.1's `dotenv bash` prints for GOOD=ok.
r=$work/p2
scratch_repo "$r"
cp "$repo"/.envrcs/{.envrc.sops,sops-*} "$r/.envrcs/"
mkdir "$r/bin"
printf '%s\n' '#!/bin/sh' 'echo "GOOD=ok"' >"$r/bin/sops"
printf '%s\n' '#!/bin/sh' 'cat >/dev/null' "printf '%s\\n' \"export GOOD=\$'ok';\"" >"$r/bin/direnv"
chmod +x "$r/bin/sops" "$r/bin/direnv"
: >"$r/bundle"
echo '. ./.envrc.sops; use_sops "$direnv_root/bundle"; echo "use_sops rc=$? GOOD=${GOOD-unset}" >&2' >"$r/.envrcs/.envrc.probe"
PATH=$r/bin:$PATH load "$r" .envrc.probe >/dev/null
check "sops: a bundle direnv accepts loads" grep -qx 'use_sops rc=0 GOOD=ok' "$r.err"

# --- .envrc.user.kenn ---

# nix is a stand-in that records its arguments in $r.nix and succeeds; no
# case builds anything. $1 is the checkout, $2 what kenn.rev holds ("-" for
# no kenn.rev), $3 KENN_REV ("-" for unset).
mkdir "$work/nix-ok"
printf '%s\n' '#!/bin/sh' 'printf "%s\n" "$*" >>"$direnv_root.nix"' >"$work/nix-ok/nix"
chmod +x "$work/nix-ok/nix"
kenn_load() {
    scratch_repo "$1"
    cp "$repo/.envrcs/.envrc.user.kenn" "$1/.envrcs/"
    [ "$2" = - ] || printf '%s\n' "$2" >"$1/.envrcs/kenn.rev"
    if [ "$3" = - ]; then
        (unset KENN_REV XDG_DATA_DIRS; PATH=$work/nix-ok:$PATH load "$1" .envrc.user.kenn >/dev/null)
    else
        (unset XDG_DATA_DIRS; KENN_REV=$3 PATH=$work/nix-ok:$PATH load "$1" .envrc.user.kenn >/dev/null)
    fi
}
builds() {
    grep -qxF -- "--extra-experimental-features nix-command flakes build --out-link $1/.direnv/kenn-toolkit git+https://github.com/xorq-labs/xorq-envrcs?$2&dir=nix/kenn#kenn-io-toolkit" "$1.nix"
}
overrides() { grep -q '^log_status: kenn: KENN_REV=.* overrides pinned' "$1"; }

r=$work/n1
kenn_load "$r" 'aaa111 # a comment after the pin' -
check "kenn: builds the first token of kenn.rev" builds "$r" ref=aaa111
check "kenn: ... and puts it on PATH" grep -qF "PATH_add: $r/.direnv/kenn-toolkit/bin" "$r.err"
check "kenn: ... and its share/ first on XDG_DATA_DIRS, before the spec default" \
    grep -qxF "XDG_DATA_DIRS=$r/.direnv/kenn-toolkit/share:/usr/local/share:/usr/share" "$r.err"
check "kenn: ... with no override, says nothing of one" eval "! overrides '$r.err'"
check "kenn: ... and reports no error" no_errors "$r.err"
check "kenn: ... and watches kenn.rev" grep -qxF "$r/.envrcs/kenn.rev" "$r.watch"
# XDG_DATA_DIRS already set: share/ goes in front of it, and it is kept.
r=$work/n1x
scratch_repo "$r"
cp "$repo/.envrcs/.envrc.user.kenn" "$r/.envrcs/"
echo aaa111 >"$r/.envrcs/kenn.rev"
(unset KENN_REV; XDG_DATA_DIRS=/opt/a:/opt/b PATH=$work/nix-ok:$PATH load "$r" .envrc.user.kenn >/dev/null)
check "kenn: an XDG_DATA_DIRS already set is kept, after share/" \
    grep -qxF "XDG_DATA_DIRS=$r/.direnv/kenn-toolkit/share:/opt/a:/opt/b" "$r.err"

r=$work/n2
override_msg='log_status: kenn: KENN_REV=bbb222 overrides pinned aaa111; to build the pin, delete KENN_REV from .envrcs/.env.local, or unset it if exported'
kenn_load "$r" aaa111 bbb222
check "kenn: KENN_REV builds instead of the pin" builds "$r" ref=bbb222
check "kenn: ... and says it overrides the pin, and how to go back" grep -qxF "$override_msg" "$r.err"
KENN_REV=bbb222 PATH=$work/nix-ok:$PATH load "$r" .envrc.user.kenn >/dev/null
check "kenn: ... and says so again on the next load" grep -qxF "$override_msg" "$r.err"

r=$work/n7
kenn_load "$r" aaa111 'bbb222 trailing'
check "kenn: KENN_REV's first token is what builds" builds "$r" ref=bbb222
check "kenn: ... and what the message names" grep -q '^log_status: kenn: KENN_REV=bbb222 overrides' "$r.err"
r=$work/n8
kenn_load "$r" aaa111 'aaa111 trailing'
check "kenn: KENN_REV whose first token is the pin is no override" eval "! overrides '$r.err'"

r=$work/n9
kenn_load "$r" aaa111 ''
check "kenn: an empty KENN_REV builds the pin" builds "$r" ref=aaa111
check "kenn: ... and is no override" eval "! overrides '$r.err'"

# git+https takes a commit as rev= only as a full 40-hex sha; anything else
# goes as ref=, which is how a tag or branch is named, and which git cannot
# fetch for an abbreviated sha.
sha40=47844da4634d372ec0c77dc1ba17c1abbc29aa3a
r=$work/n9a
kenn_load "$r" "$sha40" -
check "kenn: a full 40-hex pin builds as rev=" builds "$r" "rev=$sha40"
r=$work/n9b
kenn_load "$r" aaa111 "$sha40"
check "kenn: a full 40-hex KENN_REV builds as rev=" builds "$r" "rev=$sha40"
r=$work/n9c
kenn_load "$r" "${sha40%?}" -
check "kenn: a 39-hex pin builds as ref=" builds "$r" "ref=${sha40%?}"
r=$work/n9d
kenn_load "$r" "${sha40}0" -
check "kenn: a 41-hex pin builds as ref=" builds "$r" "ref=${sha40}0"
r=$work/n9e
kenn_load "$r" 47844DA4634D372EC0C77DC1BA17C1ABBC29AA3A -
check "kenn: a 40-character pin with uppercase hex builds as ref=" builds "$r" ref=47844DA4634D372EC0C77DC1BA17C1ABBC29AA3A
r=$work/n9f
kenn_load "$r" aaa111 kenn-2027.01.0
check "kenn: a tag builds as ref=" builds "$r" ref=kenn-2027.01.0

# nix that fails: with no earlier build the layer is an error; with one, it
# is kept and put on PATH.
mkdir "$work/nix-fail"
printf '%s\n' '#!/bin/sh' 'exit 1' >"$work/nix-fail/nix"
chmod +x "$work/nix-fail/nix"
r=$work/n10
scratch_repo "$r"
cp "$repo/.envrcs/.envrc.user.kenn" "$r/.envrcs/"
echo aaa111 >"$r/.envrcs/kenn.rev"
(unset KENN_REV; PATH=$work/nix-fail:$PATH load "$r" .envrc.user.kenn >/dev/null)
check "kenn: a failed first build is an error" grep -q '^log_error: kenn: could not build' "$r.err"
check "kenn: ... naming the flake it tried" \
    grep -qxF "log_error: kenn: could not build git+https://github.com/xorq-labs/xorq-envrcs?ref=aaa111&dir=nix/kenn#kenn-io-toolkit" "$r.err"
check "kenn: ... and puts nothing on PATH" eval "! grep -q '^PATH_add:' '$r.err'"
mkdir -p "$r/.direnv/kenn-toolkit/bin"
(unset KENN_REV; PATH=$work/nix-fail:$PATH load "$r" .envrc.user.kenn >/dev/null)
check "kenn: a failed build keeps an earlier one" grep -q '^log_status: kenn: build failed -- using previously built toolkit' "$r.err"
check "kenn: ... and says only that" \
    grep -qxF "log_status: kenn: build failed -- using previously built toolkit" "$r.err"
check "kenn: ... on PATH" grep -qF "PATH_add: $r/.direnv/kenn-toolkit/bin" "$r.err"
# A link left with no bin/ under it (a store path that lacks one) is no
# earlier toolkit: the failed build is an error, as on a first build.
r=$work/n11
scratch_repo "$r"
cp "$repo/.envrcs/.envrc.user.kenn" "$r/.envrcs/"
echo aaa111 >"$r/.envrcs/kenn.rev"
mkdir -p "$r/.direnv/kenn-toolkit"
(unset KENN_REV; PATH=$work/nix-fail:$PATH load "$r" .envrc.user.kenn >/dev/null)
check "kenn: a failed build with a link but no bin/ is an error" grep -q '^log_error: kenn: could not build' "$r.err"
check "kenn: ... not the earlier-toolkit fallback" eval "! grep -q 'using previously built toolkit' '$r.err'"

# .env.local setting KENN_REV that has not reached the kenn line (an
# .envrc.user that loads it later, or not at all): the pin builds, and each
# load says why. The fragment asks direnv's dotenv what the file sets, so
# these cases need direnv on PATH. $2 is .env.local's content ("-" for no
# file); $3 KENN_REV as in kenn_load.
late() { grep -q '^log_status: kenn: .envrcs/.env.local sets KENN_REV=' "$1"; }
kenn_late() {
    scratch_repo "$1"
    cp "$repo/.envrcs/.envrc.user.kenn" "$1/.envrcs/"
    echo aaa111 >"$1/.envrcs/kenn.rev"
    [ "$2" = - ] || printf '%s\n' "$2" >"$1/.envrcs/.env.local"
    if [ "$3" = - ]; then
        (unset KENN_REV; PATH=$work/nix-ok:$PATH load "$1" .envrc.user.kenn >/dev/null)
    else
        KENN_REV=$3 PATH=$work/nix-ok:$PATH load "$1" .envrc.user.kenn >/dev/null
    fi
}
if command -v direnv >/dev/null; then
    i=0
    # Each value is one direnv 2.37.1's `direnv dotenv bash` reads as bbb222.
    for v in 'KENN_REV=bbb222' 'export KENN_REV=bbb222' 'KENN_REV="bbb222"' "KENN_REV='bbb222'" \
        '  KENN_REV= bbb222' 'KENN_REV = bbb222' 'KENN_REV: bbb222'; do
        i=$((i + 1)); r=$work/e$i
        kenn_late "$r" "$v" -
        check "kenn: .env.local line [$v] not yet loaded is reported" \
            grep -qxF 'log_status: kenn: .envrcs/.env.local sets KENN_REV=bbb222, but it had not been loaded when this line ran, so the pin builds; in .envrcs/.envrc.user, put dotenv_if_exists .env.local above source_env .envrc.user.kenn (.envrcs/README.md, "kenn")' "$r.err"
        check "kenn: ... and the pin builds" builds "$r" ref=aaa111
    done
    # Each is one dotenv reads as empty or unset, or rejects (rc 1).
    for v in 'KENN_REV=' '# KENN_REV=bbb222' 'KENN_REV=""' "KENN_REV=''" 'KENN_REV= # empty' \
        'OTHER_KENN_REV=bbb222' 'KENN_REV=$NOPE' $'KENN_REV=bbb222\nKENN_REV=' $'KENN_REV=bbb222\nexport SOMETHING' \
        'KENN_REV=" bbb222"'; do
        i=$((i + 1)); r=$work/e$i
        kenn_late "$r" "$v" -
        check "kenn: .env.local [${v//$'\n'/|}] is not reported" eval "! late '$r.err'"
        check "kenn: ... and the check adds no direnv error of its own" eval "! grep -q 'direnv: error' '$r.err'"
    done
    r=$work/e-other
    kenn_late "$r" 'KENN_REV=ccc333' -
    check "kenn: ... the message names the value .env.local sets" \
        grep -q '^log_status: kenn: .envrcs/.env.local sets KENN_REV=ccc333, but' "$r.err"
    r=$work/e-first
    kenn_late "$r" 'KENN_REV="ccc333 ddd444"' -
    check "kenn: ... the message names the first token of the value, as the kenn line reads it" \
        grep -q '^log_status: kenn: .envrcs/.env.local sets KENN_REV=ccc333, but' "$r.err"
    # direnv reachable only through $direnv, which direnv's stdlib sets to its
    # absolute path, as when an .envrc runs with direnv's directory off PATH.
    nodirenv=$work/nodirenv-bin
    mkdir "$nodirenv"
    for t in bash cat grep dirname mkdir; do ln -s "$(command -v "$t")" "$nodirenv/$t"; done
    r=$work/e-dollar
    scratch_repo "$r"
    cp "$repo/.envrcs/.envrc.user.kenn" "$r/.envrcs/"
    echo aaa111 >"$r/.envrcs/kenn.rev"
    echo KENN_REV=bbb222 >"$r/.envrcs/.env.local"
    direnv_bin=$(command -v direnv)
    (unset KENN_REV; direnv=$direnv_bin PATH=$work/nix-ok:$nodirenv load "$r" .envrc.user.kenn >/dev/null)
    check "kenn: with direnv off PATH, the late check runs \$direnv" late "$r.err"
    check "kenn: ... (that PATH has no direnv)" eval "! PATH='$work/nix-ok:$nodirenv' command -v direnv >/dev/null"
    r=$work/e-none
    kenn_late "$r" - -
    check "kenn: no .env.local is not reported" eval "! late '$r.err'"
    check "kenn: ... and adds nothing to stderr" \
        test -z "$(grep -v -e '^PATH_add:' -e '^XDG_DATA_DIRS=' "$r.err")"
    r=$work/e-empty
    kenn_late "$r" 'KENN_REV=bbb222' ''
    check "kenn: an exported empty KENN_REV with .env.local's not yet loaded is reported" late "$r.err"
    # Loaded before the kenn line: the override is in the environment, so only
    # the override line shows.
    r=$work/e0
    kenn_late "$r" 'KENN_REV=bbb222' bbb222
    check "kenn: .env.local's KENN_REV that reached the kenn line is not reported late" eval "! late '$r.err'"
    check "kenn: ... and is an override" overrides "$r.err"
    r=$work/e00
    kenn_late "$r" 'KENN_REV=aaa111' aaa111
    check "kenn: .env.local's KENN_REV equal to the pin, loaded first, is neither late nor an override" \
        eval "! late '$r.err' && ! overrides '$r.err'"
else
    echo "skip kenn: late .env.local cases (no direnv on PATH)"
fi

r=$work/n3
kenn_load "$r" 'aaa111 # a comment' aaa111
check "kenn: KENN_REV equal to the pin is no override" eval "! overrides '$r.err'"
check "kenn: ... and builds the pin" builds "$r" ref=aaa111

r=$work/n4
kenn_load "$r" - bbb222
check "kenn: KENN_REV with no kenn.rev builds it" builds "$r" ref=bbb222
check "kenn: ... and says there is no pin" \
    grep -q '^log_status: kenn: KENN_REV=bbb222 overrides pinned (none)' "$r.err"

r=$work/n5
kenn_load "$r" '' -
norev_msg='log_error: kenn: no revision -- restore .envrcs/kenn.rev, or set KENN_REV to build unpinned'
check "kenn: an empty kenn.rev is refused, and says how to recover" grep -qxF "$norev_msg" "$r.err"
check "kenn: ... before nix runs" test ! -e "$r.nix"
r=$work/n6
kenn_load "$r" - -
check "kenn: no kenn.rev is refused, and says how to recover" grep -qxF "$norev_msg" "$r.err"
check "kenn: ... before nix runs" test ! -e "$r.nix"

# .envrc.user.template: KENN_REV from .env.local reaches the kenn line only
# if .env.local loads first; the kata line comes after the kenn line (the
# kenn layer brings the kata the wrapper runs).
# Prints nothing for a missing line, so the checks below fail rather than
# set -e ending the run.
line_of() { grep -n "$1" "$repo/.envrcs/.envrc.user.template" | head -1 | cut -d: -f1 || true; }
dotenv_line=$(line_of '^dotenv_if_exists \.env\.local$')
kenn_line=$(line_of '^# source_env \.envrc\.user\.kenn$')
kata_line=$(line_of '^# source_env \.envrc\.kata$')
check "user template: loads .env.local before the kenn line" \
    test -n "$dotenv_line" -a -n "$kenn_line" -a "${dotenv_line:-0}" -lt "${kenn_line:-0}"
check "user template: ... and the kata line after the kenn line" \
    test -n "$kata_line" -a "${kenn_line:-0}" -lt "${kata_line:-0}"

# --- .envrc.kata ---

# Each case starts with both tokens ambient, as a global shell or a secrets
# layer exporting a whole bundle would leave them, and prints what is set
# after the load.
kata_load() { # <checkout> <KATA_TEAM_SERVER or "-" for unset> [probe prefix]
    scratch_repo "$1"
    cp "$repo"/.envrcs/{.envrc.kata,.envrc.sops,sops-*} "$1/.envrcs/"
    printf '%s\n' "${3:-}" '. ./.envrc.kata' \
        'echo "after: KATA_SERVER=${KATA_SERVER-unset} KATA_AUTH_TOKEN=${KATA_AUTH_TOKEN-unset} KATA_TEAM_TOKEN=${KATA_TEAM_TOKEN-unset}" >&2' \
        'echo "after, flags: KATA_ALLOW_INSECURE=${KATA_ALLOW_INSECURE-unset} KATA_TRUST_PRIVATE_NETWORK=${KATA_TRUST_PRIVATE_NETWORK-unset}" >&2' \
        >"$1/.envrcs/.envrc.probe"
    if [ "$2" = - ]; then
        (unset KATA_TEAM_SERVER KATA_SERVER KATA_TRUST_PRIVATE_NETWORK
         KATA_ALLOW_INSECURE=1 KATA_AUTH_TOKEN=ambient KATA_TEAM_TOKEN=ambient load "$1" .envrc.probe >/dev/null)
    else
        (unset KATA_SERVER KATA_TRUST_PRIVATE_NETWORK
         KATA_TEAM_SERVER=$2 KATA_ALLOW_INSECURE=1 KATA_AUTH_TOKEN=ambient KATA_TEAM_TOKEN=ambient load "$1" .envrc.probe >/dev/null)
    fi
}
nothing_set='after: KATA_SERVER=unset KATA_AUTH_TOKEN=unset KATA_TEAM_TOKEN=unset'

r=$work/q1
kata_load "$r" -
check "kata: no KATA_TEAM_SERVER is an error that names it" \
    grep -q '^log_error: .*KATA_TEAM_SERVER unset' "$r.err"
check "kata: ... sets no KATA_SERVER and unsets both ambient tokens" grep -qx "$nothing_set" "$r.err"

r=$work/q2
kata_load "$r" http://100.64.0.1:7777
check "kata: no token bundle is an error that names the bundle" \
    grep -q '^log_error: .*the token bundle is .envrcs/.env.secrets.kata.sops-encrypted' "$r.err"
check "kata: ... after sops_wrap's own reason, naming the default bundle's path" \
    grep -qxF "log_error: sops_wrap kata: no bundle at $r/.envrcs/.env.secrets.kata.sops-encrypted; not wrapping" "$r.err"
check "kata: ... sets no KATA_SERVER and unsets both ambient tokens" grep -qx "$nothing_set" "$r.err"

# The positive twin: a sops_wrap stand-in that records its arguments and
# succeeds. The server is exported; the ambient tokens are still unset.
r=$work/q3
kata_load "$r" http://100.64.0.1:7777 'sops_wrap() { printf "%s\n" "$@" >"$direnv_root.wrap"; }'
check "kata: a wrapped kata exports KATA_SERVER and unsets both ambient tokens" \
    grep -qx 'after: KATA_SERVER=http://100.64.0.1:7777 KATA_AUTH_TOKEN=unset KATA_TEAM_TOKEN=unset' "$r.err"
check "kata: ... drops KATA_ALLOW_INSECURE and sets KATA_TRUST_PRIVATE_NETWORK" \
    grep -qx 'after, flags: KATA_ALLOW_INSECURE=unset KATA_TRUST_PRIVATE_NETWORK=1' "$r.err"
check "kata: ... wraps kata with the server baked in and both token names mapped" \
    test "$(cat "$r.wrap")" = "$(printf '%s\n' --set KATA_SERVER=http://100.64.0.1:7777 \
        --set KATA_TRUST_PRIVATE_NETWORK=1 kata .env.secrets.kata.sops-encrypted \
        KATA_AUTH_TOKEN=KATA_TEAM_TOKEN KATA_TEAM_TOKEN)"
check "kata: ... and reports no error" no_errors "$r.err"

# kata_team_bundle, set before the fragment (in .envrc.secrets, say), is the
# bundle sops_wrap is given in place of the default.
r=$work/q4
kata_load "$r" http://100.64.0.1:7777 'kata_team_bundle=.env.secrets.other.sops-encrypted; sops_wrap() { printf "%s\n" "$@" >"$direnv_root.wrap"; }'
check "kata: kata_team_bundle names the bundle sops_wrap is given" \
    test "$(cat "$r.wrap")" = "$(printf '%s\n' --set KATA_SERVER=http://100.64.0.1:7777 \
        --set KATA_TRUST_PRIVATE_NETWORK=1 kata .env.secrets.other.sops-encrypted \
        KATA_AUTH_TOKEN=KATA_TEAM_TOKEN KATA_TEAM_TOKEN)"
check "kata: ... and reports no error" no_errors "$r.err"

# --- both, under strict_env ---

r=$work/s1
scratch_repo "$r"
check "strict_env: .envrc.gitignore loads" load "$r" .envrc.gitignore strict
check "strict_env: .envrc.from-template loads" load "$r" .envrc.from-template strict
check "strict_env: ... and creates both files" \
    test -f "$r/.envrcs/.envrc.secrets" -a -f "$r/.envrcs/.envrc.user"
r=$work/s2
scratch_repo "$r"
load "$r" .envrc.gitignore >/dev/null
printf '%s\n' '!.envrcs/.envrc.secrets' >>"$r/.gitignore"
check "strict_env: a refused file does not abort the load" load "$r" .envrc.from-template strict
r=$work/s3
scratch_repo "$r"
echo 'scratch/' >"$r/.gitignore"
check "strict_env: keeping a dropped rule's .gitignore loads" load "$r" .envrc.gitignore strict
check "strict_env: ... and keeps it" grep -qx 'scratch/' "$r/.gitignore.orig"

if [ "$failures" -ne 0 ]; then
    echo "$failures failed"
    exit 1
fi
echo "all passed"
