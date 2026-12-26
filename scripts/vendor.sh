#!/bin/sh
# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
#
# Vendor the decks deck.toml names into vendor/, at the commits camcorder.lock
# pins: today only @jennifer/themes, the themes Grimoire shares with cantrip
# and lore, which comes from its repository through [sources].
#
#   scripts/vendor.sh
#
# Uses jvc when it is installed. Otherwise it runs jvc straight from a clone of
# a pinned release (JVC_REF), which needs only an interpreter with git beside
# it. JENNIFER picks the interpreter, and may be a whole command, as in
# scripts/test.sh: CI runs it in a container,
#
#   JENNIFER="docker run --rm --user $(id -u):$(id -g) -e HOME=/tmp \
#       -v $PWD:/work jennifer-git:test" scripts/vendor.sh
#
# so the clone goes inside the tree (.jvc/, ignored), where the container sees
# it, and is removed again: nothing is left behind but vendor/.

set -eu

JVC_REF="${JVC_REF:-0.4.0}"
cd "$(dirname "$0")/.."

if [ -z "${JENNIFER:-}" ] && command -v jvc >/dev/null 2>&1; then
    exec jvc install
fi
JENNIFER="${JENNIFER:-jennifer}"

clone=.jvc/jvc
trap 'rm -rf "$clone"' EXIT
rm -rf "$clone"
git clone --quiet --depth 1 --branch "$JVC_REF" \
    https://github.com/jennifer-language/jvc.git "$clone"
# shellcheck disable=SC2086
$JENNIFER run "$clone/bin/jvc" install
