#!/bin/sh
# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
#
# Assemble the Grimoire `.deb`. Grimoire is architecture-independent Jennifer
# source, so one `all` package serves every platform the interpreter runs on.
#
# Usage:
#   scripts/build-deb.sh <version> <out-dir> [<tree>]
#
# Arguments:
#   <version>  the release version, the bare SemVer tag. A prerelease
#              (0.5.0-rc.1) goes into the control file with each `-` turned
#              into `~` (0.5.0~rc.1): a Debian hyphen starts the revision, and
#              `~` sorts before the release. The file name keeps the version as
#              given, matching the tag; GitHub renames release assets whose
#              names carry a `~`.
#   <out-dir>  the directory to write the .deb into.
#   <tree>     the checkout to package, by default the one this script is in;
#              see scripts/build-tarball.sh. The control file and the copyright
#              always come from this script's own checkout.
#
# Output:
#   <out-dir>/grimoire_<version>_all.deb
#   <out-dir>/grimoire_<version>_all.deb.sha256

set -eu

if [ $# -lt 2 ] || [ $# -gt 3 ]; then
    echo "usage: $0 <version> <out-dir> [<tree>]" >&2
    exit 2
fi

VERSION="$1"
OUT="$2"
DEB_VERSION="$(printf '%s\n' "$VERSION" | sed 's/-/~/g')"

if ! command -v dpkg-deb >/dev/null 2>&1; then
    echo "dpkg-deb not found; install dpkg-dev (Debian/Ubuntu) or run on a Debian host" >&2
    exit 2
fi

HERE="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
ROOT="$(cd "${3:-$HERE}" && pwd)"
PKG_DIR="$HERE/packaging"

# One timestamp for the changelog and every member, so rebuilding a commit
# gives the same bytes: SOURCE_DATE_EPOCH when set (the release pipeline passes
# the tag's commit date), else the HEAD commit date, else "now" outside git,
# which is not reproducible.
if [ -z "${SOURCE_DATE_EPOCH:-}" ]; then
    SOURCE_DATE_EPOCH="$(git -C "$ROOT" log -1 --format=%ct 2>/dev/null || true)"
fi
if [ -z "${SOURCE_DATE_EPOCH:-}" ]; then
    SOURCE_DATE_EPOCH="$(date +%s)"
fi
export SOURCE_DATE_EPOCH
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
# mktemp makes it 0700; the package root has to be world-readable or dpkg
# unpacks a directory nobody but root can traverse.
chmod 755 "$STAGE"

# The dependency floor comes from Grimoire's own [engines], so the package
# cannot promise an interpreter the code refuses.
ENGINE_FLOOR="$(
    awk '
        /^\[engines\]/      { inside = 1; next }
        /^\[/               { inside = 0 }
        inside && /^[[:space:]]*jennifer[[:space:]]*=/ {
            if (match($0, /[0-9]+\.[0-9]+\.[0-9]+/)) {
                print substr($0, RSTART, RLENGTH)
                exit
            }
        }
    ' "$ROOT/deck.toml"
)"
if [ -z "$ENGINE_FLOOR" ]; then
    echo "could not read the jennifer floor from [engines] in deck.toml" >&2
    exit 1
fi

# The vendored decks - the themes, at the commits camcorder.lock pins - which
# the imports find in vendor/ beside src/. vendor/ is not in git, so the tree
# has to be vendored first (scripts/vendor.sh); a tree with no lock needs none.
if [ -f "$ROOT/camcorder.lock" ] && [ ! -d "$ROOT/vendor" ]; then
    echo "$ROOT/vendor is missing: run scripts/vendor.sh there first" >&2
    exit 1
fi

# --- the payload ------------------------------------------------------------
#
# The runtime tree, exactly as the release tarball holds it, under /usr/share,
# since all of it is architecture-independent text. bin/, src/, vendor/ and
# plugins/ stay siblings: the launcher looks one directory up from its own
# resolved path for `src/`, the imports find `vendor/` above the program, and
# Grimoire finds the plugins it ships beside it.
APP="$STAGE/usr/share/grimoire"
install -Dm755 "$ROOT/bin/grimoire" "$APP/bin/grimoire"
install -Dm644 "$ROOT/deck.toml" "$APP/deck.toml"
dirs="src plugins"
if [ -f "$ROOT/camcorder.lock" ]; then
    install -Dm644 "$ROOT/camcorder.lock" "$APP/camcorder.lock"
    dirs="src vendor plugins"
fi

# The test overlays are not shipped: nothing imports them at run time.
for d in $dirs; do
    (cd "$ROOT" && find "$d" -type f ! -name '*_test.j' | LC_ALL=C sort) |
        while read -r f; do
            case "$f" in
                plugins/grimoire-*) mode=755 ;;
                *) mode=644 ;;
            esac
            install -Dm"$mode" "$ROOT/$f" "$APP/$f"
        done
done

# A symlink, as `jvc app install` writes: the launcher resolves it before it
# looks for `src/`.
install -dm755 "$STAGE/usr/bin"
ln -s /usr/share/grimoire/bin/grimoire "$STAGE/usr/bin/grimoire"

DOC="$STAGE/usr/share/doc/grimoire"
install -Dm644 "$ROOT/README.md" "$DOC/README.md"
(cd "$ROOT" && find docs -type f -name '*.md' | LC_ALL=C sort) |
    while read -r f; do
        install -Dm644 "$ROOT/$f" "$DOC/$f"
    done
install -Dm644 "$PKG_DIR/debian/copyright" "$DOC/copyright"

# Debian policy 4.4 wants a package changelog; the upstream one is the GitHub
# release notes.
CHANGELOG="$DOC/changelog.Debian"
cat > "$CHANGELOG" <<EOF
grimoire ($DEB_VERSION) unstable; urgency=low

  * Upstream release $VERSION. See
    https://github.com/jennifer-language/grimoire/releases for full notes.

 -- mplx <mplx@jennifer-lang.dev>  $(LC_ALL=C date -R -u -d "@$SOURCE_DATE_EPOCH")
EOF
gzip -9n "$CHANGELOG"

# --- control ----------------------------------------------------------------
#
# DEBIAN/control must be one binary paragraph with Package first;
# packaging/debian/control is source-style (Source paragraph, blank line,
# Package paragraph), which dpkg-deb rejects. So: emit Package, Version and
# Architecture first, pass the rest through, and drop the source-only fields
# and blank lines. Description continuation lines (" ...", " .") are not blank
# and survive.
install -dm755 "$STAGE/DEBIAN"
awk -v ver="$DEB_VERSION" -v floor="$ENGINE_FLOOR" '
    BEGIN {
        print "Package: grimoire"
        print "Version: " ver
        print "Architecture: all"
    }
    /^Source:|^Vcs-|^Standards-Version:|^Package:|^Architecture:/ { next }
    /^[[:space:]]*$/ { next }
    { gsub(/@ENGINE_FLOOR@/, floor); print }
' "$PKG_DIR/debian/control" > "$STAGE/DEBIAN/control"

# md5sums for dpkg's bookkeeping (recommended, not required). The symlink is
# skipped: dpkg does not checksum links.
(
    cd "$STAGE"
    find usr -type f -print0 | LC_ALL=C sort -z | xargs -0 md5sum > DEBIAN/md5sums
)

# Every member gets the one timestamp, so the archive does not record when the
# staging copy was made.
find "$STAGE" -exec touch -h -d "@$SOURCE_DATE_EPOCH" '{}' +

mkdir -p "$OUT"
DEB="$OUT/grimoire_${VERSION}_all.deb"
dpkg-deb --root-owner-group --build "$STAGE" "$DEB"

# Sidecar checksum so users can verify the download.
(cd "$OUT" && sha256sum "$(basename "$DEB")" > "$(basename "$DEB").sha256")

echo "built $DEB (version $DEB_VERSION, depends on jennifer >= $ENGINE_FLOOR)"
