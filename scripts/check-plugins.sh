#!/bin/sh
# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
#
# The shape every plugin in `plugins/` has to have, checked rather than
# described. Each assertion says what it looked at and what to do about it: a
# bare `test` under `set -e` fails with no output at all, which turns a one-line
# problem into a round trip through the logs.
#
#   scripts/check-plugins.sh
#
# A plugin is a launcher, the module beside it, and an overlay for that module.
# Grimoire loads the module and calls its `reply`; the launcher runs the same
# module as a program, for any other host; and the overlay is the only way to
# test it: `jennifer test` splices a `_test.j`
# into the module it names, so a plugin written as one script cannot be tested
# at all.

set -u

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

fail=0

check() {
    if eval "$2"; then
        echo "ok    $1"
    else
        echo "FAIL  $1"
        printf '      %s\n' "$3"
        fail=1
    fi
}

for launcher in plugins/grimoire-*; do
    name=${launcher#plugins/grimoire-}

    check "$name: the launcher is executable" \
        "[ -x $launcher ]" \
        "git tracks the mode; run: chmod +x $launcher && git add $launcher"
    check "$name: the launcher is a Jennifer program" \
        "head -1 $launcher | grep -q '^#!.*jennifer'" \
        "the launcher lost its shebang"

    # A renderer's module is beside its launcher; a preprocessor's is in the
    # vendored @jennifer/plugins deck (scripts/vendor.sh), tested there.
    if [ -f "plugins/$name.j" ]; then
        module="plugins/$name.j"
        import="./$name.j"
    else
        module="vendor/jennifer/plugins/$name.j"
        import="@jennifer/plugins/$name.j"
    fi

    check "$name: the launcher imports its module" \
        "grep -q '^import \"$import\"' $launcher" \
        "the launcher is a launcher: import $import and exit its run()"
    check "$name: the launcher only exits" \
        "grep -q '^exit ' $launcher" \
        "the status comes from the module's run(), through exit in the launcher"
    check "$name: $module is a module" \
        "[ -f $module ] && ! head -1 $module | grep -q '^#!'" \
        "a module is imported, never executed: the shebang belongs on the launcher"
    check "$name: the module answers in-process" \
        "grep -q '^export func reply(request as string) as string' $module" \
        "reply(request) returns the reply and throws on failure; Grimoire loads the module and calls it"
    check "$name: the module has an entry point for its launcher" \
        "grep -q '^export func run(' $module" \
        "run(request) returns a status; exit inside a module takes the test runner with it"
    check "$name: the module is tested" \
        "[ $module != plugins/$name.j ] || [ -s plugins/${name}_test.j ]" \
        "a white-box overlay beside the module: scripts/test.sh $name"
    check "$name: an example book" \
        "[ -s examples/$name/grimoire.toml ]" \
        "a book small enough to read in one screen, which CI builds"
    check "$name: the example names no command" \
        "! grep -q '^command = ' examples/$name/grimoire.toml" \
        "a shipped plugin is found beside Grimoire; the example should show that"
done

exit "$fail"
