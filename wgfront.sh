#!/bin/sh
# wgfront: turn a fresh Linux VPS into a public front door for a home server.
#
#   sudo sh wgfront.sh install                 set up everything (asks for a machine name, key and VPN network)
#   sudo wgfront add [NAME]                    add a home machine (asks for what is missing)
#   sudo wgfront remove NAME                   remove a machine and its ports
#   sudo wgfront rename [OLD] [NEW]            rename a machine (address, key and ports stay)
#   sudo wgfront address [NAME] [ADDRESS]      change a machine's VPN address (then change it on the machine too)
#   sudo wgfront hosts                         list machines
#   sudo wgfront network [ADDRESS]             change the VPN network (default 10.66.0.1)
#   sudo wgfront start|stop|restart            control the tunnel
#   sudo wgfront add tcp|udp|both PORT [NAME]  send a port to a machine (a range is PORT:PORT)
#   sudo wgfront remove tcp|udp|both PORT      close it again
#   sudo wgfront list                          show open ports and where they go
#   sudo wgfront status                        show the tunnel
#   sudo wgfront home-config [NAME]            print the config for a machine
#   sudo wgfront uninstall                     remove the tunnel, keys, machines and ports

WGDIR=${WGDIR:-/etc/wireguard}
BIN=${BIN:-/usr/local/sbin/wgfront}
FWUNIT=${FWUNIT:-/etc/systemd/system/wgfront-fw.service}
CONF=$WGDIR/wg0.conf
LIST=$WGDIR/ports.conf
HOSTS=$WGDIR/hosts.conf
DEFAULT_VPS_IP4=10.66.0.1
VPS_IP4=$DEFAULT_VPS_IP4
# an installed system keeps its chosen network in the tunnel config
if [ -r "$CONF" ]; then
    a=$(awk -F'[ =/]+' '$1 == "Address" {print $2; exit}' "$CONF")
    [ -n "$a" ] && VPS_IP4=$a
fi
set_net() { PREFIX=${VPS_IP4%.*}; NET=$PREFIX.0/24; }
set_net
WGPORT=51820

die() { echo "ERROR: $*" >&2; exit 1; }

nic() { ip -4 route show default | awk '{for (i = 1; i < NF; i++) if ($i == "dev") {print $(i+1); exit}}'; }

# SSH ports must never be forwarded home. Port 22 is always included.
ssh_ports() {
    { echo 22; sshd -T 2>/dev/null | awk '$1 == "port" {print $2}'; } | sort -un | paste -sd, -
}

# ---------- machines and firewall ----------
entries() { grep -Ev '^[[:space:]]*(#|$)' "$1"; }
host_ip() { awk -v n="$1" '$1 == n {print $2}' "$HOSTS" 2>/dev/null; }

load_peers() {
    entries "$HOSTS" | while read -r name ip key; do
        wg set wg0 peer "$key" allowed-ips "$ip/32"
    done
}

load_ports() {
    iptables -t nat -F WGDNAT
    iptables -F WGPORTS
    iptables -A WGPORTS -j DROP    # closed first, then open listed ports
    entries "$LIST" | while read -r proto port name; do
        ip=$(host_ip "$name")
        [ -n "$ip" ] || continue
        iptables -t nat -A WGDNAT -p "$proto" --dport "$port" -j DNAT --to-destination "$ip"
        iptables -I WGPORTS -d "$ip" -p "$proto" --dport "$port" -j ACCEPT
    done
}

rules() {    # $1 = -I or -D, $2 = -A or -D
    iptables $1 INPUT -p udp --dport $WGPORT -j ACCEPT
    iptables $1 FORWARD -i wg0 -o "$NIC" -j ACCEPT
    iptables $1 FORWARD -i "$NIC" -o wg0 -j WGPORTS
    iptables $1 FORWARD -i "$NIC" -o wg0 -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
    iptables -t nat $2 POSTROUTING -s $NET -o "$NIC" -j MASQUERADE
    iptables -t nat $2 PREROUTING -i "$NIC" -j WGDNAT
}

# firewalld keeps its own filter: let the tunnel's UDP port through it (does nothing without firewalld)
fwd_port() {    # $1 = add or remove
    command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1 || return 0
    firewall-cmd -q --permanent "--$1-port=$WGPORT/udp" 2>/dev/null
    firewall-cmd -q "--$1-port=$WGPORT/udp" 2>/dev/null
    return 0
}

firewall() {
    NIC=$(nic); [ -n "$NIC" ] || die "no default network card found"
    case "$1" in
        up)
            fwd_port add
            sysctl -qw net.ipv4.ip_forward=1
            iptables -N WGPORTS 2>/dev/null
            iptables -t nat -N WGDNAT 2>/dev/null
            load_peers
            load_ports
            rules -I -A
            ;;
        down)
            rules -D -D
            iptables -F WGPORTS
            iptables -X WGPORTS
            iptables -t nat -F WGDNAT
            iptables -t nat -X WGDNAT
            ;;
    esac
}

running() { iptables -nL WGPORTS >/dev/null 2>&1; }

valid_key() { echo "$1" | grep -Eq '^[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=$'; }

# prints why a name cannot be used; prints nothing if it can
name_problem() {
    case "$1" in
        tcp|udp|both) echo "'$1' is reserved for port commands"; return ;;
    esac
    echo "$1" | grep -Eq '^[A-Za-z0-9_-]+$' || { echo "use letters, digits, - and _ only"; return; }
    [ -z "$(host_ip "$1")" ] || echo "a machine named $1 already exists"
}

# prompts go to the screen (stderr) so the answer alone can be captured
ask() { printf '%s' "$1" >&2; read -r answer || die "cancelled"; printf '%s' "$answer" | tr -d '\r'; }

ask_name() {    # $1 = name from the command line, if any; $2 = prompt (optional)
    name=$1; prompt=${2:-Name for this machine: }
    while :; do
        if [ -z "$name" ]; then name=$(ask "$prompt") || exit 1; fi
        why=$(name_problem "$name")
        [ -z "$why" ] && break
        echo "$why" >&2; name=
    done
    echo "$name"
}

ask_key() {    # $1 = name, $2 = key from the command line, if any
    key=$2
    while :; do
        if [ -z "$key" ]; then key=$(ask "Paste the PUBLIC key of $1: ") || exit 1; fi
        if ! valid_key "$key"; then echo "That is not a WireGuard key (44 characters ending in =)." >&2
        elif ! awk -v k="$key" '$3 == k {f = 1} END {exit f}' "$HOSTS" 2>/dev/null && [ -f "$HOSTS" ]; then
            echo "That key is already in use: each machine needs its own." >&2
        else break
        fi
        key=
    done
    echo "$key"
}

valid_ip() { echo "$1" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' && [ -z "$(echo "$1" | tr . '\n' | awk '$1 > 255')" ]; }
valid_private() { case "$1" in 10.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*) return 0 ;; esac; return 1; }

# prints why a VPN network cannot be used; prints nothing if it can
net_problem() {    # $1 = the VPS's tunnel address
    valid_ip "$1" || { echo "that is not an IPv4 address"; return; }
    valid_private "$1" || { echo "use a private range (10.x.x.x, 172.16 to 172.31.x.x or 192.168.x.x)"; return; }
    [ "${1##*.}" = 1 ] || { echo "it must end in .1 (the VPS is always .1; machines get .2 and up)"; return; }
    dg=$(ip -4 route show default 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "via") {print $(i+1); exit}}')
    if [ -n "$dg" ]; then
        r=$(ip -4 route get "${1%.*}.2" 2>/dev/null | head -n 1)
        case "$r" in ""|*" via $dg "*) ;; *) echo "this machine already uses that network"; return ;; esac
    fi
}

ask_network() {    # $1 = address from the command line (optional), $2 = default
    a=$1
    while :; do
        if [ -z "$a" ]; then
            a=$(ask "VPN network: the VPS's own tunnel address [$2] (machines get .2, .3 ...). Enter keeps it: ") || exit 1
            [ -n "$a" ] || a=$2
        fi
        a=${a%/24}
        why=$(net_problem "$a")
        [ -z "$why" ] && break
        echo "That will not work: $why." >&2; a=
    done
    echo "$a"
}

pick_machine() {
    if [ "$(entries "$HOSTS" | wc -l)" -eq 1 ]; then entries "$HOSTS" | awk '{print $1}'; return; fi
    echo "Machines:" >&2
    entries "$HOSTS" | awk '{print "  " $1}' >&2
    while :; do
        m=$(ask 'Which machine? ') || exit 1
        [ -n "$m" ] && [ -n "$(host_ip "$m")" ] && break
        echo "No machine with that name." >&2
    done
    echo "$m"
}

save_machine() {    # $1 = name, $2 = public key
    n=2
    while awk -v ip="$PREFIX.$n" '$2 == ip {f = 1} END {exit !f}' "$HOSTS"; do n=$((n+1)); done
    [ "$n" -le 254 ] || die "no free addresses"
    echo "$1 $PREFIX.$n $2" >> "$HOSTS"
    if running; then wg set wg0 peer "$2" allowed-ips "$PREFIX.$n/32"; fi
    echo "Added $1 at $PREFIX.$n"
}

add_machine() {    # $1 = name (optional), $2 = key (optional)
    [ -f "$HOSTS" ] || die "not installed yet"
    name=$(ask_name "$1") || exit 1
    key=$(ask_key "$name" "$2") || exit 1
    save_machine "$name" "$key"
    home_config "$name"
}

remove_machine() {
    [ -n "$1" ] || die "say what to remove: a machine name, or a protocol and port"
    [ -n "$(host_ip "$1")" ] || die "no machine named $1"
    yn=$(ask "Remove $1 and its ports? [y/N] ") || exit 1
    case "$yn" in y|Y|yes) ;; *) echo "Nothing removed."; return ;; esac
    key=$(awk -v n="$1" '$1 == n {print $3}' "$HOSTS")
    awk -v n="$1" '$1 != n' "$HOSTS" > "$HOSTS.new" && mv "$HOSTS.new" "$HOSTS"
    awk -v n="$1" '$3 != n' "$LIST" > "$LIST.new" && mv "$LIST.new" "$LIST"
    if running; then wg set wg0 peer "$key" remove; load_ports; fi
    echo "Removed $1 and its ports."
}

tunnel_cmd() {    # $1 = start, stop or restart
    case "$1" in
        start)   systemctl start wg-quick@wg0 && systemctl start wgfront-fw || die "could not start: journalctl -u wg-quick@wg0 -u wgfront-fw"
                 echo "Started." ;;
        stop)    systemctl stop wgfront-fw; systemctl stop wg-quick@wg0
                 echo "Stopped. Ports are closed and machines are cut off until 'start' (or the next boot)." ;;
        restart) systemctl restart wg-quick@wg0 && systemctl start wgfront-fw || die "could not restart: journalctl -u wg-quick@wg0 -u wgfront-fw"
                 echo "Restarted." ;;
    esac
}

network_cmd() {    # $1 = new tunnel address for the VPS (optional)
    [ -f "$HOSTS" ] || die "not installed yet"
    cur=$VPS_IP4
    new=$(ask_network "$1" "$cur") || exit 1
    [ "$new" != "$cur" ] || { echo "The VPN network is already $cur ($NET)."; return; }
    echo "This moves every machine to the new network. Each home machine then needs its new address." >&2
    yn=$(ask "Change the VPN network from $cur to $new? [y/N] ") || exit 1
    case "$yn" in y|Y|yes) ;; *) echo "Nothing changed."; return ;; esac
    was=0; systemctl is-active --quiet wg-quick@wg0 && was=1
    if [ $was = 1 ]; then systemctl stop wgfront-fw; systemctl stop wg-quick@wg0; fi
    sed -i "s|^Address = .*|Address = $new/24|" "$CONF"
    newprefix=${new%.*}
    (
        umask 077
        awk -v np="$newprefix" '$1 ~ /^#/ || NF < 3 {print; next} {split($2, a, "."); $2 = np "." a[4]; print}' "$HOSTS" > "$HOSTS.new" && mv "$HOSTS.new" "$HOSTS"
    )
    VPS_IP4=$new; set_net
    if [ $was = 1 ]; then systemctl start wg-quick@wg0 && systemctl start wgfront-fw || die "changed, but could not start: journalctl -u wg-quick@wg0"; fi
    echo "The VPN network is now $new ($NET). New machine addresses:"
    entries "$HOSTS" | awk '{print "  " $1 "  " $2}'
    echo "Linux home machine: sudo wgfront-home address ADDRESS    Windows: change Address in the tunnel config."
}

rename_machine() {    # $1 = current name (optional), $2 = new name (optional)
    [ -f "$HOSTS" ] || die "not installed yet"
    old=$1
    if [ -z "$old" ]; then old=$(pick_machine) || exit 1
    else [ -n "$(host_ip "$old")" ] || die "no machine named $old"; fi
    new=$(ask_name "$2" "New name for $old: ") || exit 1
    (
        umask 077
        awk -v o="$old" -v n="$new" '$1 == o {$1 = n} {print}' "$HOSTS" > "$HOSTS.new" && mv "$HOSTS.new" "$HOSTS"
        awk -v o="$old" -v n="$new" '$1 !~ /^#/ && $3 == o {$3 = n} {print}' "$LIST" > "$LIST.new" && mv "$LIST.new" "$LIST"
    )
    echo "Renamed $old to $new. Its address, key and ports are unchanged."
}

address_machine() {    # $1 = machine name (optional), $2 = new address (optional)
    [ -f "$HOSTS" ] || die "not installed yet"
    name=$1
    if [ -z "$name" ]; then name=$(pick_machine) || exit 1
    else [ -n "$(host_ip "$name")" ] || die "no machine named $name"; fi
    cur=$(host_ip "$name")
    a=$2
    while :; do
        if [ -z "$a" ]; then
            a=$(ask "New address for $name [$cur] ($PREFIX.2 to $PREFIX.254, or just the last number). Enter keeps it: ") || exit 1
            [ -n "$a" ] || a=$cur
        fi
        case "$a" in *.*) ;; *[!0-9]*|"") ;; *) a=$PREFIX.$a ;; esac
        why=
        if ! valid_ip "$a"; then why="that is not an IPv4 address"
        elif [ "${a%.*}" != "$PREFIX" ]; then why="it must be on the VPN network ($NET); use 'wgfront network' to change the whole network"
        elif [ "${a##*.}" -lt 2 ] || [ "${a##*.}" -gt 254 ]; then why="use $PREFIX.2 to $PREFIX.254 (.1 is the VPS)"
        elif [ "$a" != "$cur" ] && awk -v ip="$a" '$2 == ip {f = 1} END {exit !f}' "$HOSTS"; then
            why="$(awk -v ip="$a" '$2 == ip {print $1}' "$HOSTS") already has it"
        fi
        [ -z "$why" ] && break
        echo "That will not work: $why." >&2; a=
    done
    [ "$a" != "$cur" ] || { echo "$name is already at $cur."; return; }
    key=$(awk -v n="$name" '$1 == n {print $3}' "$HOSTS")
    (
        umask 077
        awk -v n="$name" -v ip="$a" '$1 == n {$2 = ip} {print}' "$HOSTS" > "$HOSTS.new" && mv "$HOSTS.new" "$HOSTS"
    )
    if running; then wg set wg0 peer "$key" allowed-ips "$a/32"; load_ports; fi
    echo "$name is now at $a (was $cur). Its ports follow the new address."
    echo "Now change the machine itself to match.  Linux: sudo wgfront-home address $a    Windows: change Address in the tunnel config to $a/24."
}

# ---------- ports ----------
check_port() {    # $1 = protocol, $2 = port or range
    case "$1" in tcp|udp|both) ;; *) die "protocol must be tcp, udp or both" ;; esac
    echo "$2" | grep -Eq '^[0-9]{1,5}(:[0-9]{1,5})?$' || die "port must be a number you choose (PORT), or a range (PORT:PORT)"
    lo=${2%:*}; hi=${2#*:}
    [ "$lo" -ge 1 ] && [ "$hi" -le 65535 ] && [ "$lo" -le "$hi" ] || die "port out of range"
}

reload() {
    if running; then load_ports; echo "Applied."
    else echo "Saved. It applies when the tunnel starts."; fi
}

reserved() {    # $1 = tcp or udp, $2 = low, $3 = high
    if [ "$1" = tcp ]; then r=$(ssh_ports | tr , ' '); else r="68 $WGPORT"; fi
    for x in $r; do
        [ "$x" -ge "$2" ] && [ "$x" -le "$3" ] && die "$1 $x is needed by the VPS and cannot be forwarded"
    done
}

change_port() {    # $1 = add or remove, $2 = protocol, $3 = port, $4 = machine
    check_port "$2" "$3"
    [ -f "$LIST" ] || die "not installed yet"
    if [ "$2" = both ]; then protos="tcp udp"; else protos=$2; fi
    if [ "$1" = add ]; then
        name=$4
        if [ -z "$name" ]; then name=$(pick_machine) || exit 1; fi
        [ -n "$(host_ip "$name")" ] || die "no machine named $name"
        for p in $protos; do
            reserved "$p" "$lo" "$hi"
            clash=$(entries "$LIST" | awk -v p="$p" -v lo="$lo" -v hi="$hi" -v spec="$3" -v n="$name" '
                $1 == p { split($2, a, ":"); b = (a[2] == "") ? a[1] : a[2]
                    if (a[1]+0 <= hi+0 && b+0 >= lo+0 && !($2 == spec && $3 == n)) print $2 " -> " $3 }')
            [ -z "$clash" ] || die "$p $3 overlaps $clash. Remove that first, or use another port."
        done
    fi
    for p in $protos; do
        awk -v p="$p" -v s="$3" '!($1 == p && $2 == s)' "$LIST" > "$LIST.new" && mv "$LIST.new" "$LIST"
        [ "$1" = add ] && echo "$p $3 $name" >> "$LIST"
    done
    reload
}

# ---------- install ----------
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
    command -v wg >/dev/null 2>&1 && command -v iptables >/dev/null 2>&1 && return 0
    if command -v apt-get >/dev/null 2>&1; then
        # -o DPkg::Lock::Timeout waits up to 5 minutes if another updater holds the lock (often right after first boot)
        apt-get update
        ensure_apt_source wireguard iptables
        apt-get -o DPkg::Lock::Timeout=300 install -y wireguard iptables
    elif command -v dnf >/dev/null 2>&1; then
        dnf install -y wireguard-tools iptables
    elif command -v zypper >/dev/null 2>&1; then
        zypper --non-interactive install wireguard-tools iptables
    elif command -v pacman >/dev/null 2>&1; then
        pacman_sync wireguard-tools
        pacman -S --needed --noconfirm wireguard-tools iptables
    else
        die "unknown distro: install WireGuard and iptables, then run this again"
    fi
}

home_config() {
    name=$1
    if [ -z "$name" ]; then name=$(pick_machine) || exit 1; fi
    addr=$(host_ip "$name")
    [ -n "$addr" ] || die "no machine named $name"
    pub=$(cat "$WGDIR/public.key") || die "not installed yet"
    ip=$(curl -4 -s --max-time 5 https://ifconfig.me 2>/dev/null)
    cat <<CFG

---- Machine "$name" (keep its own PrivateKey line) ----
[Interface]
PrivateKey = (that machine's)
Address = $addr/24

[Peer]
PublicKey = $pub
Endpoint = ${ip:-YOUR_VPS_PUBLIC_IP}:$WGPORT
AllowedIPs = 0.0.0.0/0
PersistentKeepalive = 25
------------------------------------------------------
AllowedIPs = 0.0.0.0/0 sends all of that machine's internet traffic through the VPS, which hosting needs.
For a test or management tunnel that must not take over its traffic, use AllowedIPs = $NET instead
(forwarded ports will not work in that mode).
CFG
}

install_all() {    # $1 = name (optional), $2 = key (optional), $3 = VPN network (optional)
    [ -e "$CONF" ] && die "$CONF already exists. Run 'uninstall' first."
    rm -f "$HOSTS"    # a fresh install starts with no machines
    first=$(ask_name "$1") || exit 1
    key=$(ask_key "$first" "$2") || exit 1
    VPS_IP4=$(ask_network "$3" "$DEFAULT_VPS_IP4") || exit 1
    set_net

    if ! install_packages; then
        echo "Package install failed. Common causes:" >&2
        echo "  - 'Unable to locate package' or 'has no installation candidate': this machine has no working package source" >&2
        echo "    (typical after installing from a DVD/ISO without a network mirror). Check /etc/apt/sources.list and" >&2
        echo "    /etc/apt/sources.list.d/, enable the distro's mirror, run 'apt update', then run this again." >&2
        echo "  - 'Could not resolve host' or 'Temporary failure': the network or DNS is down (try: ping -c 2 8.8.8.8, ping -c 2 example.com)." >&2
        echo "  - a lock message: another update is still running. Wait a few minutes (or reboot) and run this again." >&2
        die "package install failed"
    fi
    [ -n "$(nic)" ] || die "no default network card found"

    umask 077
    mkdir -p "$WGDIR"
    [ -s "$WGDIR/private.key" ] || wg genkey > "$WGDIR/private.key" || die "key generation failed"
    wg pubkey < "$WGDIR/private.key" > "$WGDIR/public.key" || die "key generation failed"
    printf '# name address public-key\n' > "$HOSTS"
    printf '# protocol port machine\n' > "$LIST"
    save_machine "$first" "$key"

    cp "$0" "$BIN" && chmod 755 "$BIN" || die "could not install $BIN"

    cat > "$CONF" <<CFG
[Interface]
Address = $VPS_IP4/24
ListenPort = $WGPORT
PostUp = wg set %i private-key $WGDIR/private.key
CFG

    # The firewall rules run as their own service, not as a wg-quick hook: some systems
    # (Ubuntu 26.10) confine wg-quick so it may only run wg, ip, nft and sysctl.
    cat > "$FWUNIT" <<UNIT
[Unit]
Description=wgfront port forwards into the tunnel
After=wg-quick@wg0.service
BindsTo=wg-quick@wg0.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$BIN fw up
ExecStop=-$BIN fw down

[Install]
WantedBy=multi-user.target
UNIT
    systemctl daemon-reload
    systemctl enable --now wg-quick@wg0 || die "tunnel failed to start: journalctl -u wg-quick@wg0"
    systemctl enable --now wgfront-fw || die "firewall rules failed to start: journalctl -u wgfront-fw"
    echo
    echo "Installed. No ports are open yet. Open one with: sudo wgfront add tcp|udp|both PORT"
    echo "Also allow UDP $WGPORT and your ports in your provider's firewall, if it has one."
    home_config "$first"
}

uninstall_all() {
    systemctl disable --now wgfront-fw 2>/dev/null
    fwd_port remove
    systemctl disable --now wg-quick@wg0 2>/dev/null
    rm -f "$FWUNIT"
    systemctl daemon-reload 2>/dev/null
    rm -f "$CONF" "$LIST" "$HOSTS" "$WGDIR/private.key" "$WGDIR/public.key" "$BIN"
    grep -q 'added by wgfront' "$APTSRC" 2>/dev/null && rm -f "$APTSRC" && echo "Removed the Debian mirror entry that install added ($APTSRC)."
    echo "Removed the tunnel, keys, machines and ports. The WireGuard package is left installed."
}

[ "$(id -u)" = 0 ] || die "run with sudo"
case "$1" in
    install)     install_all "$2" "$3" "$4" ;;
    add)         case "$2" in tcp|udp|both) change_port add "$2" "$3" "$4" ;; *) add_machine "$2" "$3" ;; esac ;;
    remove)      case "$2" in tcp|udp|both) change_port remove "$2" "$3" ;; *) remove_machine "$2" ;; esac ;;
    rename)      rename_machine "$2" "$3" ;;
    address)     address_machine "$2" "$3" ;;
    start|stop|restart) tunnel_cmd "$1" ;;
    network)     network_cmd "$2" ;;
    hosts)       entries "$HOSTS" | awk '{print $1, $2}' ;;
    list)        entries "$LIST" || echo "No ports open." ;;
    status)      wg show ;;
    home-config) home_config "$2" ;;
    uninstall)   uninstall_all ;;
    fw)          firewall "$2" ;;
    *)           sed -n '2,18s/^# \{0,1\}//p' "$0"; exit 1 ;;
esac
