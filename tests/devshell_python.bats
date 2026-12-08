#!/usr/bin/env bats
bats_require_minimum_version 1.5.0
load core_setup

# R-112: DEVSHELL_PYTHON escolhe outro Python >=3.11 confiável; o resto é recusado antes de executar.
fake_python() {
    mkdir -p "$BATS_TEST_TMPDIR/py"
    printf '#!/bin/sh\n%s\n' "$1" >"$BATS_TEST_TMPDIR/py/python3"
    chmod 700 "$BATS_TEST_TMPDIR/py/python3"
    printf '%s' "$BATS_TEST_TMPDIR/py/python3"
}

@test 'R-112 DEVSHELL_PYTHON confiável é o Python da CLI' {
    python=$(fake_python "touch '$HOME/used'; exec /usr/bin/python3 \"\$@\"")
    DEVSHELL_PYTHON=$python run --separate-stderr "$FOUNDRY_ROOT/bin/devshell" status --json
    [ "$status" -eq 0 ]
    printf '%s' "$output" | python3 -c 'import json,sys;assert json.load(sys.stdin)["operation"]'
    [ -e "$HOME/used" ]
}

@test 'R-112 DEVSHELL_PYTHON relativo, ausente ou gravável por outros é recusado sem executá-lo' {
    python=$(fake_python "touch '$HOME/used'; exec /usr/bin/python3 \"\$@\"")
    for candidate in py/python3 "$BATS_TEST_TMPDIR/nao-existe"; do
        DEVSHELL_PYTHON=$candidate run "$FOUNDRY_ROOT/bin/devshell" status
        [ "$status" -eq 3 ]
        [[ "$output" == *'DEVSHELL_PYTHON='*'recusado'* ]]
    done
    chmod g+w "$python"
    DEVSHELL_PYTHON=$python run "$FOUNDRY_ROOT/bin/devshell" status
    [ "$status" -eq 3 ]
    chmod g-w "$python"
    chmod o+w "$BATS_TEST_TMPDIR/py"
    DEVSHELL_PYTHON=$python run "$FOUNDRY_ROOT/bin/devshell" status
    [ "$status" -eq 3 ]
    [ ! -e "$HOME/used" ]
}

@test 'R-112 Python anterior a 3.11 recebe a alternativa DEVSHELL_PYTHON' {
    python=$(fake_python 'exit 1')
    DEVSHELL_PYTHON=$python run "$FOUNDRY_ROOT/bin/devshell" status
    [ "$status" -eq 3 ]
    [[ "$output" == *'anterior ao Python 3.11'*'aponte DEVSHELL_PYTHON'* ]]
}
