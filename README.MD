<p align="center">
  <img src="Useful Information/TheFairyLandStory.png" width="260">
  <img src="Useful Information/OnnaSanshirou.png" width="260">
  <img src="Useful Information/RumbaLumber.png" width="260">
  <img src="Useful Information/TheLegendOfKage.png" width="260">
  <img src="Useful Information/Bygone.png" width="260">
  <img src="Useful Information/MetalSoldierIsaacII.png" width="260">
  <img src="Useful Information/WyvernF0.png" width="260">
  <img src="Useful Information/FortyLove.png" width="260">
  <img src="Useful Information/FieldDay.png" width="260">
  <img src="Useful Information/BigEventGolf.png" width="260">
  <img src="Useful Information/BuggyChallenge.png" width="260">
  <img src="Useful Information/LandSeaAirSquad.png" width="260">
  <img src="Useful Information/DaikaijuNoGyakushu.png" width="260">
  <img src="Useful Information/NYCaptor.png" width="260">
  <img src="Useful Information/Bronx.png" width="260">
</p>

<h1 align="center">TaitoZ80 FPGA Core</h1>

<p align="center">
  Arcade hardware implementation for MiSTer FPGA
</p>

---

## Overview

FPGA implementation of **The Legend of Kage (1984)** and the other Z80-based Taito games of 1984–1986, on eight arcade
boards: The FairyLand Story, The Legend of Kage, Wyvern F-0, Forty-Love, Big Event Golf, Buggy Challenge, Land Sea Air
Squad and N.Y. Captor. One core runs them all; the `.mra` you launch selects the game and its board.

**Metal Soldier Isaac II** runs on our own reconstruction of its protection MCU, which has never been dumped: the
game's MCU protocol and functions were worked out from the game code and Taito's sister MCUs. It is fully playable,
including two-player games.

This core targets MiSTer FPGA and aims for accurate gameplay behavior, video timing, and sound reproduction.

---

## Core Information

| Field        | Value |
|--------------|--------|
| Core Name    | TaitoZ80 |
| Developer    | Taito (and licensees) |
| Players      | 1–2 alternating (Field Day: up to 4 simultaneous) |

## Games

15 games, plus 18 other versions in `_alternatives`:

| Game | Year | Genre | MAME set | Other versions (`_alternatives`) |
|------|------|-------|----------|----------------------------------|
| The FairyLand Story | 1985 | Platform | `flstory` | The FairyLand Story (Earlier) |
| Onna Sanshirou - Typhoon Gal | 1985 | Fighter | `onna34ro` | Onna Sanshirou - Typhoon Gal (Bootleg) |
| Rumba Lumber | 1984 | Platform | `rumba` | – |
| The Legend Of Kage | 1984 | Action | `lkage` | The Legend Of Kage (Rev 1), The Legend Of Kage (`lkageb`), The Legend Of Kage (Rev 2, MSM5232 Sound), The Legend Of Kage (Bootleg Set 1), (Bootleg Set 2), (Bootleg Set 3), (Bootleg Set 4) |
| Bygone | 1985 | Action | `bygone` | – |
| Metal Soldier Isaac II | 1985 | Shooter | `msisaac` | – |
| Wyvern F-0 | 1985 | Shooter | `wyvernf0` | Wyvern F-0 (`wyvernf0a`) |
| Forty-Love | 1984 | Sports | `40love` | Forty-Love (Japan), Forty-Love (Bootleg) |
| Field Day | 1984 | Sports | `fieldday` | The Undoukai (Japan) |
| Big Event Golf | 1986 | Sports | `bigevglf` | Big Event Golf (Japan) |
| Buggy Challenge | 1984 | Driving | `buggychl` | Buggy Challenge (Tecfri) |
| Land Sea Air Squad - Riku Kai Kuu Saizensen | 1986 | Shooter | `lsasquad` | Storming Party - Riku Kai Kuu Saizensen (Set 1), (Set 2) |
| Daikaiju No Gyakushu | 1986 | Action | `daikaiju` | – |
| N.Y. Captor | 1985 | Shooter | `nycaptor` | Colt (Bootleg Of N.Y. Captor) |
| Bronx (Bootleg Of Cycle Shooting) | 1986 | Shooter | `bronx` | – |

Cycle Shooting (`cyclshtg`) is in `releases/Not Working/`: its MCU is undumped and three of its program ROMs are bad
dumps, so it crashes at start (in MAME too). Bronx is the same game with the MCU checks removed, and it plays.

---

## Controls

Default MiSTer gamepad mapping:

| Games | D-Pad / Joystick | A | B | X | Select | Start | Right Shoulder | Left Shoulder |
|-------|------------------|---|---|---|--------|-------|----------------|---------------|
| The FairyLand Story | Move (2-way) | Fire | Button 2 | – | Insert Coin | 1 Player Start | 2 Player Start | Pause |
| Onna Sanshirou, Rumba Lumber, The Legend Of Kage, Bygone, Metal Soldier Isaac II, Land Sea Air Squad, Storming Party, Daikaiju No Gyakushu | Move (8-way) | Fire | Button 2 | – | Insert Coin | 1 Player Start | 2 Player Start | Pause |
| Wyvern F-0, Field Day, The Undoukai | Move (8-way) | Fire | Button 2 | Button 3 | Insert Coin | 1 Player Start | 2 Player Start | Pause |
| Forty-Love | Move (4-way) | Stroke | Lob | Stance Change | Insert Coin | 1 Player Start | 2 Player Start | Pause |
| Big Event Golf | Trackball (also mouse, analog stick) | Fire | – | – | Insert Coin | 1 Player Start | 2 Player Start | Pause |
| Buggy Challenge | Steering (also analog stick / wheel, paddle, spinner, mouse) | Gas | Gear Shift | – | Insert Coin | 1 Player Start | 2 Player Start | Pause |
| N.Y. Captor, Colt, Bronx | Light-gun crosshair (also mouse, analog stick) | Fire (also left mouse button) | – | – | Insert Coin | 1 Player Start | 2 Player Start | Pause |

---

## Features

- Arcade-accurate CPU timing
- Eight arcade boards in one core
- Metal Soldier Isaac II on a reconstructed protection MCU (one and two players)
- High score saving support on every game with a MAME hiscore entry
- Analog controls with a 16-step speed option: Buggy Challenge steering, Big Event Golf trackballs
- Light-gun games played with a crosshair (N.Y. Captor, Colt, Bronx)
- Field Day: up to four players at once
- MAME artwork for The Legend Of Kage and Land Sea Air Squad (`_artwork` folder)
- Flip Screen option: the whole picture turned 180° in the core (HDMI and analog)
- MiSTer-compatible .mra provided
- Verified ROM definitions with checksums

---

## ROM Requirements

ROM files are **not included**.

To use this arcade core, you must provide legally obtained ROM files.

To simplify setup:

- `.mra` files are provided in the **Releases** section.
- The `.mra` specifies all required ROM files along with checksums.
- The ROM `.zip` filename corresponds to the naming convention used by the MAME project.
- Metal Soldier Isaac II also needs `lkage.zip` (The Legend of Kage): its MCU is built from both sets.

For setup instructions and environment configuration, refer to:

MiSTer Arcade ROM guide:  
https://github.com/MiSTer-devel/Main_MiSTer/wiki/Arcade-Roms

---

## Installation

1. Copy the core `.rbf` file to your MiSTer `/_Arcade/cores` folder.
2. Copy the `.mra` files to your MiSTer `/_Arcade` folder, including the `_alternatives` folder (other versions of
   the games) and the `_artwork` folder (versions with MAME artwork).
3. Place the appropriate ROM `.zip` files in your `/games/mame` directory.
4. Launch the core from the MiSTer Arcade menu.

---

## Legal Notice

This project contains **no copyrighted game data**.

Users are responsible for obtaining and using ROM files in accordance with applicable laws.

Do not request ROM files in issues or discussions.

---

## Credits

FPGA core development: RodimusFVC  
Original arcade games © Taito Corporation and their licensees (Tecfri, and the bootleg makers)

---
