#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Make a Debian package of dksh from an install tree (docs/PACKAGING.md).
#
# usage: tools/mkdeb.sh PREFIX VERSION OUTDIR
#   PREFIX   what `zig build -Dtarget=x86_64-linux-gnu --prefix PREFIX` wrote
#   VERSION  as in build.zig.zon, e.g. 0.16.0-alpha.8
set -eu
prefix=$1
# `~` sorts before the release: 0.16.0~alpha.8 < 0.16.0.
version=$(printf '%s' "$2" | sed 's/-/~/')
out=$3/dksh_${version}_amd64.deb
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT

mkdir -p "$root/DEBIAN" "$root/usr"
cp -r "$prefix/bin" "$prefix/share" "$prefix/lib" "$root/usr/"
cp -r "$prefix/etc" "$root/"
strip --strip-all "$root"/usr/bin/*
# man reads the roff pages; the Markdown copies are for dkman.
find "$root/usr/share/man" -name '*.md' -delete
find "$root/usr/share/man" -type f -exec gzip -n9 {} +
chmod -R u=rwX,go=rX "$root"

(cd "$root" && find etc -type f | sed 's|^|/|' | LC_ALL=C sort) > "$root/DEBIAN/conffiles"
cat > "$root/DEBIAN/control" <<CONTROL
Package: dksh
Version: $version
Architecture: amd64
Maintainer: BearzRobotics <BearzRobotics@users.noreply.github.com>
Installed-Size: $(du -ks --exclude=DEBIAN "$root" | cut -f1)
Depends: libc6, debianutils
Section: shells
Priority: optional
Homepage: https://github.com/BearzRobotics/dksh
Description: shell with a C-like scripting language
 An interactive shell with job control and completion, and a scripting
 language with real types, classes and errors that stop the script. It is
 not compatible with sh or bash. This is early software.
CONTROL
cat > "$root/DEBIAN/postinst" <<'POSTINST'
#!/bin/sh
set -e
if [ "$1" = configure ]; then add-shell /usr/bin/dksh; fi
POSTINST
cat > "$root/DEBIAN/prerm" <<'PRERM'
#!/bin/sh
set -e
if [ "$1" = remove ]; then remove-shell /usr/bin/dksh; fi
PRERM
chmod 755 "$root/DEBIAN/postinst" "$root/DEBIAN/prerm"
dpkg-deb --root-owner-group --build "$root" "$out"
