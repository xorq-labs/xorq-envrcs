#!/usr/bin/env bash
# Tests .envrcs/sops-dotenv-check, called directly. `sops` is a stub that
# prints $STUB_BUNDLE as the decrypted bundle and exits $STUB_RC (default
# 0); `direnv` is a stub that prints $STUB_ERR to stderr and exits
# $STUB_DIRENV_RC (default 1), so no key, no real bundle and no direnv are
# involved, and every value here is a dummy. The rejected-line messages are
# direnv 2.37.1's (`direnv dotenv bash /dev/stdin` on throwaway lines, read
# with od -c): `ESC[31mdirenv: error invalid line: <line>ESC[0m`, first
# rejected line only, trailing CR dropped. Needs bash.
#
# Usage: tests/test-sops-dotenv-check.sh   (tests the working tree it sits in)
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd -P)
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
failures=0

bin=$work/bin
mkdir -p "$bin"
# Each stub records its arguments in $work/<name>.args; sops also records
# the SOPS_GPG_EXEC it ran under.
# shellcheck disable=SC2016 # for the stubs to expand
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" "${SOPS_GPG_EXEC-}" >%q\nprintf "%%s" "$STUB_BUNDLE"\nexit "${STUB_RC:-0}"\n' "$work/sops.args" >"$bin/sops"
# shellcheck disable=SC2016 # for the stubs to expand
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >%q\nprintf "%%s\\n" "${decrypted-unset}" >%q\ncat >/dev/null\nprintf "%%s\\n" "${STUB_ERR-}" >&2\nexit "${STUB_DIRENV_RC:-1}"\n' "$work/direnv.args" "$work/direnv.decrypted" >"$bin/direnv"
chmod +x "$bin/sops" "$bin/direnv"

red=$'\e[31m' plain=$'\e[0m'
said() { printf '%s%s%s' "$red" "direnv: error invalid line: $1" "$plain"; }

# Run the script on bundle path b with the stubs; status to $rc, stdout to
# $work/out, stderr to $work/err. No tty on any fd, as in a test run.
run() {
    rc=0
    PATH=$bin:$PATH "$repo/.envrcs/sops-dotenv-check" "$@" </dev/null >"$work/out" 2>"$work/err" || rc=$?
}

check() { # <name> <command>...
    if "${@:2}"; then
        echo "ok   $1"
    else
        echo "FAIL $1"
        failures=$((failures + 1))
    fi
}
status() { [ "$rc" = "$1" ]; }
says() { grep -qF -- "$1" "$work/err"; }
no_leak() { ! grep -q fake-secret "$work/out" "$work/err"; }
one_line() { [ "$(wc -l <"$work/err")" -eq 1 ]; }

STUB_BUNDLE=$'A=1\nC=3\n' STUB_ERR='' STUB_DIRENV_RC=0 run b
check "accepted: exits 0" status 0
check "accepted: ... and says so" grep -qF 'b: direnv dotenv accepts every line' "$work/out"
# Without the types sops reads a .sops-encrypted file as JSON and fails.
check "sops: decrypts as dotenv" \
    grep -qx -- '--decrypt --input-type dotenv --output-type dotenv b' "$work/sops.args"
check "sops: ... under the no-tty gpg rule" \
    grep -qx -- "$repo/.envrcs/sops-gpg-no-pinentry" "$work/sops.args"
check "direnv: parses as dotenv for bash" grep -qx 'dotenv bash /dev/stdin' "$work/direnv.args"

# Only the sops stub and the tools the script itself needs: no direnv.
nodirenv=$work/nodirenv
mkdir -p "$nodirenv"
for t in bash dirname; do ln -s "$(type -P "$t")" "$nodirenv/$t"; done
ln -s "$bin/sops" "$nodirenv/sops"
rc=0
STUB_BUNDLE=$'A=1\nBAD fake-secret\n' PATH=$nodirenv \
    "$repo/.envrcs/sops-dotenv-check" b </dev/null >"$work/out" 2>"$work/err" || rc=$?
check "direnv missing: exits 1" status 1
check "direnv missing: ... and says so" says 'direnv is not on PATH'
check "direnv missing: ... and stops there" one_line
check "direnv missing: ... without the bundle" no_leak

# A shape check, since no portable run shows it: bash 5.2 writes a
# here-string past the pipe size to a temp file (seen under strace; before
# bash 5.1, by its changelog, any size), falling back to /tmp when $TMPDIR
# is unusable, so the decrypted bundle would reach disk with every case
# above still passing. It catches a here-string or here-doc only: a loop fed
# from a temp file (mktemp) would pass it, an accepted limit.
check "script: no here-string or here-doc" eval "! grep -q '<<' '$repo/.envrcs/sops-dotenv-check'"

STUB_BUNDLE=$'A=1\nBAD fake-secret\nC=3\n' STUB_ERR=$(said 'BAD fake-secret') run b
check "rejected: exits 1" status 1
check "rejected: ... and names line 2" says 'b: direnv dotenv rejects line 2;'
check "rejected: ... without the line" no_leak

STUB_BUNDLE=$'A=1\nBAD fake-secret\nC=3\nBAD fake-secret\n' STUB_ERR=$(said 'BAD fake-secret') run b
check "identical rejected lines: names the first" says 'rejects line 2;'
check "identical rejected lines: ... without the line" no_leak

STUB_BUNDLE=$'A=1\nBAD fake-secret and more\nBAD fake-secret\n' STUB_ERR=$(said 'BAD fake-secret') run b
check "a longer line starting with the rejected one: not taken for it" says 'rejects line 3;'

# read without -r would drop the backslash; without IFS= the edge spaces.
STUB_BUNDLE=$'A=1\n  M=a\\rb fake-secret  \n' STUB_ERR=$(said '  M=a\rb fake-secret  ') run b
check "a line with a backslash and edge spaces: named" says 'rejects line 2;'

# A caller's exported name must not carry the bundle into direnv's
# environment.
rc=0
decrypted=x STUB_BUNDLE=$'A=1\nBAD fake-secret\n' STUB_ERR=$(said 'BAD fake-secret') \
    PATH=$bin:$PATH "$repo/.envrcs/sops-dotenv-check" b </dev/null >"$work/out" 2>"$work/err" || rc=$?
check "exported 'decrypted' in the caller: direnv does not get it" grep -qx unset "$work/direnv.decrypted"

STUB_BUNDLE=$'A=1\r\nBAD fake-secret\r\nC=3\r\n' STUB_ERR=$(said 'BAD fake-secret') run b
check "CRLF bundle: names line 2" says 'rejects line 2;'

STUB_BUNDLE=$'A=1\nC=3\n' STUB_ERR=$(said 'other fake-secret') run b
check "rejected line not in the bundle: exits 1" status 1
check "rejected line not in the bundle: ... and says so" says 'matches no single line'
check "rejected line not in the bundle: ... without the line" no_leak
check "rejected line not in the bundle: ... and stops there" one_line

STUB_BUNDLE=$'A=1\n' STUB_ERR='direnv: something else: fake-secret' run b
check "unknown direnv message: exits 1" status 1
check "unknown direnv message: ... and says it is not shown" says 'not one this script reads'
check "unknown direnv message: ... without it" no_leak
check "unknown direnv message: ... and stops there" one_line

# direnv 2.37.1 accepts empty input (exit 0), so a run that went on past a
# failed decrypt would report the empty bundle as accepted.
STUB_BUNDLE='' STUB_RC=1 STUB_ERR='' STUB_DIRENV_RC=0 run b
check "sops fails: exits 1" status 1
check "sops fails: ... and says so" says 'sops --decrypt failed for b'

# SHELLOPTS is readonly inside bash, so env sets it for the script alone.
rc=0
STUB_BUNDLE=$'A=1\nBAD fake-secret\n' STUB_ERR=$(said 'BAD fake-secret') PATH=$bin:$PATH \
    env SHELLOPTS=xtrace "$repo/.envrcs/sops-dotenv-check" b </dev/null >"$work/out" 2>"$work/err" || rc=$?
check "exported xtrace: names line 2" says 'rejects line 2;'
check "exported xtrace: ... with no line in the trace" no_leak

# With allexport, assigning the decrypted bundle would export it to direnv.
rc=0
STUB_BUNDLE=$'A=1\nBAD fake-secret\n' STUB_ERR=$(said 'BAD fake-secret') PATH=$bin:$PATH \
    env SHELLOPTS=allexport "$repo/.envrcs/sops-dotenv-check" b </dev/null >"$work/out" 2>"$work/err" || rc=$?
check "exported allexport: direnv does not get the bundle" grep -qx unset "$work/direnv.decrypted"

# A caller ignoring SIGPIPE, a bundle past the pipe size (~100 KB: under
# Linux's per-string environment limit, 128 KiB on 4 KiB pages) and a match
# near the top: the loop's break must not add printf's write errors.
big=$(for i in $(seq 1500); do printf 'K%s=%060d\n' "$i" 0; done)
rc=0
(
    trap '' PIPE
    STUB_BUNDLE=$'A=1\nBAD fake-secret\n'"$big" STUB_ERR=$(said 'BAD fake-secret') PATH=$bin:$PATH \
        "$repo/.envrcs/sops-dotenv-check" b </dev/null >"$work/out" 2>"$work/err"
) || rc=$?
check "SIGPIPE ignored, early match: exits 1" status 1
check "SIGPIPE ignored, early match: ... and prints one line" one_line

# The edit command is printed so it survives a path with a space.
STUB_BUNDLE=$'A=1\nBAD fake-secret\n' STUB_ERR=$(said 'BAD fake-secret') run 'b c'
check "bundle path with a space: the edit command quotes it" says 'dotenv b\ c`, with the same sops key,'

run
check "no bundle: exits 2" status 2
run b c
check "two bundles: exits 2" status 2

if [ "$failures" -ne 0 ]; then
    echo "$failures failed"
    exit 1
fi
echo "all passed"
