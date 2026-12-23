#!/bin/sh
# wgfront platform script: Debian 10 (buster), archived. Its 4.19 kernel has no WireGuard.
# Run by wgfront-home.sh; it is not meant to be run by hand.
#
#   sh setup.sh match     exit 0 if this machine is Debian 10
#   sh setup.sh tools     install wireguard-tools
#   sh setup.sh module    offer the 5.10 backports kernel, which has WireGuard built in
#
# Exit codes for "module": 0 = module is available, 10 = kernel installed, REBOOT then run install again,
# 20 = nothing to do here, anything else = failed.
#
# Order of preference: the packages collected in files/ by "make-depends.sh debian10" (a small local apt
# repository, every file checked against SHA256SUMS; no network needed), then Debian's archive on the internet.

HERE=$(cd "$(dirname "$0")" && pwd)
DEPENDS=${DEPENDS:-$(dirname "$HERE")}
OSREL=${OSREL:-/etc/os-release}
KVER=${KVER:-$(uname -r)}

die() { echo "ERROR: $*" >&2; exit 1; }
ask() { printf '%s' "$1" >&2; read -r answer || die "cancelled"; printf '%s' "$answer" | tr -d '\r'; }

is_debian10() { [ -r "$OSREL" ] && ( . "$OSREL"; [ "$ID" = debian ] && [ "$VERSION_ID" = 10 ] ); }

FILES=$HERE/files

# the bundled packages are usable only if there is an index and EVERY file in files/ is listed in SHA256SUMS and matches
repo_ok() {
    [ -s "$FILES/Packages" ] || return 1
    n=0
    for f in "$FILES"/*.deb "$FILES/Packages"; do
        [ -f "$f" ] || continue
        rel=debian10/files/$(basename "$f")
        want=$(awk -v p="$rel" '$2==p {print $1}' "$DEPENDS/SHA256SUMS" 2>/dev/null | head -n 1)
        [ -n "$want" ] || { echo "Ignoring the bundled packages: $rel is not listed in SHA256SUMS." >&2; return 1; }
        [ "$(sha256sum "$f" | awk '{print $1}')" = "$want" ] || { echo "Ignoring the bundled packages: $rel does not match SHA256SUMS (damaged or changed)." >&2; return 1; }
        n=$((n+1))
    done
    [ "$n" -gt 1 ]
}

# apt, restricted to the bundled packages: no network, and the system's own package lists are left alone
local_install() {
    work=$(mktemp -d) || return 1
    echo "deb [trusted=yes] file:$FILES ./" > "$work/sources.list"
    mkdir -p "$work/lists/partial"
    apt-get -o Dir::Etc::SourceList="$work/sources.list" -o Dir::Etc::SourceParts=/dev/null \
            -o Dir::State::Lists="$work/lists" update >&2 || { rm -rf "${work:?}"; return 1; }
    apt-get -o Dir::Etc::SourceList="$work/sources.list" -o Dir::Etc::SourceParts=/dev/null \
            -o Dir::State::Lists="$work/lists" install -y "$@"; r=$?
    rm -rf "${work:?}"
    return $r
}

# apt restricted to Debian's archive: a private source list and private package-list state, so the system's own
# sources (often a dead security.debian.org or leftover cdrom line on this old release) cannot break it, and
# nothing is written to /etc/apt. The archive's release files have expired, hence Check-Valid-Until=false.
ATMP=
archive_init() {
    [ -n "$ATMP" ] && return 0
    ATMP=$(mktemp -d) || die "no temp directory"
    trap 'rm -rf "${ATMP:?}"' EXIT
    printf '%s\n' 'deb http://archive.debian.org/debian buster main' \
                   'deb http://archive.debian.org/debian-security buster/updates main' \
                   'deb http://archive.debian.org/debian buster-backports main' > "$ATMP/sources.list"
    mkdir -p "$ATMP/lists/partial"
    aapt update || die "could not read the Debian archive (archive.debian.org). Is this machine online?"
    # apt only warns when an index could not be fetched, so check that the backports list really arrived
    ls "$ATMP/lists" | grep -q 'buster-backports' || die "could not read the Debian archive (archive.debian.org). Is this machine online, and is DNS working?"
}
aapt() {
    apt-get -o Acquire::Check-Valid-Until=false -o Dir::Etc::SourceList="$ATMP/sources.list" \
            -o Dir::Etc::SourceParts=/dev/null -o Dir::State::Lists="$ATMP/lists" "$@"
}

tools() {
    if repo_ok; then
        echo "Installing wireguard-tools from the bundled packages." >&2
        local_install wireguard-tools && return 0
        echo "The bundled packages would not install; trying the internet." >&2
    fi
    archive_init
    aapt -t buster-backports install -y wireguard-tools
}

kernel() {    # kernel 5.10 from backports has WireGuard built in
    case "$(dpkg --print-architecture)" in
        amd64) kpkg=linux-image-amd64 ;;
        arm64) kpkg=linux-image-arm64 ;;
        i386)  kpkg=linux-image-686-pae ;;
        armhf) kpkg=linux-image-armmp ;;
        *) die "no backports kernel known for this CPU type: install a 5.6+ kernel yourself" ;;
    esac
    if repo_ok && grep -q "^Package: $kpkg\$" "$FILES/Packages"; then
        echo "Installing the 5.10 kernel from the bundled packages." >&2
        local_install "$kpkg" && return 0
        echo "The bundled kernel would not install; trying the internet." >&2
    fi
    archive_init
    aapt -t buster-backports install -y "$kpkg" || die "kernel install failed"
}

module() {
    case "$KVER" in 4.*) ;; *) exit 20 ;; esac
    echo >&2
    echo "Debian 10 has the old 4.19 kernel. Debian's backports archive has kernel 5.10, which includes WireGuard." >&2
    ans=$(ask 'Install the 5.10 kernel from backports now? [y/N]: ') || exit 1
    case "$ans" in y|Y|yes|YES) ;; *) die "cancelled: WireGuard needs a newer kernel" ;; esac
    kernel
    echo
    echo "Kernel installed. REBOOT now (sudo reboot), then run this install again."
    exit 10
}

case "$1" in
    match)  is_debian10 ;;
    tools)  tools ;;
    module) module ;;
    *)      echo "usage: sh setup.sh match|tools|module (run by wgfront-home.sh)" >&2; exit 2 ;;
esac
