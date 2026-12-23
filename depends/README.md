# depends

Extra files and steps that only **old systems** need. `wgfront-home.sh` looks here, one folder per platform,
and runs that folder's `setup.sh`. On a modern distro this folder is never touched, so the main script can also
be copied and used on its own.

| Folder | For | What is bundled |
|---|---|---|
| `el7/` | RHEL, CentOS, Oracle Linux 7 (kernel 3.10) | the `wireguard-tools` RPM, the `wireguard-linux-compat` module source, and a ready-made module for kernel `3.10.0-1160.el7.x86_64` |
| `debian10/` | Debian 10 (kernel 4.19) | nothing until you run `make-depends.sh debian10` on a Debian 10 machine: it then collects the 5.10 kernel, `wireguard-tools` and what they need (see below) |

Old releases (Debian 10, RHEL/CentOS 7) **need this folder**: copy the whole wgfront folder, not just the script.

## How files are chosen

For each thing it needs, a platform script tries, in order:

1. a file in this folder, **only if it is listed in `SHA256SUMS` and matches**;
2. on el7, the installation DVD/ISO (see below);
3. the internet (archived repositories), as a last resort.

`SHA256SUMS` protects against damaged or swapped files. It cannot prove who made a file, so keep this folder
as private as you would keep the scripts.

## el7: building the module with no network

The module is built from the bundled source. `gcc`, `make` and the matching `kernel-devel` are taken from the
machine's own **RHEL/CentOS installation media**, which is not redistributed here:

- insert or attach the DVD (the script mounts it read-only and unmounts it afterwards), or
- mount it yourself anywhere, or point to it: `EL7_MEDIA=/path/to/mounted/dvd` or `EL7_ISO=/path/to/file.iso`.

`kernel-devel` must match the running kernel exactly (`uname -r`). The install media carries the version that
shipped with it (for RHEL 7.9: `3.10.0-1160.el7`). After a kernel update, the media no longer matches; the script
then tries the CentOS 7.9 archive on the internet instead.

The module is **not rebuilt when the kernel is updated**. Keep the kernel the module was built for.

### The ready-made module

`el7/modules/3.10.0-1160.el7.x86_64/wireguard.ko` is a module built from the bundled source on RHEL 7.9
(kernel 3.10.0-1160.el7, WireGuard 1.0.20220627). It is tried **first**, and only when the running kernel string
matches the folder name and the module's own build tag agrees. If it will not load, it is removed again and the
script builds from source instead. It is unsigned, like a module built on the machine (this matters only with
Secure Boot). The file is unstripped (about 10 MB) so it is exactly the file that was tested.

To add one for another kernel, build the module on a machine running it, copy
`/lib/modules/<uname -r>/extra/wireguard.ko` to `el7/modules/<uname -r>/wireguard.ko`, then run
`sh depends/make-depends.sh sums`.

## debian10: collecting the packages

The 5.10 kernel is large (tens of MB), so it is **not shipped** in the download. You collect it once, on a
Debian 10 machine with internet access, while Debian's archive still has it:

```
sudo sh depends/make-depends.sh debian10
```

This asks Debian's archive (`archive.debian.org`, through a private source list, so a dead or leftover line in the machine's own `sources.list` cannot break it and nothing is written to `/etc/apt`) what installing the 5.10 kernel and `wireguard-tools` would fetch on that machine, downloads exactly
those packages into `debian10/files/`, builds a package index there (`Packages`), and rewrites `SHA256SUMS`.
Use a **fresh** Debian 10 install if you can: anything already installed on the collecting machine is not collected.
Afterwards copy the whole wgfront folder to the machines that need it. On those machines the install uses the
folder as a small local apt repository: no network is needed, apt never downgrades anything, and the system's own
package lists are left alone. The bundle is for the CPU type of the collecting machine (for example amd64); other
types fall back to the internet.

## Refreshing the bundle

`make-depends.sh` lives in this folder. Run it from the wgfront folder (or from inside `depends`).

`sh depends/make-depends.sh el7` (on a connected machine) re-downloads the el7 files and checks them against known
checksums; `sh depends/make-depends.sh sums` rewrites `SHA256SUMS` after you add or remove files.

Overrides, if a source moves: `EPEL7_BASE`, `VAULT7_BASE`, `COMPAT_TARBALL=/path/to/source`, `COMPAT_VER`.
