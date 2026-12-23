#!/bin/sh
# wgfront platform script: RHEL / CentOS / Oracle Linux 7 (kernel 3.10, end of life).
# Run by wgfront-home.sh; it is not meant to be run by hand.
#
#   sh setup.sh match     exit 0 if this machine is RHEL-family 7
#   sh setup.sh tools     install wireguard-tools
#   sh setup.sh module    make the WireGuard kernel module available
#
# Exit codes for "module": 0 = module installed, 20 = nothing to do here, anything else = failed.
#
# Order of preference everywhere: a file in this folder (checked against SHA256SUMS),
# then the installation DVD/ISO if it is mounted or inserted, then the internet.

HERE=$(cd "$(dirname "$0")" && pwd)
DEPENDS=${DEPENDS:-$(dirname "$HERE")}
OSREL=${OSREL:-/etc/os-release}
YUMREPOS=${YUMREPOS:-/etc/yum.repos.d}
COMPAT_VER=${COMPAT_VER:-1.0.20220627}
MEDIA_MNT=${MEDIA_MNT:-/mnt/wgfront-media}
KVER=${KVER:-$(uname -r)}
KSRC=${KSRC:-/usr/src/kernels}

die() { echo "ERROR: $*" >&2; exit 1; }
ask() { printf '%s' "$1" >&2; read -r answer || die "cancelled"; printf '%s' "$answer" | tr -d '\r'; }

is_el7() {
    [ -r "$OSREL" ] && ( . "$OSREL"
        case "$ID $ID_LIKE" in *rhel*|*centos*) ;; *) exit 1 ;; esac
        case "$ID" in fedora) exit 1 ;; esac
        case "$VERSION_ID" in 7|7.*) exit 0 ;; *) exit 1 ;; esac )
}

# ---------- bundled files ----------
# bundled REL  -> prints the path if depends/REL exists AND matches its SHA-256 in SHA256SUMS
bundled() {
    f=$DEPENDS/$1
    [ -f "$f" ] || return 1
    want=$(sed -n "s|^\([0-9a-f]\{64\}\)  $1\$|\1|p" "$DEPENDS/SHA256SUMS" 2>/dev/null | head -n 1)
    [ -n "$want" ] || { echo "Ignoring $1: it is not listed in SHA256SUMS." >&2; return 1; }
    have=$(sha256sum "$f" | awk '{print $1}')
    [ "$have" = "$want" ] || { echo "Ignoring $1: its checksum does not match SHA256SUMS (damaged or changed)." >&2; return 1; }
    echo "$f"
}

# ---------- repositories ----------
write_repo() {    # name, description, baseurl, gpgcheck, gpgkey(optional)
    mkdir -p "$YUMREPOS"
    {
        echo "[$1]"; echo "name=$2"; echo "baseurl=$3"; echo "enabled=0"; echo "gpgcheck=$4"
        [ -n "$5" ] && echo "gpgkey=$5"
    } > "$YUMREPOS/$1.repo"
}

# import a repo signing key, trying each address in turn (yum alone gives up on the first bad address)
import_key() {
    for u in "$@"; do rpm --import "$u" 2>/dev/null && return 0; done
    echo "WARNING: could not fetch the signing key from: $*" >&2
    return 1
}

net_repos() {    # online fallbacks; the stock EPEL/CentOS 7 files point at retired mirrors, so they are described here
    write_repo wgfront-epel7 "wgfront EPEL 7 (archive)" \
        "${EPEL7_BASE:-https://dl.fedoraproject.org/pub/archive/epel/7/\$basearch/}" "${GPGCHECK:-1}" \
        "${EPEL7_KEY:-https://dl.fedoraproject.org/pub/epel/RPM-GPG-KEY-EPEL-7}"
    # CentOS 7.9 shares RHEL 7.9's kernel and libraries, so its archive can supply build tools without a subscription
    write_repo wgfront-vault7-os "wgfront CentOS 7.9 vault (os)" \
        "${VAULT7_BASE:-https://vault.centos.org/7.9.2009}/os/\$basearch/" "${GPGCHECK:-1}" \
        "${VAULT7_KEY:-https://vault.centos.org/RPM-GPG-KEY-CentOS-7}"
    write_repo wgfront-vault7-updates "wgfront CentOS 7.9 vault (updates)" \
        "${VAULT7_BASE:-https://vault.centos.org/7.9.2009}/updates/\$basearch/" "${GPGCHECK:-1}" \
        "${VAULT7_KEY:-https://vault.centos.org/RPM-GPG-KEY-CentOS-7}"
}

# find installation media: a mounted DVD, an ISO named in EL7_ISO, or the optical drive.
# prints the directory that holds repodata/ and sets MOUNTED_BY_US when this script mounted it.
MOUNTED_BY_US=
find_media() {
    for d in ${EL7_MEDIA:-} /run/media/*/* /media/* /media /mnt/* /mnt /run/install/repo; do
        [ -f "$d/repodata/repomd.xml" ] && [ -d "$d/Packages" ] && { echo "$d"; return 0; }
    done
    mkdir -p "$MEDIA_MNT"
    if [ -n "${EL7_ISO:-}" ] && [ -f "$EL7_ISO" ]; then
        mount -o loop,ro "$EL7_ISO" "$MEDIA_MNT" 2>/dev/null
    else
        for dev in /dev/cdrom /dev/sr0 /dev/dvd; do
            [ -b "$dev" ] && mount -o ro "$dev" "$MEDIA_MNT" 2>/dev/null && break
        done
    fi
    if [ -f "$MEDIA_MNT/repodata/repomd.xml" ] && [ -d "$MEDIA_MNT/Packages" ]; then
        MOUNTED_BY_US=1; echo "$MEDIA_MNT"; return 0
    fi
    umount "$MEDIA_MNT" 2>/dev/null; rmdir "$MEDIA_MNT" 2>/dev/null
    return 1
}

release_media() {
    [ -n "$MOUNTED_BY_US" ] && { umount "$MEDIA_MNT" 2>/dev/null; rmdir "$MEDIA_MNT" 2>/dev/null; MOUNTED_BY_US=; }
    rm -f "$YUMREPOS/wgfront-media.repo"
}

# installation media is the user's own, so it is trusted without a signature check
use_media() {
    m=$(find_media) || return 1
    echo "Using the installation media at $m as a local repository." >&2
    write_repo wgfront-media "wgfront installation media" "file://$m" 0 ""
    return 0
}

# ---------- wireguard-tools ----------
tools() {
    rpm_file=$(bundled "el7/files/wireguard-tools-1.0.20210914-1.el7.x86_64.rpm") && {
        echo "Installing the bundled wireguard-tools." >&2
        if yum -y --disablerepo='*' localinstall "$rpm_file"; then return 0; fi
        # a missing dependency may be on the installation media
        if use_media; then
            yum -y --disablerepo='*' --enablerepo=wgfront-media localinstall "$rpm_file"; r=$?
            release_media; [ $r = 0 ] && return 0
        fi
        echo "The bundled package would not install; trying the internet." >&2
    }
    echo "Downloading wireguard-tools from the EPEL archive." >&2
    net_repos
    import_key "${EPEL7_KEY:-https://dl.fedoraproject.org/pub/epel/RPM-GPG-KEY-EPEL-7}" \
               https://archives.fedoraproject.org/pub/archive/epel/RPM-GPG-KEY-EPEL-7
    yum -y --disablerepo='*' --enablerepo=wgfront-epel7 install wireguard-tools
}

# ---------- the kernel module ----------
# ready-made module for exactly this kernel, if one was put in modules/<kernel>/
prebuilt_module() {
    mod=$(bundled "el7/modules/$KVER/wireguard.ko") || return 1
    modinfo -F vermagic "$mod" 2>/dev/null | grep -q "^$KVER " || { echo "Ignoring the bundled module: it is not built for $KVER." >&2; return 1; }
    dest=/lib/modules/$KVER/extra
    mkdir -p "$dest" && cp "$mod" "$dest/wireguard.ko" && depmod -a || return 1
    # a module that will not load (for example a kernel with a different build of the same version) is removed again
    if ! modprobe wireguard 2>/dev/null; then
        rm -f "$dest/wireguard.ko"; depmod -a
        echo "The bundled module would not load on this kernel; building from source instead." >&2
        return 1
    fi
    echo "Installed the bundled module for $KVER." >&2
}

# download the module source: the author's site first (checked against the published SHA-256), then kernel.org's mirror
fetch_source() {
    out=$1
    sum=362d412693c8fe82de00283435818d5c5def7f15e2433a07a9fe99d0518f63c0    # published for the 1.0.20220627 .tar.xz
    for u in "https://git.zx2c4.com/wireguard-linux-compat/snapshot/wireguard-linux-compat-$COMPAT_VER.tar.xz" \
             "https://git.kernel.org/pub/scm/linux/kernel/git/zx2c4/wireguard-linux-compat.git/snapshot/wireguard-linux-compat-$COMPAT_VER.tar.gz"; do
        echo "Downloading $u" >&2
        rm -f "$out"
        curl -fsSL --connect-timeout 20 --max-time 300 -o "$out" "$u" || continue
        [ -s "$out" ] || continue
        case "$u:$COMPAT_VER" in
            *.tar.xz:1.0.20220627)
                echo "$sum  $out" | sha256sum -c >/dev/null 2>&1 || { echo "Checksum did not match; trying the next address." >&2; continue; } ;;
        esac
        return 0
    done
    return 1
}

# unpack a .tar.* or .zip into a directory
unpack() {    # $1 file, $2 directory
    case "$1" in
        *.zip)
            if command -v unzip >/dev/null 2>&1; then unzip -q "$1" -d "$2"
            else
                py=$(command -v python3 || command -v python) || return 1
                "$py" -c 'import sys,zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$1" "$2"
            fi ;;
        *) tar -xf "$1" -C "$2" ;;
    esac
}

# gcc, make and the headers for the RUNNING kernel: already present, else installation media, else the CentOS archive
build_tools() {
    ready() { command -v gcc >/dev/null 2>&1 && command -v make >/dev/null 2>&1 && [ -d "$KSRC/$KVER" ]; }
    ready && return 0
    kdev="kernel-devel-$KVER"
    if use_media; then
        yum -y --disablerepo='*' --enablerepo=wgfront-media install gcc make "$kdev"; r=$?
        release_media
        [ $r = 0 ] && ready && return 0
        echo "The installation media did not have everything (it needs $kdev); trying the internet." >&2
    fi
    net_repos
    import_key "${VAULT7_KEY:-https://vault.centos.org/RPM-GPG-KEY-CentOS-7}" https://www.centos.org/keys/RPM-GPG-KEY-CentOS-7
    # only the CentOS 7.9 'os' archive is used first, so nothing already installed gets upgraded
    yum -y --disablerepo='*' --enablerepo=wgfront-vault7-os install gcc make "$kdev" \
        || yum -y --disablerepo='*' --enablerepo=wgfront-vault7-os --enablerepo=wgfront-vault7-updates install gcc make "$kdev" \
        || die "could not install gcc, make and $kdev. They must match the running kernel ($KVER). Put the installation DVD in the drive (or set EL7_ISO=/path/to.iso), or install them yourself, then run this again"
}

build_module() {
    build_tools
    work=$(mktemp -d) || die "no temp directory"
    src=${COMPAT_TARBALL:-}
    [ -n "$src" ] || src=$(bundled "el7/files/wireguard-linux-compat-$COMPAT_VER.tar.xz") \
        || src=$(bundled "el7/files/wireguard-linux-compat-$COMPAT_VER.zip")
    if [ -z "$src" ]; then
        src=$work/compat.tar
        fetch_source "$src" || die "no module source: it is not in the depends folder and the download failed from every address. On another computer, download wireguard-linux-compat-$COMPAT_VER.tar.xz from git.zx2c4.com, copy it here, and run: COMPAT_TARBALL=/path/to/it sh wgfront-home.sh install"
    else
        echo "Using the module source $(basename "$src")." >&2
    fi
    unpack "$src" "$work" || die "could not unpack the module source"
    ( cd "$work"/wireguard-linux-compat-*/src && make && make install ) || die "module build failed"
    depmod -a
    rm -rf "$work"
    echo "Built the module for kernel $KVER. It is not rebuilt when the kernel is updated:" >&2
    echo "after a kernel update the module must be built again, so the simplest way is to keep this kernel (yum: --exclude='kernel*')." >&2
}

module() {
    echo >&2
    echo "RHEL/CentOS 7 has no built-in WireGuard; a kernel module has to be installed for kernel $KVER." >&2
    ans=$(ask 'Install the WireGuard kernel module now? [y/N]: ') || exit 1
    case "$ans" in y|Y|yes|YES) ;; *) die "cancelled: WireGuard needs a kernel module" ;; esac
    prebuilt_module && return 0
    build_module
}

case "$1" in
    match)  is_el7 ;;
    tools)  tools ;;
    module) module ;;
    *)      echo "usage: sh setup.sh match|tools|module (run by wgfront-home.sh)" >&2; exit 2 ;;
esac
