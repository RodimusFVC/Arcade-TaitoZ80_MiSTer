//============================================================================
//  board_template.sv - TaitoZ80 board template (NOT in files.qip, never compiled).
//  Copyright (C) 2026 Rodimus
//
//  Boards never instantiate a CPU, sound chip, ROM store or board RAM. Drive the pool ports. Copy this file to start a board.
//  Pools: rtl/taitoz80_dispatcher.sv (chip_pool_pkg slots, Shared ROM blocks, Shared RAM pool rpool).
//  Boards go in rtl/boards/<board>/; replace the board's tie-off in the dispatcher.
//  Keep only the pool slots the board uses (its list is in the dispatcher's board bus declarations).
//  z80_0 main, z80_1 sound, z80_2 sub (t80sv_T80s on z80r: reset_n, ce, wait_n, int_n, nmi_n, di).
//  mc68705p3_0: the dispatcher writes rom_wr / rom_addr / rom_data itself; leave them 0.
//  ay8910_0 / ay8910_1: TYPE 4, ym = 1 for a YM2149, 0 for an AY-3-8910, held while rst is high.
//  lut_a / lut_d, lut2_a / lut2_d: LUT store (colour PROMs, priority PROM, sprite zoom table), 1 clock to data.
//  pr_i / pr_o: RAM pool blocks (block map in the dispatcher); block 0 port B carries the hiscore when paused.
//  prog_a / prog_q: program store (fixed CPU code in block RAM, no wait states): [0] main 0000-dfff, [1] sound
//  0000-bfff, [2] sub 0000-7fff; the board drives the ROM offset (CPU address, or a bank window's offset), 1 clock to data.
//  rom_req / rom_addr / rom_rdy / rom_q: ROM channels into the DDR3 store (banked code / data, graphics): one 64-bit
//  row per request (taitoz80_romarb); taitoz80_romline puts a CPU in front of one with wait_n.
//  game_flags2 = the machine configuration inside the board. in_ports = 8 slots (tools/gen_mra.py PORTS).
//  CRT Flip is mandatory: crt_flip mirrors the picture 180 degrees inside the board (HDMI follows).
//============================================================================

module board_template
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    input  logic  [7:0] game_flags2,
    output logic        ce_pix,

    input  logic [63:0] in_ports,

    output chip_pool_pkg::z80r_i_t      z80_0_i,
    input  chip_pool_pkg::z80r_o_t      z80_0_o,
    output chip_pool_pkg::z80r_i_t      z80_1_i,
    input  chip_pool_pkg::z80r_o_t      z80_1_o,
    output chip_pool_pkg::z80r_i_t      z80_2_i,
    input  chip_pool_pkg::z80r_o_t      z80_2_o,
    output chip_pool_pkg::mc68705p3_i_t mc68705p3_0_i,
    input  chip_pool_pkg::mc68705p3_o_t mc68705p3_0_o,
    output chip_pool_pkg::ay8910_i_t    ay8910_0_i,
    input  chip_pool_pkg::ay8910_o_t    ay8910_0_o,
    output chip_pool_pkg::ay8910_i_t    ay8910_1_i,
    input  chip_pool_pkg::ay8910_o_t    ay8910_1_o,

    output logic [13:0] lut_a,
    input  logic  [7:0] lut_d,
    output logic [13:0] lut2_a,
    input  logic  [7:0] lut2_d,

    output ram_pool_pkg::pram_i_t [9:0] pr_i,
    input  ram_pool_pkg::pram_o_t [9:0] pr_o,

    output logic [2:0][15:0]  prog_a,
    input  logic [2:0][7:0]   prog_q,

    output logic [23:0]       rom_req,
    output logic [23:0][24:0] rom_addr,
    input  logic [23:0]       rom_rdy,
    input  logic [63:0]       rom_q,

    input  logic        crt_flip,
    input  logic  [3:0] h_adj,
    input  logic  [3:0] v_adj,

    output logic  [7:0] video_r,
    output logic  [7:0] video_g,
    output logic  [7:0] video_b,
    output logic        video_hs,
    output logic        video_vs,
    output logic        video_hblank,
    output logic        video_vblank,

    output logic signed [15:0] audio_l,
    output logic signed [15:0] audio_r,

    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write
);

endmodule
