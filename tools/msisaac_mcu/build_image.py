#!/usr/bin/env python3
"""Build the Metal Soldier Isaac II MCU image (68705P5, 2 KB) for the TaitoZ80 core (lkg board, cfg 3).
Our game part (msisaac_mcu.asm, assembled with Macroassembler AS) + the Taito MCU framework from the user's lkage.zip
(a54-09.53: 0420-073F, 0760-077F, 07F8-07FF) + the game's public knapsack table from the user's msisaac.zip
(a34_11.bin @ 1DEF: 0300-039F); PAD is set so the framework's start-up checksum (0080-0737 + 07F8-07FF) is CA.
    build_image.py <lkage.zip> <msisaac.zip> <work dir>
writes tools/msisaac_mcu/msisaac_mcu_ours.hex (our bytes only: what tools/gen_mra.py puts inline in the MRA; no Taito
data) and <work dir>/msisaac_mcu.bin (the full image, local only: sim / bench). asl: verilator_local_files/tools/asl.
"""
import re
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ASL = "/Work/Projects/verilator_local_files/tools/asl/bin"
FRAMEWORK = [(0x420, 0x740), (0x760, 0x780), (0x7F8, 0x800)]        # lkage.zip a54-09.53
OURS = [(0x080, 0x300), (0x3A0, 0x420), (0x740, 0x760), (0x780, 0x7F8)]
TABLE = (0x300, 0x3A0)                                                # msisaac.zip a34_11.bin @ 1DEF
CHECK = 0xCA


def symbol(lst, name):
    m = re.search(r"(?:^|[|*\s])" + name + r" :\s+([0-9A-F]+) [C-] ", lst, re.M)        # symbol table entry
    if not m:
        sys.exit(f"symbol {name} not found in the listing")
    return int(m.group(1), 16)


def assemble(work):
    for f in ("msisaac_mcu.asm", "fn4tab.inc"):
        shutil.copyfile(HERE / f, work / f)
    r = subprocess.run([f"{ASL}/asl", "-q", "-L", "-U", "msisaac_mcu.asm"], cwd=work, capture_output=True, text=True)
    if r.returncode or not (work / "msisaac_mcu.p").exists():
        sys.exit("asl failed:\n" + r.stdout + r.stderr)
    subprocess.run([f"{ASL}/p2bin", "-q", "msisaac_mcu.p", "msisaac_mcu.raw", "-r", "$0000-$07ff", "-l", "$ff"],
                   cwd=work, check=True)
    return (work / "msisaac_mcu.raw").read_bytes(), (work / "msisaac_mcu.lst").read_text(errors="replace")


def main():
    lk, ms, work = sys.argv[1], sys.argv[2], Path(sys.argv[3])
    work.mkdir(parents=True, exist_ok=True)
    ours, lst = assemble(work)
    fw = zipfile.ZipFile(lk).read("a54-09.53")
    t = zipfile.ZipFile(ms).read("a34_11.bin")[0x1DEF:0x1DEF + 160]
    assert len(ours) == len(fw) == 0x800 and len(t) == 160
    img = bytearray(0x800)                                            # 0000-007F (RAM / I/O): 00
    for a, b in FRAMEWORK:
        img[a:b] = fw[a:b]
    for a, b in OURS:
        img[a:b] = ours[a:b]
    img[TABLE[0]:TABLE[1]] = t
    pad = symbol(lst, "PAD")
    assert 0x80 <= pad < 0x300 and ours[pad] == 0, hex(pad)
    s = (sum(img[0x80:0x738]) + sum(img[0x7F8:0x800])) & 0xFF
    img[pad] = (CHECK - s) & 0xFF
    assert (sum(img[0x80:0x738]) + sum(img[0x7F8:0x800])) & 0xFF == CHECK
    (work / "msisaac_mcu.bin").write_bytes(img)
    lines = ["# Metal Soldier Isaac II MCU: our bytes (tools/msisaac_mcu/build_image.py; do not edit). <start> <hex bytes>"]
    for a, b in OURS:
        for i in range(a, b, 32):
            lines.append(f"{i:04X} " + img[i:min(i + 32, b)].hex().upper())
    (HERE / "msisaac_mcu_ours.hex").write_text("\n".join(lines) + "\n")
    print(f"code 0080-{symbol(lst, 'CODEND') - 1:04X}, PAD @{pad:04X} = {img[pad]:02X}, checksum {CHECK:02X}; "
          f"wrote {HERE / 'msisaac_mcu_ours.hex'} and {work / 'msisaac_mcu.bin'}")


if __name__ == "__main__":
    main()
