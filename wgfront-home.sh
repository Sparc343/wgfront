#!/bin/sh
# wgfront-home: connect a Linux home machine to your wgfront VPS.
#
#   sudo sh wgfront-home.sh install       set up WireGuard, make keys, connect to the VPS
#   sudo wgfront-home start               start the tunnel (also after fixing a problem)
#   sudo wgfront-home stop                stop the tunnel now (it comes back at boot)
#   sudo wgfront-home restart             stop and start the tunnel
#   sudo wgfront-home status              show the tunnel
#   sudo wgfront-home address [ADDRESS]   change this machine's VPN address
#   sudo wgfront-home open tcp|udp|both PORT   allow a port in this machine's firewall
#   sudo wgfront-home close tcp|udp|both PORT  remove that rule again
#   sudo wgfront-home pubkey              show this machine's public key
#   sudo wgfront-home uninstall           remove the tunnel and keys

WGDIR=${WGDIR:-/etc/wireguard}
BIN=${BIN:-/usr/local/sbin/wgfront-home}
IFACE=wgfront
OSREL=${OSREL:-/etc/os-release}
DEPENDS=${DEPENDS:-$(cd "$(dirname "$0")" && pwd)/depends}
export OSREL DEPENDS
CONF=$WGDIR/$IFACE.conf

die() { echo "ERROR: $*" >&2; exit 1; }
# prompts go to the screen (stderr) so the answer alone can be captured
ask() { printf '%s' "$1" >&2; read -r answer || die "cancelled"; printf '%s' "$answer" | tr -d '\r'; }
# accept a pasted line like "PublicKey = abc=" as well as the bare value
unfield() { printf '%s' "$1" | sed -E 's/^[[:space:]]*([Pp]ublic[Kk]ey|[Ee]ndpoint|[Aa]ddress)[[:space:]]*=[[:space:]]*//; s/[[:space:]]+$//'; }
valid_key() { echo "$1" | grep -Eq '^[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=$'; }
valid_ip() { echo "$1" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' && [ -z "$(echo "$1" | tr . '\n' | awk '$1 > 255')" ]; }
valid_private() { case "$1" in 10.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*) return 0 ;; esac; return 1; }

ask_address() {    # $1 = address from the command line (optional), $2 = current address (optional)
    a=$1
    while :; do
        if [ -z "$a" ]; then
            a=$(ask "This machine address (Address, like 10.66.0.2)${2:+ [$2]}: ") || exit 1
            [ -n "$a" ] || a=$2
        fi
        a=$(unfield "$a"); a=${a%/24}
        if valid_ip "$a" && valid_private "$a" && [ "${a##*.}" -ge 2 ] && [ "${a##*.}" -le 254 ]; then break; fi
        echo "Expected a private address ending in .2 or higher, like 10.66.0.2." >&2; a=
    done
    echo "$a"
}


# ---------- distro support ----------
os_name() { [ -r "$OSREL" ] && . "$OSREL" && echo "${PRETTY_NAME:-$ID}"; }

# Old releases (Debian 10, RHEL/CentOS 7) need extra files and steps. They live in the 'depends' folder that
# sits next to this script, one folder per platform, each with a setup.sh. Modern systems never touch it.
platform_script() {
    for s in "$DEPENDS"/*/setup.sh; do
        [ -r "$s" ] && sh "$s" match 2>/dev/null && { echo "$s"; return 0; }
    done
    return 1
}

# true on releases that cannot work without their depends folder
needs_depends() {
    [ -r "$OSREL" ] && ( . "$OSREL"
        case "$ID:$VERSION_ID" in debian:10|rhel:7*|centos:7*|ol:7*|scientific:7*) exit 0 ;; esac
        exit 1 )
}

# Debian with no usable package source (typical after installing from a DVD without a network mirror): offer the
# standard mirror in a SEPARATE file. The system's own sources are never edited; 'uninstall' removes only this file.
APTSRC=${APTSRC:-/etc/apt/sources.list.d/wgfront.list}
ensure_apt_source() {    # the packages the install needs
    missing=
    for p in "$@"; do
        c=$(apt-cache policy "$p" 2>/dev/null | awk '/Candidate:/ {print $2}')
        [ -n "$c" ] && [ "$c" != "(none)" ] || missing="$missing $p"
    done
    [ -n "$missing" ] || return 0
    codename=$( . "${OSREL:-/etc/os-release}" 2>/dev/null
                [ "$ID" = debian ] && case "$VERSION_ID" in 1[1-9]|[2-9][0-9]) echo "$VERSION_CODENAME" ;; esac )
    [ -n "$codename" ] || return 0     # not Debian 11 or newer: nothing to offer
    [ -e "$APTSRC" ] && return 0       # already added by an earlier run
    echo "apt has no package source that provides:$missing" >&2
    echo "(typical after installing Debian from a DVD without a network mirror)" >&2
    ans=$(ask "Add the standard Debian mirror (deb.debian.org) for $codename? [y/N]: ") || exit 1
    case "$ans" in y|Y|yes|YES) ;; *) return 0 ;; esac
    {
        echo "# added by wgfront; 'uninstall' removes this file"
        echo "deb http://deb.debian.org/debian $codename main"
        echo "deb http://deb.debian.org/debian $codename-updates main"
        echo "deb http://deb.debian.org/debian-security $codename-security main"
    } > "$APTSRC"
    apt-get update
}

# a live image has never synced its package lists: sync once, only if pacman cannot find the package
pacman_sync() { pacman -Si "$1" >/dev/null 2>&1 || pacman -Sy --noconfirm; }

install_packages() {
    if ! command -v wg >/dev/null 2>&1; then
        if p=$(platform_script); then
            sh "$p" tools
        elif needs_depends; then
            die "$(os_name) is too old for the plain install and needs the 'depends' folder that comes with this script. Copy the whole wgfront folder (this script plus depends/) to this machine, then run this again"
        elif command -v apt-get >/dev/null 2>&1; then
            # wait up to 5 minutes if another updater (often automatic updates after first boot) holds the lock
            apt-get update
            ensure_apt_source wireguard-tools
            apt-get -o DPkg::Lock::Timeout=300 install -y wireguard || apt-get -o DPkg::Lock::Timeout=300 install -y wireguard-tools
        elif command -v dnf >/dev/null 2>&1; then dnf install -y wireguard-tools
        elif command -v yum >/dev/null 2>&1; then yum install -y wireguard-tools
        elif command -v zypper >/dev/null 2>&1; then zypper --non-interactive install wireguard-tools
        elif command -v pacman >/dev/null 2>&1; then pacman_sync wireguard-tools; pacman -S --needed --noconfirm wireguard-tools
        elif command -v apk >/dev/null 2>&1; then apk add wireguard-tools wireguard-tools-openrc
        elif command -v xbps-install >/dev/null 2>&1; then xbps-install -y wireguard-tools
        elif command -v emerge >/dev/null 2>&1; then emerge --ask=n net-vpn/wireguard-tools
        else die "unknown package manager on $(os_name): install WireGuard (wireguard-tools) yourself, then run this again"; fi
    fi
    if ! command -v wg >/dev/null 2>&1; then
        echo "WireGuard could not be installed on $(os_name)." >&2
        echo "If the messages above say 'Could not resolve host' or 'Temporary failure', this machine's network or" >&2
        echo "DNS is down: fix that (try: ping -c 2 8.8.8.8 and ping -c 2 example.com), then run this again." >&2
        echo "If they mention a lock, another update is still running: wait a few minutes" >&2
        echo "(or reboot), then run this again. A leftover 'cdrom:' line in /etc/apt/sources.list can be" >&2
        echo "commented out. Otherwise this release may be too old to carry WireGuard: install it yourself," >&2
        echo "or use a newer release, then run this again." >&2
        die "package install failed"
    fi
    command -v wg-quick >/dev/null 2>&1 || die "wg-quick is missing: install your distro's wireguard-tools package"
    command -v ip >/dev/null 2>&1 || die "the 'ip' command is missing: install iproute2"
}

# the kernel needs the WireGuard module (built in on kernel 5.6 and newer)
module_ok() {
    modprobe wireguard 2>/dev/null
    if ip link add wgtest type wireguard 2>/dev/null; then ip link del wgtest; return 0; fi
    return 1
}

# stop here unless the kernel can do WireGuard; old platforms get their own fix from the depends folder
check_module() {
    module_ok && return 0
    echo >&2
    echo "This machine's kernel ($(uname -r)) does not support WireGuard." >&2
    if p=$(platform_script); then
        sh "$p" module; rc=$?
        case $rc in
            0)  module_ok && return 0
                die "the module installed but will not load. Reboot and run this install again, or check: dmesg | tail" ;;
            10) exit 0 ;;     # the platform script has told the user what to do (for example: reboot)
            20) ;;            # nothing platform-specific to do: fall through
            *)  exit 1 ;;
        esac
    elif needs_depends; then
        die "$(os_name) needs the 'depends' folder that comes with this script to add WireGuard support to its kernel"
    fi
    echo "Install a kernel with WireGuard (5.6 or newer, or your distro's WireGuard module package)." >&2
    echo "In a container, the host machine's kernel must provide it." >&2
    ans=$(ask 'Continue anyway (the tunnel will not start)? [y/N]: ') || exit 1
    case "$ans" in y|Y|yes|YES) ;; *) die "cancelled" ;; esac
}

init_system() {
    if [ -n "$INIT" ]; then echo "$INIT"
    elif [ -d /run/systemd/system ]; then echo systemd
    elif command -v rc-update >/dev/null 2>&1 && command -v rc-service >/dev/null 2>&1; then echo openrc
    else echo none; fi
}

service_start() {    # enable at boot and start now
    case "$(init_system)" in
        systemd) systemctl enable --now "wg-quick@$IFACE" ;;
        openrc)
            [ -e "/etc/init.d/wg-quick.$IFACE" ] || ln -s /etc/init.d/wg-quick "/etc/init.d/wg-quick.$IFACE" || return 1
            rc-update add "wg-quick.$IFACE" default && rc-service "wg-quick.$IFACE" start ;;
        *)
            wg-quick up "$IFACE" || return 1
            echo "NOTE: this system's init is not systemd or OpenRC, so the tunnel is up now but will NOT start at boot." >&2
            echo "Add the command  wg-quick up $IFACE  to your startup scripts." >&2 ;;
    esac
}

service_stop() {
    case "$(init_system)" in
        systemd) systemctl disable --now "wg-quick@$IFACE" 2>/dev/null ;;
        openrc)
            rc-service "wg-quick.$IFACE" stop 2>/dev/null
            rc-update del "wg-quick.$IFACE" default 2>/dev/null
            rm -f "/etc/init.d/wg-quick.$IFACE" ;;
        *) wg-quick down "$IFACE" 2>/dev/null ;;
    esac
}

tunnel_stop() {    # stop now; the boot setting is left alone
    case "$(init_system)" in
        systemd) systemctl stop "wg-quick@$IFACE" ;;
        openrc)  rc-service "wg-quick.$IFACE" stop ;;
        *)       wg-quick down "$IFACE" ;;
    esac
}

set_address() {    # $1 = new address (optional)
    [ -e "$CONF" ] || die "not installed yet: run 'install' first"
    cur=$(awk -F'[ =/]+' '$1 == "Address" {print $2; exit}' "$CONF")
    new=$(ask_address "$1" "$cur") || exit 1
    sed -i "s|^Address = .*|Address = $new/24|" "$CONF"
    grep -q '^AllowedIPs = 0.0.0.0/0' "$CONF" || sed -i "s|^AllowedIPs = .*|AllowedIPs = ${new%.*}.0/24|" "$CONF"
    echo "Address is now $new."
    if wg show "$IFACE" >/dev/null 2>&1; then tunnel_stop 2>/dev/null; service_start && sleep 3 && wg show "$IFACE"; fi
}

firewall_tool() {
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q '^Status: active'; then echo ufw
    elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then echo firewalld
    else echo none; fi
}

fw_port() {    # $1 = open or close, $2 = tcp, udp or both, $3 = port
    case "$2" in
        both) fw_port_one "$1" tcp "$3" && fw_port_one "$1" udp "$3" ;;
        *)    fw_port_one "$1" "$2" "$3" ;;
    esac
}

fw_port_one() {    # $1 = open or close, $2 = tcp or udp, $3 = port
    case "$2" in tcp|udp) ;; *) die "protocol must be tcp, udp or both" ;; esac
    echo "$3" | grep -Eq '^[0-9]{1,5}(:[0-9]{1,5})?$' || die "port must be a number you choose (PORT), or a range (PORT:PORT)"
    case "$(firewall_tool)" in
        ufw)
            if [ "$1" = open ]; then ufw allow "$3/$2"; else ufw delete allow "$3/$2"; fi ;;
        firewalld)
            fp=$(echo "$3" | tr : -)
            if [ "$1" = open ]; then firewall-cmd --permanent --add-port="$fp/$2"
            else firewall-cmd --permanent --remove-port="$fp/$2"; fi
            firewall-cmd --reload ;;
        none) echo "No active firewall found (ufw or firewalld), so nothing needed doing." ;;
    esac
}

install_all() {
    [ -e "$CONF" ] && die "$CONF already exists. To retry the tunnel run 'sudo sh $0 start'; to start over run 'uninstall' first."
    install_packages || die "package install failed"
    check_module

    umask 077
    mkdir -p "$WGDIR"
    [ -s "$WGDIR/private.key" ] || wg genkey > "$WGDIR/private.key" || die "key generation failed"
    wg pubkey < "$WGDIR/private.key" > "$WGDIR/public.key" || die "key generation failed"

    echo
    echo "This machine's PUBLIC key (safe to share):"
    echo "  $(cat "$WGDIR/public.key")"
    echo
    echo "On the VPS run:  sudo wgfront add"
    echo "and paste the key above. It will print the settings to enter here."
    echo

    while :; do
        vkey=$(ask 'VPS public key (PublicKey line): ') || exit 1; vkey=$(unfield "$vkey")
        valid_key "$vkey" && break
        echo "That is not a WireGuard key (44 characters ending in =)." >&2
    done
    while :; do
        vip=$(ask 'VPS public IP (Endpoint, without :51820): ') || exit 1; vip=$(unfield "$vip")
        vip=${vip%:51820}
        valid_ip "$vip" && break
        echo "That is not an IPv4 address." >&2
    done
    addr=$(ask_address) || exit 1
    allowed=0.0.0.0/0
    all=$(ask "Send ALL of this machine's internet traffic through the VPS? Hosting needs this. [Y/n] (n = VPN network only, for tests): ") || exit 1
    case "$all" in n|N|no|NO) allowed=${addr%.*}.0/24 ;; esac

    cat > "$CONF" <<CFG
[Interface]
Address = $addr/24
PostUp = wg set %i private-key $WGDIR/private.key
PostUp = wg set %i peer $vkey persistent-keepalive 0
PostUp = wg set %i peer $vkey persistent-keepalive 25

[Peer]
PublicKey = $vkey
Endpoint = $vip:51820
AllowedIPs = $allowed
PersistentKeepalive = 25
CFG
    chmod 600 "$CONF"
    cp "$0" "$BIN" && chmod 755 "$BIN" || die "could not install $BIN"

    service_start || die "tunnel failed to start. Run 'sudo wg-quick up $IFACE' to see why; once fixed, run 'sudo wgfront-home start'"
    n=0; while [ $n -lt 15 ] && ! wg show "$IFACE" 2>/dev/null | grep -q 'latest handshake'; do sleep 1; n=$((n+1)); done
    echo
    wg show "$IFACE" | grep -E 'interface|handshake|transfer' || true
    echo
    if wg show "$IFACE" 2>/dev/null | grep -q 'latest handshake'; then echo "Connected."
    else echo "No handshake yet. On the VPS check 'sudo wgfront hosts', then run 'sudo wg show $IFACE' here in a minute."; fi
    echo "Open a port for each server you host, like: sudo wgfront-home open tcp|udp|both PORT"
    if [ "$allowed" = 0.0.0.0/0 ]; then echo "While connected, this machine's IPv4 internet traffic goes through the VPS."
    else echo "VPN-only mode: only traffic to the VPN network uses the tunnel, so forwarded ports will not work from this machine."; fi
}

uninstall_all() {
    service_stop
    rm -f "$CONF" "$WGDIR/private.key" "$WGDIR/public.key" "$BIN"
    grep -q 'added by wgfront' "$APTSRC" 2>/dev/null && rm -f "$APTSRC" && echo "Removed the Debian mirror entry that install added ($APTSRC)."
    echo "Removed the tunnel and keys. The WireGuard package is left installed."
}

[ "$(id -u)" = 0 ] || die "run with sudo"
case "$1" in
    install)   install_all ;;
    start)     [ -e "$CONF" ] || die "not installed yet: run 'install' first"; service_start && sleep 3 && wg show "$IFACE" ;;
    stop)      [ -e "$CONF" ] || die "not installed yet"; tunnel_stop && echo "Stopped. It starts again at boot ('start' brings it back now)." ;;
    restart)   [ -e "$CONF" ] || die "not installed yet"; tunnel_stop 2>/dev/null; service_start && sleep 3 && wg show "$IFACE" ;;
    address)   set_address "$2" ;;
    status)   wg show "$IFACE" ;;
    pubkey)    cat "$WGDIR/public.key" ;;
    open)      fw_port open "$2" "$3" ;;
    close)     fw_port close "$2" "$3" ;;
    uninstall) uninstall_all ;;
    *)         sed -n '2,13s/^# \{0,1\}//p' "$0"; exit 1 ;;
esac
