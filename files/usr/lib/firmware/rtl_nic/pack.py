#!/usr/bin/env python3
"""Pack the RTL8157/RTL8159 PHY patches from Realtek's r8152.c into rtl_nic/*.fw.

The in-kernel r8152 driver requests rtl_nic/rtl8157-1.fw and
rtl_nic/rtl8159-1.fw, and Realtek's pending QFN68/QFN100 split adds
rtl8159-2.fw. linux-firmware ships none of them. This builds them from the
PHY patch arrays in Realtek's GPL out-of-tree r8152.c, in the layout the
kernel loads (struct fw_header, struct fw_phy_speed_up and enum rtl_fw_type
in drivers/net/usb/r8152.c):

  checksum[32]  SHA-256 of the rest of the file
  version[32]   NUL-terminated; ethtool -i shows it as firmware-version
  RTL_FW_PHY_SPEED_UP block: type, length, fw_offset, code version,
      fw_reg 0x9a00, reserved, info[32], the patch, padded to 8 bytes
  RTL_FW_END block

  pack.py build r8152.c OUTDIR [--driver-version 2.22.1]
  pack.py check FILE... [--source r8152.c]

check validates a file the way rtl8152_check_firmware() and
rtl8152_is_fw_phy_speed_up_ok() do and, with --source, compares the patch
with the array re-read from r8152.c by a separate line-wise parser.
"""

import argparse
import hashlib
import os
import re
import struct
import sys

RTL_FW_END = 0
RTL_FW_PHY_SPEED_UP = 13
FW_REG = 0x9A00  # the only register the kernel accepts for a speed-up block
FIELD = 32  # version and info: fixed, NUL-terminated
HEADER = 32 + FIELD  # checksum + version
SPEED_UP = 16  # sizeof(struct fw_phy_speed_up) without info
FW_OFFSET = SPEED_UP + FIELD

# Output file -> the array rtl_ram_code_speed_up() in Realtek's r8152.c loads
# for that chip. Realtek loads ram17 on both RTL8159 packages
# (RTL_VER_17_QFN68 and RTL_VER_17_QFN100), so rtl8159-2.fw carries the same
# patch as rtl8159-1.fw.
TARGETS = {"rtl8157-1": "ram16", "rtl8159-1": "ram17", "rtl8159-2": "ram17"}

DRIVER_VERSION = re.compile(
    r'#define DRIVER_VERSION "v([0-9.]+)"DRIVER_SUFFIX" \((\d{4})/(\d{2})/(\d{2})\)"'
)
BYTE = re.compile(r"0x[0-9a-fA-F]{2}")
COMMENT = re.compile(r"/\*.*?\*/|//[^\n]*", re.S)


def fail(msg):
    sys.exit(f"pack.py: {msg}")


def extract(src, array):
    """The bytes of `static u8 <array>[]` and the code_ver set right after it."""
    found = re.findall(
        r"static u8 %s\[\] = \{([^}]*)\};\s*code_ver = (0x[0-9a-fA-F]{4});" % array, src
    )
    if len(found) != 1:
        fail(f"expected one {array} array followed by code_ver, found {len(found)}")
    body, code_ver = found[0]
    tokens = [t.strip() for t in COMMENT.sub("", body).split(",") if t.strip()]
    bad = [t for t in tokens if not BYTE.fullmatch(t)]
    if bad:
        fail(f"{array} holds non-byte tokens: {bad[:5]}")
    ram = bytes(int(t, 16) for t in tokens)
    # The kernel streams the patch in 32-bit words; Realtek ends it with ff ff ff ff.
    if len(ram) % 4 or not ram.endswith(b"\xff" * 4):
        fail(f"{array} is not a whole number of words ending in ff ff ff ff")
    return ram, int(code_ver, 16)


def field(name, text):
    raw = text.encode("ascii")
    if len(raw) >= FIELD:
        fail(f"{name} {text!r} is longer than {FIELD - 1} characters")
    return raw.ljust(FIELD, b"\0")


def pack(ram, code_ver, version, info):
    block = struct.pack(
        "<IIHHHH", RTL_FW_PHY_SPEED_UP, FW_OFFSET + len(ram), FW_OFFSET, code_ver, FW_REG, 0
    )
    block += field("info", info) + ram
    block += b"\0" * (-len(block) % 8)
    body = field("version", version) + block + struct.pack("<II", RTL_FW_END, 8)
    return hashlib.sha256(body).digest() + body


def check(fw):
    """(code version, patch) of a file the kernel would accept, else fail."""
    if len(fw) < HEADER:
        fail("file too small")
    if hashlib.sha256(fw[32:]).digest() != fw[:32]:
        fail("checksum mismatch")
    if b"\0" not in fw[32:HEADER]:
        fail("header version is not NUL-terminated")
    speed_up = None
    i = HEADER
    while True:
        if i + 8 > len(fw):
            fail(f"no END block before offset {i}")
        kind, length = struct.unpack_from("<II", fw, i)
        if kind == RTL_FW_END:
            if length != 8:
                fail(f"END block length {length}")
            if i + 8 != len(fw):
                fail(f"{len(fw) - i - 8} bytes after the END block")
            break
        if kind != RTL_FW_PHY_SPEED_UP:
            fail(f"unexpected block type {kind} at offset {i}")
        if speed_up is not None:
            fail("multiple PHY speed-up blocks")
        if i + length > len(fw):
            fail("speed-up block runs past the end of the file")
        fw_offset, version, fw_reg = struct.unpack_from("<HHH", fw, i + 8)
        if fw_offset < SPEED_UP or length <= fw_offset:
            fail(f"invalid fw_offset {fw_offset:#x}")
        if (length - fw_offset) & 3:
            fail("patch is not a whole number of 32-bit words")
        if fw_reg != FW_REG:
            fail(f"fw_reg {fw_reg:#x}, the kernel only accepts {FW_REG:#x}")
        if b"\0" not in fw[i + SPEED_UP : i + fw_offset]:
            fail("info string is not NUL-terminated")
        speed_up = (version, fw[i + fw_offset : i + length])
        i += (length + 7) & ~7  # the kernel steps to the next 8-byte boundary
    if speed_up is None:
        fail("no PHY speed-up block")
    return speed_up


def source_patch(path, array):
    """Line-wise re-read of an array and its code_ver, independent of extract()."""
    with open(path, encoding="utf-8") as f:
        lines = iter(f.read().splitlines())
    for line in lines:
        if line.strip() == f"static u8 {array}[] = {{":
            break
    else:
        fail(f"no {array} array in {path}")
    data = bytearray()
    for line in lines:
        body = line.split("/*")[0].split("//")[0].strip()
        data += bytes(int(b, 16) for b in body.rstrip("};").split(",") if b.strip())
        if body.endswith("};"):
            break
    for line in lines:
        if line.strip():
            name, _, value = line.strip().rstrip(";").partition(" = ")
            if name != "code_ver":
                fail(f"expected code_ver after {array}, got {line.strip()!r}")
            return int(value, 16), bytes(data)
    fail(f"{path} ends after {array}")


def build(args):
    with open(args.source, encoding="utf-8") as f:
        src = f.read()
    driver = DRIVER_VERSION.findall(src)
    if len(driver) != 1:
        fail(f"expected one DRIVER_VERSION, found {len(driver)}")
    release, y, m, d = driver[0]
    if args.driver_version and args.driver_version != release:
        fail(f"r8152.c is v{release}, expected v{args.driver_version}")
    os.makedirs(args.outdir, exist_ok=True)
    for name, array in TARGETS.items():
        ram, code_ver = extract(src, array)
        # The same version and info pattern as the first published
        # rtl8159-1.fw (measlesbagel/nix-rtl8159), which this reproduces.
        fw = pack(ram, code_ver, f"{name} v{release} {y}/{m}/{d}",
                  f"tgphy_ramcode_v{code_ver:x}_usb_{y}{m}{d}")
        path = os.path.join(args.outdir, f"{name}.fw")
        with open(path, "wb") as f:
            f.write(fw)
        print(f"{path}: {array}, {len(ram)}-byte patch, code_ver {code_ver:#06x}, "
              f"sha256 {hashlib.sha256(fw).hexdigest()}")


def check_files(args):
    for path in args.files:
        with open(path, "rb") as f:
            version, patch = check(f.read())
        if args.source:
            name = os.path.basename(path).removesuffix(".fw")
            if name not in TARGETS:
                fail(f"{path}: no known source array for {name}")
            code_ver, data = source_patch(args.source, TARGETS[name])
            if version != code_ver:
                fail(f"{path}: block version {version:#06x}, r8152.c code_ver {code_ver:#06x}")
            if patch != data:
                fail(f"{path}: patch differs from r8152.c's {TARGETS[name]}")
        print(f"{path}: ok, PHY patch version {version:#06x}, {len(patch)} bytes")


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    b = sub.add_parser("build", help="write every rtl_nic file from r8152.c")
    b.add_argument("source", help="Realtek's r8152.c")
    b.add_argument("outdir")
    b.add_argument("--driver-version", help="fail unless r8152.c is this release, e.g. 2.22.1")
    c = sub.add_parser("check", help="validate files the way the kernel does")
    c.add_argument("files", nargs="+")
    c.add_argument("--source", help="also compare each patch with this r8152.c")
    args = ap.parse_args()
    build(args) if args.cmd == "build" else check_files(args)


if __name__ == "__main__":
    main()
