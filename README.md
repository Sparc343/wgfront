# wgfront

Host public servers at home behind CGNAT. A small VPS holds the public IPv4 address and passes chosen ports to your home machine through a WireGuard tunnel.

```
player --> VPS public IP --> WireGuard tunnel --> home server
```

Players install nothing. Several home machines can share one VPS. Each has its own keys and tunnel address, and each port goes to one of them.

## Status

Tested on real systems:

| Part | Tested with |
|---|---|
| VPS script | Ubuntu 24.04 (cloud VPS); Debian 13 (virtual machine, including the Debian mirror offer); Ubuntu 26.04 LTS and 26.10 (virtual machines, Windows 7 client connected); Rocky Linux 9 (virtual machine with `firewalld` running: the script opened its own UDP port, and a port forwarded to a Windows laptop answered a phone on the LAN); Garuda Linux and Manjaro Linux, both Arch-based (live sessions, with a forwarded port reached from outside); openSUSE Leap and Tumbleweed (virtual machines, with a forwarded port reached from outside) |
| Home machine, Windows | Windows 7 SP1, WireGuard 0.5.3 |
| Home machine, Linux | Debian 10 (with the backports 5.10 kernel), Debian 13, Ubuntu 26.04 LTS, Ubuntu 26.10, Rocky Linux 9 (live session), Fedora 45 (KDE live session and Server), Garuda Linux and Manjaro Linux (Arch-based, live sessions), openSUSE Leap and Tumbleweed, RHEL 7.9 (no subscription, source-built module) |
| RHEL 7.9, completely offline | A fresh install from the current 7.9 DVD made with no network at all. The bundled `wireguard-tools` RPM and module source plus the DVD's own `gcc`, `make` and `kernel-devel` built and installed the module, and the tunnel connected once a network path existed |
| Debian 10, completely offline | A standard Debian 10 install with no build tools and no network at all. The bundled `wireguard-tools` and 5.10 kernel packages (collected with `make-depends.sh debian10`) were installed, the machine was rebooted onto the 5.10 kernel, and the tunnel connected once a network path existed |
| Choosing the VPN network at install | A Rocky 9 VPS on `10.33.0.x`, with a Windows tunnel to it connected beside a main setup on `10.66.0.x` |
| Home firewall: `firewalld` | `open` on Rocky 9, Fedora 45, openSUSE Leap and Tumbleweed with `firewalld` running; the port then answered from outside |
| Real outside connection | A forwarded port reached from a phone on both Wi-Fi and mobile data (the server logged the real visitor addresses), through the cloud VPS to a Linux home machine and a test web server; an online port checker also reported the port open |
| Several home machines on one VPS | Two machines, each rebooted on its own and the VPS rebooted; both reconnected |

Written but not tested on real systems:

| Part | Notes |
|---|---|
| VPS that runs `firewalld`, beyond its default setup | Tested on Rocky 9 with the default `firewalld` zone. Custom zones, and Fedora or openSUSE as a VPS with a forwarded port, are untested |
| Bundled ready-made RHEL 7 module | Built and loaded on a real RHEL 7.9 machine, but installing it through the script's bundled-module step is checked with stand-in commands only |
| Linux home machine on other distros | Alpine, Void and Gentoo paths exist but are untested |
| VPS on a system without systemd | Not supported: the VPS script needs systemd and one of `apt`, `dnf`/`yum`, `zypper` or `pacman` (so Alpine, Void and Gentoo cannot be a VPS) |
| `start`, `stop` and `restart`, and changing the network later | Checked with stand-in commands only: `wgfront network`, `wgfront address`, `wgfront-home address`, the VPN-only option, and start, stop and restart on both sides |
| Systems without systemd or OpenRC | The tunnel starts, but not at boot |

## What you need

- `wgfront.sh`
- A VPS with a public IPv4 address, reachable by SSH
- A home machine (Windows 7 SP1 or Linux)

Keep on a USB stick: `wgfront.sh`, this file, `wireguard-amd64-0.5.3.msi`, and the two Windows updates below.

---

## Part 1: Prepare the home machine

### Windows 7 (once per fresh install of Windows)

1. Check for the driver signature updates:
   ```bat
   wmic qfe get HotFixID | findstr "4490628 4474419"
   ```
2. Install any that are missing, in this order, then reboot:
   - KB4490628: https://www.catalog.update.microsoft.com/search.aspx?q=4490628
   - KB4474419: https://www.catalog.update.microsoft.com/search.aspx?q=kb4474419
3. Install WireGuard **0.5.3** (from download.wireguard.com, `windows-client` folder). Ignore update offers.
4. **Add Tunnel ▼ → Add empty tunnel**, name it `home`, copy the **Public key**, and **Save**.

### Linux

Use the helper script `wgfront-home.sh`. It installs WireGuard, makes the keys, asks for the values the VPS prints, writes the tunnel config, and starts it at boot:

```bash
sudo sh wgfront-home.sh install
```

When it shows this machine's public key, run `sudo wgfront add` on the VPS, paste that key, then enter what the VPS prints (its public key, its IP, and this machine's address). Afterwards, skip Part 3 for this machine.

It also asks whether to send **all** of this machine's internet traffic through the VPS. Answer yes (the default) for any machine that hosts a server. Answer `n` only for a test tunnel that must stay out of the way: it then routes just the VPN network, and forwarded ports will not work from that machine.

Open a port in the home firewall for each server (works with ufw and firewalld):

```bash
sudo wgfront-home open tcp|udp|both PORT
sudo wgfront-home close tcp|udp|both PORT
```

Other commands: `status`, `pubkey`, `start` (also after fixing a problem), `stop` (stops it now; it returns at boot), `restart`, `address [ADDRESS]` (change this machine's VPN address), `uninstall`. You can paste the VPS lines as printed (`PublicKey = ...`, `Endpoint = ...`); the script strips the label.

Supported without changes: anything based on Debian, Ubuntu, Fedora/RHEL, openSUSE or Arch (Mint, Pop!_OS, Manjaro and so on). It also tries Alpine, Void and Gentoo. Boot-time start works with systemd and OpenRC; on other init systems the tunnel comes up now and you must add `wg-quick up wgfront` to your startup yourself. The VPS side is narrower: it needs systemd and one of `apt`, `dnf`/`yum`, `zypper` or `pacman`, so Alpine, Void and Gentoo work as home machines only. Immutable distros (Silverblue, SteamOS, NixOS) are not supported. Very old releases may lack WireGuard in their package sources.

**Debian with no package source.** A Debian 11+ machine installed from a DVD or ISO without a network mirror has nothing for `apt` to download from, and the install stops with "Unable to locate package". Both scripts notice this and **ask** whether to add the standard Debian mirror (`deb.debian.org`). If you agree, it is written to a separate file, `/etc/apt/sources.list.d/wgfront.list`; your own sources are never edited, and `uninstall` removes only that file. If you decline, the install stops with instructions.

**Old releases and the `depends` folder.** Debian 10 and RHEL/CentOS/Oracle Linux 7 cannot run WireGuard out of the box, so their extra steps live in a `depends` folder that sits next to `wgfront-home.sh` (one subfolder per platform; see `depends/README.md`). On a modern distro that folder is never used, so the single script still works on its own. On an old release, **copy the whole wgfront folder**, not just the script; without the folder the script stops with a clear message. Bundled files are used only if they match `SHA256SUMS`, so the install no longer depends on old download sites still being up. `sh depends/make-depends.sh` refreshes them.

**Debian 10 (buster):** its 4.19 kernel has no WireGuard, and the release is archived. The script installs `wireguard-tools` and offers to install the 5.10 kernel from Debian's archived `buster-backports` (WireGuard is built in). Answer `y`, **reboot**, then run `install` again. Both come from the packages collected in `depends/debian10/` if you have run `sudo sh depends/make-depends.sh debian10` on a Debian 10 machine (no network needed afterwards, see `depends/README.md`); otherwise they are downloaded from `archive.debian.org` through a private apt source list, so the machine's own apt sources are neither used nor changed. Tested on a real Debian 10 machine, fully offline (see Status).

**RHEL / CentOS / Oracle Linux 7 (7.9):** the 3.10 kernel has no WireGuard, and the release is end of life. The script installs the bundled `wireguard-tools` package, then offers to **build the module from the bundled official source** (`wireguard-linux-compat`). The build needs `gcc`, `make` and the `kernel-devel` that matches the running kernel; these come from your own RHEL/CentOS installation DVD or ISO (insert it, or set `EL7_MEDIA=/path` or `EL7_ISO=/path/to.iso`), so **no network and no RHEL subscription are needed**. Only if the media does not have them does it fall back to the CentOS 7.9 archive on the internet (`vault.centos.org`, which shares RHEL 7.9's kernel). Every step uses only its own repo, so a broken or missing system repo does not matter. A source-built module is **not rebuilt when the kernel is updated**: keep the kernel it was built for. Overrides: `EPEL7_BASE`, `VAULT7_BASE`, `COMPAT_TARBALL=/path/to/source`. During the build, a line `Can't read private key` is normal: it only means the module is left unsigned (this matters only with Secure Boot). A ready-made module for kernel `3.10.0-1160.el7.x86_64` (the kernel RHEL 7.9 installs from its own media) is bundled and tried first, so on that kernel nothing needs building; if it will not load, the script builds from source. Modules for other kernels can be added to `depends/el7/modules/<kernel>/`. Tested on RHEL 7.9 (kernel 3.10.0-1160) with no subscription: the tools came from EPEL 7's archive and the module was built from source. ELRepo is no longer used, since it no longer carries `kmod-wireguard` for RHEL 7.

---

## Part 2: Install on the VPS

Get the script onto the VPS (upload it, or run `nano wgfront.sh`, paste, then Ctrl+O, Enter, Ctrl+X).

```bash
sudo sh wgfront.sh install
```

It asks for a **name** for your first machine, that machine's **public key**, and the **VPN network**. The network is the VPS's own tunnel address; machines get `.2`, `.3` and so on after it. Press Enter to keep the default, `10.66.0.1`. Choose another (for example `10.77.0.1`) only if you need a second, separate setup, such as a test VPS next to your main one. It must be a private address ending in `.1`, and the script refuses a network this machine already uses. The script:

- installs WireGuard and iptables
- makes the VPS keys
- writes the tunnel config and firewall rules
- copies itself to `/usr/local/sbin/wgfront`
- starts the tunnel now and at every boot
- prints the settings for your home machine

If you saved the script on Windows and see errors about `\r`, run `sed -i 's/\r$//' wgfront.sh` and try again.

It refuses to install over an existing `/etc/wireguard/wg0.conf`. Run `uninstall` first.

### Provider firewall

The script cannot change your provider's web console. Either:

- **One-time:** allow all TCP and UDP to this VPS only, and let `wgfront` be the gate, or
- **Strict:** allow TCP 22, UDP 51820, and each port you open.

---

## Part 3: Finish the home machine

Use the values the script printed. See them again with `sudo wgfront home-config`. The examples call the tunnel `home`; use any name you like.

```ini
[Interface]
PrivateKey = (keep your own)
Address = 10.66.0.2/24

[Peer]
PublicKey = (the VPS public key)
Endpoint = VPS_PUBLIC_IP:51820
AllowedIPs = 0.0.0.0/0
PersistentKeepalive = 25
```

**Windows:** Edit `home`, add these, untick **Block untunneled traffic** if shown, Save, **Activate**.

**Linux:** save as `/etc/wireguard/home.conf`, replacing the `PrivateKey` line with:
```ini
PostUp = wg set %i private-key /etc/wireguard/private.key
```
then `sudo systemctl enable --now wg-quick@home`.

---

## Part 4: Everyday use

All commands run on the VPS with `sudo`.

`PORT` stands for the port number your server uses; type your own number there.

| Task | Command |
|---|---|
| Add a machine | `sudo wgfront add` |
| Remove a machine | `sudo wgfront remove HOME2` |
| Rename a machine | `sudo wgfront rename HOME2 HOME3` (or just `sudo wgfront rename`; it asks). Its address, key and ports stay the same, and the home machine needs no change |
| Open a TCP port | `sudo wgfront add tcp PORT home` |
| Open a UDP port | `sudo wgfront add udp PORT home` |
| Open TCP and UDP | `sudo wgfront add both PORT home` |
| Open a range | `sudo wgfront add tcp PORT:PORT HOME2` |
| Close a port | `sudo wgfront remove tcp PORT` |
| List ports and targets | `sudo wgfront list` |
| List machines | `sudo wgfront hosts` |
| Tunnel status | `sudo wgfront status` |
| Start, stop or restart the tunnel | `sudo wgfront start`, `stop` or `restart`. `stop` closes every port and cuts every machine off until `start` or the next boot |
| Change one machine's VPN address | `sudo wgfront address HOME2 10.66.0.20` (or just `sudo wgfront address`; it asks, and the last number alone is accepted). It must be free and on the VPN network. Its ports move with it and the tunnel is updated live. Then set the same address on the machine: Linux `sudo wgfront-home address ADDRESS`, Windows edit `Address` in the tunnel |
| Change the VPN network | `sudo wgfront network 10.77.0.1` (or just `sudo wgfront network`; it asks). Every machine is renumbered, so each home machine needs its new address (below) |

If you leave the machine off `add`, the only machine is used, or you are asked which one.

Changes apply immediately. Removing a port blocks new connections; existing ones may continue. Remove a range exactly as you added it.

### Adding another machine

1. On the new machine, follow Part 1 to make its **own** keys. Never copy another machine's tunnel.
2. On the VPS: `sudo wgfront add` (asks for a name and the public key), or `sudo wgfront add HOME2` (asks only for the key).
3. Enter the settings it prints on the new machine (Part 3).
4. Send it a port: `sudo wgfront add udp PORT HOME2`

To retire a machine: `sudo wgfront remove HOME2` (asks first; its ports are removed too).

Names use letters, digits, `-` and `_`, are case-sensitive, and cannot be `tcp`, `udp` or `both`.

### Changing the VPN network, and running a test setup beside your main one

`sudo wgfront network` moves every machine to a new network and keeps names, keys and ports. Afterwards, give each home machine its new address: on Linux `sudo wgfront-home address ADDRESS`, on Windows edit `Address` in the tunnel. The VPS prints the new addresses.

To change just one machine's address, use `sudo wgfront address NAME ADDRESS` on the VPS, then set the same address on that machine (`sudo wgfront-home address ADDRESS` on Linux, `Address` in the tunnel on Windows). The two sides must match, or that machine's tunnel and forwarded ports stop working until they do.

To try a second VPS while your main setup keeps running, install the test VPS with a different network (for example `10.77.0.1`) and add the home machine to it as usual. A machine can hold both tunnels at once only if the test tunnel does not also claim all traffic: set that tunnel's `AllowedIPs` to the test network (for example `10.77.0.0/24`) instead of `0.0.0.0/0`. The VPS prints that value under each machine's config. Only one tunnel at a time can carry all of a machine's traffic, and a test tunnel in VPN-only mode cannot host forwarded ports. On Windows each tunnel has its own name, so two can be active together. A Linux home machine holds one `wgfront` tunnel.

### One port, one machine

There is one public IP, so two machines cannot both receive the same port. Give each server its own port number and start each server on its own port; players connect to `VPS_IP:PORT`.

Each new server also needs a **home firewall** rule. On Windows, as administrator:

```bat
netsh advfirewall firewall add rule name="MyServer TCP PORT" dir=in action=allow protocol=TCP localport=PORT
```

### Never forwarded

SSH (TCP 22 and your configured SSH port), UDP 68, and UDP 51820.

### Do not open on a Windows home machine

TCP 135, 139, 445, 3389 and UDP 137, 138 (file sharing and remote desktop). A wide range can include them, so keep ranges narrow.

---

## Part 5: Testing

1. `sudo wgfront status` shows a recent **latest handshake**.
2. A "what is my IP" site at home shows the VPS address.
3. Someone **outside your network** connects to the VPS IP and port.
4. After `sudo reboot` on the VPS, steps 1 to 3 still pass.

## Troubleshooting

| Symptom | Check |
|---|---|
| No handshake | Keys, `Endpoint`, UDP 51820 in the provider firewall |
| Handshake but port unreachable | `wgfront list`, provider firewall, home firewall, server running |
| Tunnel will not start | `sudo journalctl -u wg-quick@wg0 -n 30` |
| Windows: unsigned driver or "hardware errors" | The two updates in Part 1 |

---

## Maintenance

**Update the script** (coming from the single-machine version: uninstall and install again instead; otherwise stop first, so old rules are removed by the old version):

```bash
sudo systemctl stop wg-quick@wg0
sudo install -m 755 wgfront.sh /usr/local/sbin/wgfront
sudo systemctl start wg-quick@wg0
```

**Uninstall:**

```bash
sudo wgfront uninstall
```

This removes the tunnel, keys, machine list, port list and `wgfront`. The WireGuard package stays. A reinstall makes **new VPS keys**, so update `PublicKey` at home.

**Move to a new VPS:** repeat Part 2, then add your other machines and ports again, and change `PublicKey` and `Endpoint` on every machine.

## Limits

- Each public port goes to one home machine.
- Home servers see each player's real address, so IP-based bans and logs work. The one exception is a machine that is itself using the tunnel (such as your own home machines) connecting to the VPS address: that traffic leaves through the VPS and shows up as the VPS address.
- All machines share the VPS's speed limit.
- IPv4 only. IPv6 at home does not use the tunnel.
- While active, all home IPv4 internet traffic goes through the VPS.
- Windows 7 gets no regular security fixes. Open only what you need.
