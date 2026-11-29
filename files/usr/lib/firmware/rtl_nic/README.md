# rtl8159-1.fw

PHY patch for the Realtek RTL8159 10GbE USB adapter (USB `0bda:815a`). The
in-kernel `r8152` driver (kernel 7.2 and later) requests `rtl_nic/rtl8159-1.fw`.
Upstream linux-firmware does not ship it yet. Without it the link flaps at 10G
and settles at 1G; with it the adapter links at 10G. The patch is loaded into
PHY RAM on every probe and nothing is flashed, so deleting the file reverts.

| Item | Value |
|---|---|
| File | `rtl8159-1.fw`, 17,496 bytes |
| SHA-256 | `b72e6aeaea41549e29e3ecf0e13195dce9df65271058163583164a2de5ae6856` |
| Version | `rtl8159-1 v2.22.1 2026/06/03`, PHY patch `code_ver 0x0022` |
| Packer | [measlesbagel/nix-rtl8159](https://github.com/measlesbagel/nix-rtl8159) `v2.22.1-1` (`a73584bcfb7c7da08eb9a80904f662ec7a8a00d0`) |
| Source | Realtek's GPL `r8152.c` v2.22.1 (`ram17[]`), vendored in that repository, SHA-256 `818f25a289300b21060b14ce61a222924c24f76309233fa779e48b77267ffb9a` |
| License | GPL-2.0 (derived from Realtek's GPL driver) |

Rebuild and check:

```bash
git clone https://github.com/measlesbagel/nix-rtl8159 && cd nix-rtl8159
git checkout a73584bcfb7c7da08eb9a80904f662ec7a8a00d0
python3 -I pack.py --driver-version 2.22.1 r8152.c rtl8159-1.fw
python3 -I verify.py --source r8152.c rtl8159-1.fw
sha256sum rtl8159-1.fw
```

`setup-fedora-workstation.sh` and `setup-arch-workstation.sh` install it to
`/usr/lib/firmware/rtl_nic/` (checking the SHA-256 first), rebuild the initramfs
when it changes, and remove it again once the distro ships its own
`rtl8159-1.fw.xz` or `.zst`. `build_archiso.sh` puts it in the netboot image.
To move to a new Realtek release, rebuild from the new nix-rtl8159 tag and
update this file, the README table and `RTL8159_FW_SHA256` in both scripts.
