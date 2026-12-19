#!/usr/bin/env bash
# Verifies the deployers without touching the machine.
#
#   bash tests/run.sh               run every check this platform allows
#   TESTS_UPDATE=1 bash tests/run.sh   rewrite the expected step sequence
#
# The sequence check compares the phase and step lines that `setup.ps1 -WhatIf`
# prints against tests/expected-steps.txt, so a refactor that drops, renames or
# reorders a step fails here instead of during an installation.
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$repo_root"

failures=0
pass() { printf '  pass  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }
skip() { printf '  skip  %s\n' "$1"; }

mapfile -t shell_scripts < <(git ls-files '*.sh')

echo "== shell syntax =="
for script in "${shell_scripts[@]}"; do
    if output=$(bash -n "$script" 2>&1); then
        pass "bash -n $script"
    else
        printf '%s\n' "$output"
        fail "bash -n $script"
    fi
done

echo "== shellcheck =="
# Errors only for now: the scripts have never been linted, so warnings would turn
# the build red on the first run. Raise this to warning once they are clean.
if command -v shellcheck >/dev/null 2>&1; then
    for script in "${shell_scripts[@]}"; do
        if output=$(shellcheck --severity=error --format=gcc "$script" 2>&1); then
            pass "shellcheck $script"
        else
            printf '%s\n' "$output"
            fail "shellcheck $script"
        fi
    done
else
    skip "shellcheck is not installed"
fi

echo "== PowerShell parse =="
if command -v pwsh >/dev/null 2>&1; then
    if output=$(pwsh -NoProfile -Command '
        $bad = 0
        foreach ($file in (git ls-files "*.ps1")) {
            $tokens = $null
            $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile(
                (Resolve-Path $file).Path, [ref]$tokens, [ref]$errors)
            if ($errors.Count -gt 0) {
                $bad++
                foreach ($e in $errors) {
                    "{0}:{1}: {2}" -f $file, $e.Extent.StartLineNumber, $e.Message
                }
            }
        }
        if ($bad -eq 0) { "all files parsed" } else { exit 1 }' 2>&1); then
        pass "ast parse: $output"
    else
        printf '%s\n' "$output"
        fail "ast parse"
    fi
else
    skip "pwsh is not installed"
fi

echo "== shared PowerShell helpers =="
if command -v pwsh >/dev/null 2>&1; then
    if output=$(pwsh -NoProfile -ExecutionPolicy Bypass -File tests/powershell-units.ps1 2>&1); then
        printf '%s\n' "$output"
    else
        printf '%s\n' "$output"
        fail "shared PowerShell helpers"
    fi
else
    skip "pwsh is not installed"
fi

echo "== deploy.sh link and backup behaviour =="
if output=$(bash tests/link-backup.sh 2>&1); then
    pass "link and backup sandbox"
else
    printf '%s\n' "$output"
    fail "link and backup sandbox"
fi

echo "== deploy.sh link and unlink round trip =="
if output=$(bash tests/link-unlink.sh 2>&1); then
    printf '%s\n' "$output"
else
    printf '%s\n' "$output"
    fail "link and unlink round trip"
fi

echo "== setup.ps1 -WhatIf step sequence =="
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) on_windows=1 ;;
    *) on_windows=0 ;;
esac
if [[ $on_windows -eq 1 ]] && command -v pwsh >/dev/null 2>&1; then
    if ! steps=$(pwsh -NoProfile -ExecutionPolicy Bypass -File windows/setup.ps1 -WhatIf < /dev/null 2>&1); then
        printf '%s\n' "$steps" | tail -20
        fail "setup.ps1 -WhatIf exited non-zero"
    else
        sequence=$(printf '%s\n' "$steps" \
            | tr -d '\r' \
            | sed -E 's/^\[[^]]*\]//' \
            | grep -E '^\[(INFO|WHATIF)\] (PHASE|RUN|WHATIF): ' || true)
        if [[ -z "$sequence" ]]; then
            fail "no phase/step lines found in the -WhatIf output"
        elif [[ "${TESTS_UPDATE:-0}" == 1 ]]; then
            printf '%s\n' "$sequence" > tests/expected-steps.txt
            pass "step sequence rewritten in tests/expected-steps.txt"
        elif [[ ! -f tests/expected-steps.txt ]]; then
            printf '%s\n' "$sequence" > tests/expected-steps.txt
            pass "step sequence recorded in tests/expected-steps.txt"
        elif diff -u <(tr -d '\r' < tests/expected-steps.txt) <(printf '%s\n' "$sequence") > /tmp/steps.diff; then
            pass "step sequence unchanged ($(printf '%s\n' "$sequence" | wc -l) lines)"
        else
            cat /tmp/steps.diff
            fail "step sequence changed; rerun with TESTS_UPDATE=1 if that was intended"
        fi
    fi
else
    skip "setup.ps1 -WhatIf needs Windows and pwsh"
fi

echo "== full.sh options =="
if output=$(bash linux/full.sh --help 2>&1) && printf '%s' "$output" | grep -q -- '--minimal'; then
    pass "full.sh --help prints the usage"
else
    printf '%s\n' "$output"
    fail "full.sh --help prints the usage"
fi
if output=$(bash linux/full.sh --no-such-option 2>&1); then
    fail "unknown option is rejected"
elif printf '%s' "$output" | grep -q -- '--help'; then
    pass "unknown option is rejected"
else
    printf '%s\n' "$output"
    fail "unknown option is rejected"
fi

echo "== full.sh --minimal flow =="
if output=$(bash tests/minimal-flow.sh 2>&1); then
    printf '%s\n' "$output"
else
    printf '%s\n' "$output"
    fail "minimal flow"
fi

echo
if [[ $failures -eq 0 ]]; then
    echo "all checks passed"
else
    echo "$failures check(s) failed"
    exit 1
fi
