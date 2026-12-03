# Realtek USB Ethernet firmware: rtl8157-1.fw, rtl8159-1.fw, rtl8159-2.fw

PHY patches for Realtek's 5GbE and 10GbE USB adapters. The in-kernel `r8152`
driver (kernel 7.2 and later) requests `rtl_nic/rtl8157-1.fw` and
`rtl_nic/rtl8159-1.fw`. Realtek's pending QFN68/QFN100 split of the RTL8159
(net-next, "r8152: refactor and extend RTL8157/8159 support") also requests
`rtl8159-2.fw` for the QFN100 package. Upstream linux-firmware ships none of
the three; its `rtl_nic/` has every other file `r8152` asks for (`rtl8153a-2`
through `rtl8156b-2`).

A patch is loaded into PHY RAM on every probe and nothing is flashed, so
deleting a file reverts. Without `rtl8159-1.fw` an RTL8159 flaps at 10G and
settles at 1G; with it the adapter links at 10G.

| File | Chip (USB ID) | Source array | PHY patch | Bytes | SHA-256 |
|---|---|---|---|---|---|
| `rtl8157-1.fw` | RTL8157 5GbE (`0bda:8157`) | `ram16[]` | `0x0014` | 10,008 | `9aa2b3faf0d1f34c54e7c6fdb0400df74728b3bb3cff0a09182a7c9eb1ae509e` |
| `rtl8159-1.fw` | RTL8159 10GbE (`0bda:815a`), QFN68 | `ram17[]` | `0x0022` | 17,496 | `b72e6aeaea41549e29e3ecf0e13195dce9df65271058163583164a2de5ae6856` |
| `rtl8159-2.fw` | RTL8159 10GbE (`0bda:815a`), QFN100 | `ram17[]` | `0x0022` | 17,496 | `3526d9571ffb1b4e9ce9d0c4296ed473ba21ecc56956d56c03af83056634a691` |

- **Source:** Realtek's GPL out-of-tree `r8152.c` v2.22.1 (2026/06/03), SHA-256
  `818f25a289300b21060b14ce61a222924c24f76309233fa779e48b77267ffb9a`, as vendored in
  [measlesbagel/nix-rtl8159](https://github.com/measlesbagel/nix-rtl8159) at
  `a73584bcfb7c7da08eb9a80904f662ec7a8a00d0`. `rtl_ram_code_speed_up()` loads `ram16[]` on
  the RTL8157 and `ram17[]` on both RTL8159 packages (`RTL_VER_17_QFN68 ||
  RTL_VER_17_QFN100`), so `rtl8159-2.fw` carries the same patch as `rtl8159-1.fw`
  under its own version string.
- **Packer:** `pack.py` in this directory. It writes the layout the kernel loads (`struct
  fw_header` and one `RTL_FW_PHY_SPEED_UP` block, register `0x9a00`). Its
  `rtl8159-1.fw` is byte-identical to the file first published by nix-rtl8159's own
  packer, the one tested on hardware.
- **Version strings:** `rtl8157-1 v2.22.1 2026/06/03` and so on; `ethtool -i <iface>`
  shows it as `firmware-version`.
- **License:** GPL-2.0 (derived from Realtek's GPL driver).

Rebuild and check:

```bash
curl -fLO https://raw.githubusercontent.com/measlesbagel/nix-rtl8159/a73584bcfb7c7da08eb9a80904f662ec7a8a00d0/r8152.c
echo '818f25a289300b21060b14ce61a222924c24f76309233fa779e48b77267ffb9a  r8152.c' | sha256sum -c
python3 -I pack.py build r8152.c out --driver-version 2.22.1
python3 -I pack.py check out/*.fw --source r8152.c
sha256sum out/*.fw    # must match the table
```

`check` validates a file the way `rtl8152_check_firmware()` does and, with `--source`,
compares its patch with the array re-read from `r8152.c` by a separate parser.

`setup-fedora-workstation.sh` and `setup-arch-workstation.sh` install all three to
`/usr/lib/firmware/rtl_nic/` (checking each SHA-256 first), rebuild the initramfs when
one changes, and remove each again once the distro ships its own `.xz` or `.zst` of
that file. `build_archiso.sh` puts them in the netboot image and its initramfs. To move
to a new Realtek release, rebuild from its `r8152.c` and update this table and the
pinned list (`RTL_USB_FW`) in both scripts and `build_archiso.sh`.
