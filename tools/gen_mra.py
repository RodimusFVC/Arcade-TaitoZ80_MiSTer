#!/usr/bin/env python3
"""Generate MRAs for the TaitoZ80 core straight from MAME source. Engine: RodimusCoresMaster_MiSTer/tools/mra_lib.py
(its docstring has the release layout, the ioctl index map and the game-ID block).

Usage:
    gen_mra.py <releases_dir> [set ...]      (no sets: every supported set)
    gen_mra.py --check                       every GAME() in DRIVERS accounted for, every ROM_START parsed
    gen_mra.py --rom-budget                  block-RAM pages the index-0 map touches (passaudit 5c)

Index 0 (one fixed layout for every set, the dispatcher's Shared ROM blocks):
    0x00000 main CPU  0x50000 | 0x50000 sound CPU 0xC000 | 0x60000 sub CPU 0x8000 | 0x68000 extra CPU data 0x10000
    0x78000 gfx A     0x20000 | 0x98000 gfx B     0x20000                                    -> DDR3 (ROM_OFFCHIP)
    Program store (dispatcher block RAM, ROM_PARALLEL; the bytes also go to DDR3): main CPU 0x00000-0x0DFFF (region
    "maincpu", the fixed code; pre_place() renames loads at 0xE000+ to "maincpu_bank", same addresses), sound CPU
    0x50000-0x5BFFF (e000-ffff = region "audiocpu_diag", DDR3), sub CPU 0x60000-0x67FFF. Banked code / data (maincpu_bank, rombank / user1 / data) stay DDR3.
    0xB8000 LUT store 0x4800: colour PROMs at +0, priority PROM at +0x800, sprite zoom table at +0, MCU at +0x4000
                                                                                             -> block RAM / 68705 EPROM
Board variants (byte 0): 0 test card, 1 flstory, 2 lkage, 3 wyvernf0, 4 fortyl, 5 bigevglf, 6 buggychl, 7 lsasquad,
8 nycaptor.
flags2 (byte 3) = the machine configuration inside the board (BOARD_CFG).
"""
import sys
sys.path.insert(0, "/Work/Projects/RodimusCoresMaster_MiSTer/tools")
import mra_lib


class Core(mra_lib.Core):
    RBF = "TaitoZ80"
    DRIVERS = ["flstory.cpp", "nycaptor.cpp", "lkage.cpp", "msisaac.cpp", "wyvernf0.cpp", "40love.cpp",
               "bigevglf.cpp", "buggychl.cpp", "lsasquad.cpp"]
    MACRO_HEADERS = ["taitoipt.h"]
    CLK_HZ, FRAME_HZ = 48_000_000, 6_000_000 / (384 * 262)   # rtl/pll outclk_0; ftl raster (6 MHz, 384 x 262)
    ART_NATIVE = (256, 224)
    ART_NATIVE_BY = {"lkage": (240, 224)}

    LUT = 0xB8000
    MAIN_FIX = 0xE000               # main CPU fixed code in the program store: 0000-dfff (lkage; the others less)
    REGIONS = {
        "maincpu": (0x00000, MAIN_FIX), "maincpu_bank": (0x00000, 0x50000),
        "audiocpu": (0x50000, 0xC000), "audiocpu_diag": (0x50000, 0x10000),
        "sub": (0x60000, 0x08000),
        "rombank": (0x68000, 0x10000), "user1": (0x68000, 0x10000), "data": (0x68000, 0x10000),
        "gfx": (0x78000, 0x20000), "gfx1": (0x78000, 0x20000), "tiles": (0x78000, 0x20000),
        "gfx2": (0x98000, 0x20000), "sprites": (0x98000, 0x20000),
        "proms": (LUT, 0x1000), "prio_prom": (LUT + 0x800, 0x400), "sprite_zoom_table": (LUT, 0x4000),
        "bmcu:mcu": (LUT + 0x4000, 0x800), "mcu": (LUT + 0x4000, 0x800),
    }
    IGNORED_REGIONS = {"plds"}
    # msisaac (lkg board cfg 3): gfx1 / gfx2 = 4 planes x 0x2000 each (MSB plane first) -> the board's planar store at
    # gfx A (4 quarters x 0x4000, pixel = {q1, q0, q3, q2}): plane p of gfx1 -> quarter (1, 0, 3, 2)[p] low half (chars
    # 0-1023), of gfx2 -> the high half (chars 1024-2047; objects 256-511)
    REGION_OVERRIDE = {"msisaac": {"gfx1": "split", "gfx2": "split"}}
    REGION_SPLIT = {"msisaac": {
        "gfx1": [(0x0000, 0x2000, 0x7C000), (0x2000, 0x2000, 0x78000), (0x4000, 0x2000, 0x84000), (0x6000, 0x2000, 0x80000)],
        "gfx2": [(0x0000, 0x2000, 0x7E000), (0x2000, 0x2000, 0x7A000), (0x4000, 0x2000, 0x86000), (0x6000, 0x2000, 0x82000)]}}
    ROM_OFFCHIP = {r: "DDR3 store (ddr_rom): largest set 498 KB does not fit the free block RAM"
                   for r in ("maincpu_bank", "audiocpu_diag", "rombank", "user1", "data", "gfx", "gfx1", "tiles", "gfx2", "sprites")}
    ROM_PARALLEL = {
        "maincpu": "program store, main CPU (fixed code 0000-dfff): read every main CPU fetch, in the clock the sound / "
                   "sub CPU and the LUT store read theirs",
        "audiocpu": "program store, sound CPU (0000-bfff): read in parallel with the main / sub CPU and the LUT store",
        "sub": "program store, sub CPU (0000-7fff): read in parallel with the main / sound CPU and the LUT store",
    }

    FLSTORY, LKAGE, WYVERNF0, FORTYL, BIGEVGLF, BUGGYCHL, LSASQUAD, NYCAPTOR = 1, 2, 3, 4, 5, 6, 7, 8
    SUPPORTED = {
        ("flstory", "empty_init"): (FLSTORY, 0), ("onna34ro_mcu", "empty_init"): (FLSTORY, 1),
        ("onna34ro", "empty_init"): (FLSTORY, 2), ("victnine", "empty_init"): (FLSTORY, 3),
        ("rumba", "empty_init"): (FLSTORY, 4), ("nycaptor", "init_nycaptor"): (NYCAPTOR, 0),
        ("cyclshtg", "init_cyclshtg"): (NYCAPTOR, 1), ("bronx", "init_bronx"): (NYCAPTOR, 2),
        ("bronx", "init_colt"): (NYCAPTOR, 3),
        ("lkage", "empty_init"): (LKAGE, 0), ("lkagem", "empty_init"): (LKAGE, 1), ("lkagebl", "empty_init"): (LKAGE, 2),
        ("msisaac", "empty_init"): (LKAGE, 3),
        ("wyvernf0", "empty_init"): (WYVERNF0, 0),
        ("_40love", "driver_init"): (FORTYL, 0), ("_40lovebl", "driver_init"): (FORTYL, 1),
        ("undoukai", "driver_init"): (FORTYL, 2),
        ("bigevglf", "empty_init"): (BIGEVGLF, 0),
        ("buggychl", "empty_init"): (BUGGYCHL, 0),
        ("lsasquad", "empty_init"): (LSASQUAD, 0), ("storming", "empty_init"): (LSASQUAD, 1),
        ("daikaiju", "empty_init"): (LSASQUAD, 2),
    }
    PORT_SLOTS = 8                  # victnine, wyvernf0, lsasquad read 8 input / DIP bytes (top level NP = 8)
    PORTS = [("SWA", "DSWA", "DSW1"), ("SWB", "DSWB", "DSW2"), ("SWC", "DSWC", "DSW3"),
             ("SYSTEM", "COINS", "MCU", "IN0", "PORT00"), ("P1", "JOY1", "IN1", "PORT04"), ("P2", "JOY2", "IN2"),
             ("EXTRA_P1", "FIRE1", "START"), ("EXTRA_P2", "FIRE2", "SERVICE")]
    CTL_BY_MACHINE = {"buggychl": {("OTHER", 0): 22}}   # Test Button = service id (unmapped pad slot)
    # buggychl: MAME's accelerator is the analog pedal (IPT_PEDAL), not a button, so button 1 is free and named "Gas"
    # (as Atari68K's Road Blasters); the top level feeds it into ctl_pedal with D-pad up / a stick axis. The wheel
    # (IPT_DIAL) and bigevglf's trackballs come on the dispatcher's analog bus, outside the input map.
    BUTTONS_BY_MACHINE = {"buggychl": {1: "Gas", 2: "P1 Gear Shift"}}
    # cyclshtg (MACHINE_NOT_WORKING: MCU a80_18 NO_DUMP, a97_03/04/06 BAD_DUMP) stays out of the normal run: it crashes
    # at 1P start in MAME and on HW (owner 2026-12-03). Its MRA lives in releases/Not Working/ (owner decision);
    # regenerate it on demand with: gen_mra.py "releases/Not Working" cyclshtg (with WORKING_HERE = {"cyclshtg"})
    # Bronx = the playable Cycle Shooting (bootleg, MCU checks patched out); its parent is in releases/Not Working/, so
    # Bronx goes to the release root (owner 2026-12-12)
    FILE_NAME = {"bronx": "Bronx"}
    # <series> / <category> per parent (was the mra_lib default "Maze" on every set)
    SERIES_BY_PARENT = {"flstory": ("The FairyLand Story", "Platform"), "onna34ro": ("Onna Sanshirou", "Fighter"),
                        "rumba": ("Rumba Lumber", "Platform"), "lkage": ("The Legend Of Kage", "Action"),
                        "bygone": ("Bygone", "Action"), "msisaac": ("Metal Soldier Isaac", "Shooter"),
                        "wyvernf0": ("Wyvern F-0", "Shooter"), "40love": ("Forty-Love", "Sports"),
                        "fieldday": ("Field Day", "Sports"), "bigevglf": ("Big Event Golf", "Sports"),
                        "buggychl": ("Buggy Challenge", "Driving"), "lsasquad": ("Land Sea Air Squad", "Shooter"),
                        "daikaiju": ("Daikaiju No Gyakushu", "Action"), "nycaptor": ("N.Y. Captor", "Shooter"),
                        "cyclshtg": ("Cycle Shooting", "Shooter")}
    SKIP = {"victnine": "MRA blocked, set stays in scope (flstory board cfg 3): Cabinet DIP SWA:6,8 is non-contiguous with 3 settings; needs DIP_SPILL_PORT + DIP_LINE_IDS and the top level's DIP line ids (owner decision)"}
    # reference set -> frame its hiscore.dat table is initialised: last boot write in MAME (write tap) + the core's
    # measured boot lag behind MAME in the sim, re-measured 2026-12-03 with the CPU code in the program store
    # (fieldday 8 + 2, flstory 184 + 2, onna34ro 27 + 2, rumba 36 + 1, lkage 4 + 1, bygone 0 + 1, wyvernf0 1 + 0,
    # lsasquad 46 + 2, storming 46 + 2 (lag as lsasquad), daikaiju 41 + 2 (lag as lsasquad; its a027 byte never settles),
    # buggychl 7 + 1); nycaptor 47 + 0 (its table is written by the sub CPU), bronx 144 + 0 (2026-12-03)
    # msisaac 3: MAME last init write to e4a5+50 at frame 3 (hiwrites.lua 2026-12-12), sim boot lag 0 (frames 60-900 = MAME)
    HISCORE_INIT_FRAME = {"msisaac": 3, "fieldday": 10, "flstory": 186, "onna34ro": 29, "rumba": 37, "lkage": 5, "bygone": 1,
                          "wyvernf0": 1, "lsasquad": 48, "storming": 48, "daikaiju": 43, "buggychl": 8,
                          "nycaptor": 47, "bronx": 144}
    FOUR_PLAYERS = True             # the top level feeds players 3 / 4 (joystick_2 / joystick_3, 7-bit control ids)

    def art_zip(self, g):
        # art_mra.py has no ROT180 layout yet (master gap): flstory / flstoryo get their plain MRA, no artwork MRA
        return None if g["rot"] == "ROT180" else super().art_zip(g)

    def pre_place(self, segs, g, variant):
        # main CPU loads at 0xE000+ (banked code / data, beyond the program store) -> region maincpu_bank at the same
        # index-0 address; a load crossing 0xE000 is split there (two <part>s of one file, bytes and addresses unchanged)
        # sound CPU e000-ffff (wyvernf0's empty diagnostics socket, ROM_FILL 0xff) -> audiocpu_diag, read via DDR3
        out = []
        for s in segs:
            if s["region"] == "audiocpu" and s["dst"] >= 0xC000:
                out.append(dict(s, region="audiocpu_diag"))
            elif s["region"] != "maincpu" or s["dst"] + s["len"] <= self.MAIN_FIX:
                out.append(s)
            elif s["dst"] >= self.MAIN_FIX:
                out.append(dict(s, region="maincpu_bank"))
            else:
                n = self.MAIN_FIX - s["dst"]
                out.append(dict(s, len=n))
                out.append(dict(s, region="maincpu_bank", src=s["src"] + n, dst=self.MAIN_FIX, len=s["len"] - n))
        return out

    def extra_segments(self, g):
        """msisaac: its MCU (a34_14) is undumped; our image (tools/msisaac_mcu/: our game part + the Taito framework
        from the user's lkage.zip + the game's public table from its own a34_11.bin) goes to the MCU EPROM load."""
        if g["name"] != "msisaac":
            return []
        mcu = [dict(region="mcu", dst=0x000, len=0x80, data=bytes(0x80)),
               dict(region="mcu", dst=0x300, len=0xA0, name="a34_11.bin", crc="40819334", src=0x1DEF, flen=0x4000)]
        mcu += [dict(region="mcu", dst=a, len=b - a, name="a54-09.53", crc="0e8b8846", src=a, flen=0x800, zip="lkage.zip")
                for a, b in ((0x420, 0x740), (0x760, 0x780), (0x7F8, 0x800))]
        from pathlib import Path
        for line in (Path(__file__).resolve().parent / "msisaac_mcu" / "msisaac_mcu_ours.hex").read_text().splitlines():
            if line and not line.startswith("#"):
                a, h = line.split()
                mcu.append(dict(region="mcu", dst=int(a, 16), len=len(h) // 2, data=bytes.fromhex(h)))
        return mcu

    def flags2(self, g):
        v = self.board(g)
        return v[1] if isinstance(v, tuple) else 0


if __name__ == "__main__":
    Core().main(sys.argv)
