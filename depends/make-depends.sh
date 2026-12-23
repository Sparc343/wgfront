#!/bin/sh
# wgfront maintainer tool: fill (or refresh) the depends folder while the files still exist online.
# Run it on an internet-connected Linux machine (from the wgfront folder or from inside depends),
# then copy the whole wgfront folder to the machines that need it.
#
#   sh depends/make-depends.sh el7        download the RHEL/CentOS 7 files (wireguard-tools and the module source)
#   sh depends/make-depends.sh debian10   run as root ON a Debian 10 machine: collect the 5.10 kernel, wireguard-tools
#                                         and whatever they need that this machine lacks (best on a fresh install)
#   sh depends/make-depends.sh sums       rewrite depends/SHA256SUMS for every file under depends/
#
# Every run finishes by rewriting SHA256SUMS. The scripts refuse any bundled file that is not listed there
# or does not match, so a damaged or swapped file is ignored instead of installed.

D=$(cd "$(dirname "$0")" && pwd)    # this script lives in the depends folder itself
die() { echo "ERROR: $*" >&2; exit 1; }

# fetch URL DEST [SHA256]   (the checksum is only compared when one is given)
fetch() {
    mkdir -p "$(dirname "$2")"
    echo "Downloading $1"
    curl -fsSL --connect-timeout 20 --max-time 600 -o "$2.part" "$1" || { rm -f "$2.part"; die "download failed: $1"; }
    [ -s "$2.part" ] || { rm -f "$2.part"; die "empty download: $1"; }
    if [ -n "$3" ]; then
        [ "$(sha256sum "$2.part" | awk '{print $1}')" = "$3" ] || { rm -f "$2.part"; die "checksum mismatch: $1"; }
    fi
    mv "$2.part" "$2"
}

sums() {
    ( cd "$D" && find . -type f ! -name SHA256SUMS ! -name '*.md' ! -name '*.sh' ! -name '*.txt' | sed 's|^\./||' | sort | xargs sha256sum > SHA256SUMS )
    echo "Wrote $D/SHA256SUMS:"; cat "$D/SHA256SUMS"
}

case "$1" in
    el7)
        v=1.0.20220627
        # published SHA-256 of the author's .tar.xz, and the checksum of the EPEL package this was built against
        fetch "https://git.zx2c4.com/wireguard-linux-compat/snapshot/wireguard-linux-compat-$v.tar.xz" \
              "$D/el7/files/wireguard-linux-compat-$v.tar.xz" 362d412693c8fe82de00283435818d5c5def7f15e2433a07a9fe99d0518f63c0
        fetch "https://dl.fedoraproject.org/pub/archive/epel/7/x86_64/Packages/w/wireguard-tools-1.0.20210914-1.el7.x86_64.rpm" \
              "$D/el7/files/wireguard-tools-1.0.20210914-1.el7.x86_64.rpm" 249fdc57a34d60fd7da57641eb36c2fc65f8c213bf60d0d90ec082d241a47dfb
        sums ;;
    debian10)
        [ -r /etc/os-release ] && . /etc/os-release
        [ "$ID" = debian ] && [ "$VERSION_ID" = 10 ] || die "run this on a Debian 10 machine (it uses that machine's apt)"
        [ "$(id -u)" = 0 ] || die "run this as root (sudo): it reads the archive's package lists"
        case "$(dpkg --print-architecture)" in
            amd64) kpkg=linux-image-amd64 ;;
            arm64) kpkg=linux-image-arm64 ;;
            i386)  kpkg=linux-image-686-pae ;;
            armhf) kpkg=linux-image-armmp ;;
            *) die "no backports kernel known for this CPU type" ;;
        esac
        # Debian's archive only, with private state: the system's own apt sources (often a dead security.debian.org
        # line on this release) cannot break it, and nothing is written to /etc/apt
        tmp=$(mktemp -d) || die "no temp directory"
        trap 'rm -rf "${tmp:?}"' EXIT
        printf '%s\n' 'deb http://archive.debian.org/debian buster main' \
                       'deb http://archive.debian.org/debian-security buster/updates main' \
                       'deb http://archive.debian.org/debian buster-backports main' > "$tmp/sources.list"
        mkdir -p "$tmp/lists/partial"
        # the archive's release files have expired, hence Check-Valid-Until=false
        aapt() { apt-get -o Acquire::Check-Valid-Until=false -o Dir::Etc::SourceList="$tmp/sources.list" \
                         -o Dir::Etc::SourceParts=/dev/null -o Dir::State::Lists="$tmp/lists" "$@"; }
        aapt update || die "could not read the Debian archive (archive.debian.org). Is this machine online?"
        # apt only warns when an index could not be fetched, so check that the backports list really arrived
        ls "$tmp/lists" | grep -q 'buster-backports' || die "could not read the Debian archive (archive.debian.org). Is this machine online, and is DNS working?"
        # exactly what installing the 5.10 kernel and wireguard-tools would fetch on THIS machine (a fresh install is best:
        # anything already installed here is not collected). --reinstall makes the two packages themselves always show up.
        want=$(aapt -s --reinstall -t buster-backports install "$kpkg" wireguard-tools \
               | sed -n 's/^Inst \([^ ]*\) \(\[[^]]*\] \)\{0,1\}(\([^ ]*\) .*/\1=\3/p')
        [ -n "$want" ] || die "apt did not list any packages to download"
        echo "Collecting:"; echo "$want" | sed 's/^/  /'
        F=$D/debian10/files
        mkdir -p "$F"
        rm -f "$F"/*.deb "$F/Packages"
        # shellcheck disable=SC2086
        ( cd "$F" && aapt download $want ) || die "download failed"
        # an index, so the packages can be installed later as a small local apt repository (no network needed)
        if command -v apt-ftparchive >/dev/null 2>&1; then ( cd "$F" && apt-ftparchive packages . > Packages )
        elif command -v dpkg-scanpackages >/dev/null 2>&1; then ( cd "$F" && dpkg-scanpackages -m . > Packages 2>/dev/null )
        else die "need apt-utils or dpkg-dev to build the index: apt-get install apt-utils"; fi
        [ -s "$F/Packages" ] || die "the package index is empty"
        echo "Collected $(ls "$F"/*.deb | wc -l) packages, $(du -ch "$F"/*.deb | tail -n 1 | awk '{print $1}') in total."
        sums ;;
    sums) sums ;;
    *) sed -n '2,10s/^# \{0,1\}//p' "$0"; exit 1 ;;
esac
