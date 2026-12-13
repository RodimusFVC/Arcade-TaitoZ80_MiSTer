//============================================================================
//  taitoz80_dispatcher - TaitoZ80 shared pools and board select
//  Copyright (C) 2026 Rodimus
//
//  Variant byte (game-ID block byte 0): 0 test card, 1 flstory, 2 lkage, 3 wyvernf0, 4 fortyl, 5 bigevglf,
//  6 buggychl, 7 lsasquad, 8 nycaptor. game_flags2 = the machine configuration inside the board (tools/gen_mra.py SUPPORTED).
//  Index 0 layout: tools/gen_mra.py docstring. Pool contract: Claude/taitoz80_core_*.md.
//============================================================================

module taitoz80_dispatcher
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    input  logic  [7:0] variant,
    input  logic  [7:0] core_byte,
    input  logic  [7:0] game_flags2,
    output logic        ce_pix,

    input  logic [63:0] in_ports,
    input  logic [63:0] analog,         // top-level controllers: {gun Y, gun X, bev P2 Y, P2 X, P1 Y, P1 X, bug pedal, bug wheel}

    input  logic [24:0] ioctl_addr,
    input  logic  [7:0] ioctl_dout,
    input  logic        ioctl_wr0,

    output logic        rom_req,
    output logic [24:0] rom_addr,
    input  logic [63:0] rom_q,
    input  logic        rom_rdy,

    output logic        ram_we,
    output logic [24:0] ram_addr,
    output logic [63:0] ram_din,
    output logic  [7:0] ram_be,
    input  logic        ram_wbusy,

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

localparam logic [7:0] V_TC  = 8'd0;
localparam logic [7:0] V_FLS = 8'd1;
localparam logic [7:0] V_LKG = 8'd2;
localparam logic [7:0] V_WYV = 8'd3;
localparam logic [7:0] V_FTL = 8'd4;
localparam logic [7:0] V_BEV = 8'd5;
localparam logic [7:0] V_BUG = 8'd6;
localparam logic [7:0] V_LSA = 8'd7;
localparam logic [7:0] V_NYC = 8'd8;

wire is_tc = variant == V_TC;

localparam int RAM_BLOCKS = 10;
localparam int LUT_AW     = 14;
localparam int ROM_CH     = 24;

/////////////////////////////  Board buses (declared before the pools that read them)  /////////////////////////////

// flstory board: flstory, onna34ro, victnine, rumba (flstory.cpp)
chip_pool_pkg::z80r_i_t fls_z80_0_i;
chip_pool_pkg::z80r_i_t fls_z80_1_i;
chip_pool_pkg::mc68705p3_i_t fls_mc68705p3_0_i;
chip_pool_pkg::ay8910_i_t fls_ay8910_0_i;
ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] fls_pr_i;
logic [LUT_AW-1:0] fls_lut_a, fls_lut2_a;
logic [2:0][15:0]  fls_prog_a;
logic        fls_ce, fls_hs, fls_vs, fls_hb, fls_vb;
logic  [7:0] fls_r, fls_g, fls_b, fls_hs_d;
logic signed [15:0] fls_audio_l, fls_audio_r;
logic [7:0]       fls_rom_req;
logic [7:0][24:0] fls_rom_addr;
chip_pool_pkg::msm5232_i_t fls_msm5232_0_i;
chip_pool_pkg::ta7630_i_t  fls_ta7630_0_i;

// lkage board: lkage family, bygone (lkage.cpp); msisaac (msisaac.cpp)
chip_pool_pkg::z80r_i_t lkg_z80_0_i;
chip_pool_pkg::z80r_i_t lkg_z80_1_i;
chip_pool_pkg::mc68705p3_i_t lkg_mc68705p3_0_i;
chip_pool_pkg::ay8910_i_t lkg_ay8910_0_i;
chip_pool_pkg::ay8910_i_t lkg_ay8910_1_i;
ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] lkg_pr_i;
logic [LUT_AW-1:0] lkg_lut_a, lkg_lut2_a;
logic [2:0][15:0]  lkg_prog_a;
logic        lkg_ce, lkg_hs, lkg_vs, lkg_hb, lkg_vb;
logic  [7:0] lkg_r, lkg_g, lkg_b, lkg_hs_d;
logic signed [15:0] lkg_audio_l, lkg_audio_r;
logic [15:0]       lkg_rom_req;
logic [15:0][24:0] lkg_rom_addr;
chip_pool_pkg::ym2203sv_i_t lkg_ym2203_0_i, lkg_ym2203_1_i;
chip_pool_pkg::msm5232_i_t  lkg_msm5232_0_i;
chip_pool_pkg::ta7630_i_t   lkg_ta7630_0_i;

// wyvernf0 board: wyvernf0, wyvernf0a (wyvernf0.cpp)
chip_pool_pkg::z80r_i_t wyv_z80_0_i;
chip_pool_pkg::z80r_i_t wyv_z80_1_i;
chip_pool_pkg::mc68705p3_i_t wyv_mc68705p3_0_i;
chip_pool_pkg::ay8910_i_t wyv_ay8910_0_i;
chip_pool_pkg::ay8910_i_t wyv_ay8910_1_i;
ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] wyv_pr_i;
logic [LUT_AW-1:0] wyv_lut_a, wyv_lut2_a;
logic [2:0][15:0]  wyv_prog_a;
logic        wyv_ce, wyv_hs, wyv_vs, wyv_hb, wyv_vb;
logic  [7:0] wyv_r, wyv_g, wyv_b, wyv_hs_d;
logic signed [15:0] wyv_audio_l, wyv_audio_r;
logic [ROM_CH-1:0]       wyv_rom_req;
logic [ROM_CH-1:0][24:0] wyv_rom_addr;
chip_pool_pkg::msm5232_i_t wyv_msm5232_0_i;

// fortyl board: 40love, 40lovej, 40lovebl, fieldday, undoukai (40love.cpp)
chip_pool_pkg::z80r_i_t ftl_z80_0_i;
chip_pool_pkg::z80r_i_t ftl_z80_1_i;
chip_pool_pkg::mc68705p3_i_t ftl_mc68705p3_0_i;
chip_pool_pkg::ay8910_i_t ftl_ay8910_0_i;
ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] ftl_pr_i;
logic [LUT_AW-1:0] ftl_lut_a, ftl_lut2_a;
logic [2:0][15:0]  ftl_prog_a;
logic        ftl_ce, ftl_hs, ftl_vs, ftl_hb, ftl_vb;
logic  [7:0] ftl_r, ftl_g, ftl_b, ftl_hs_d;
logic signed [15:0] ftl_audio_l, ftl_audio_r;
logic [7:0]       ftl_rom_req;
logic [7:0][24:0] ftl_rom_addr;
chip_pool_pkg::msm5232_i_t ftl_msm5232_0_i;
chip_pool_pkg::ta7630_i_t  ftl_ta7630_0_i;
chip_pool_pkg::mb14241_i_t ftl_mb14241_0_i;

// bigevglf board: bigevglf, bigevglfj (bigevglf.cpp)
chip_pool_pkg::z80r_i_t bev_z80_0_i;
chip_pool_pkg::z80r_i_t bev_z80_1_i;
chip_pool_pkg::z80r_i_t bev_z80_2_i;
chip_pool_pkg::mc68705p3_i_t bev_mc68705p3_0_i;
chip_pool_pkg::ay8910_i_t bev_ay8910_0_i;
ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] bev_pr_i;
logic [LUT_AW-1:0] bev_lut_a, bev_lut2_a;
logic [2:0][15:0]  bev_prog_a;
logic        bev_ce, bev_hs, bev_vs, bev_hb, bev_vb;
logic  [7:0] bev_r, bev_g, bev_b, bev_hs_d;
logic signed [15:0] bev_audio_l, bev_audio_r;
logic [ROM_CH-1:0]       bev_rom_req;
logic [ROM_CH-1:0][24:0] bev_rom_addr;
chip_pool_pkg::msm5232_i_t bev_msm5232_0_i;
logic        bev_fb_we;
logic [17:0] bev_fb_addr;
logic  [7:0] bev_fb_din;

// buggychl board: buggychl, buggychlt (buggychl.cpp)
chip_pool_pkg::z80r_i_t bug_z80_0_i;
chip_pool_pkg::z80r_i_t bug_z80_1_i;
chip_pool_pkg::mc68705p3_i_t bug_mc68705p3_0_i;
chip_pool_pkg::ay8910_i_t bug_ay8910_0_i;
chip_pool_pkg::ay8910_i_t bug_ay8910_1_i;
ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] bug_pr_i;
logic [LUT_AW-1:0] bug_lut_a, bug_lut2_a;
logic [2:0][15:0]  bug_prog_a;
logic        bug_ce, bug_hs, bug_vs, bug_hb, bug_vb;
logic  [7:0] bug_r, bug_g, bug_b, bug_hs_d;
logic signed [15:0] bug_audio_l, bug_audio_r;
logic [ROM_CH-1:0]       bug_rom_req;
logic [ROM_CH-1:0][24:0] bug_rom_addr;
chip_pool_pkg::msm5232_i_t bug_msm5232_0_i;
chip_pool_pkg::ta7630_i_t  bug_ta7630_0_i;

// lsasquad board: lsasquad, storming, storminga, daikaiju (lsasquad.cpp)
chip_pool_pkg::z80r_i_t lsa_z80_0_i;
chip_pool_pkg::z80r_i_t lsa_z80_1_i;
chip_pool_pkg::mc68705p3_i_t lsa_mc68705p3_0_i;
chip_pool_pkg::ay8910_i_t lsa_ay8910_0_i;
ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] lsa_pr_i;
logic [LUT_AW-1:0] lsa_lut_a, lsa_lut2_a;
logic [2:0][15:0]  lsa_prog_a;
logic        lsa_ce, lsa_hs, lsa_vs, lsa_hb, lsa_vb;
logic  [7:0] lsa_r, lsa_g, lsa_b, lsa_hs_d;
logic signed [15:0] lsa_audio_l, lsa_audio_r;
logic [15:0]       lsa_rom_req;
logic [15:0][24:0] lsa_rom_addr;
chip_pool_pkg::ym2203sv_i_t lsa_ym2203_0_i;

// nycaptor board: nycaptor, colt, cyclshtg, bronx (nycaptor.cpp)
chip_pool_pkg::z80r_i_t nyc_z80_0_i;
chip_pool_pkg::z80r_i_t nyc_z80_1_i;
chip_pool_pkg::z80r_i_t nyc_z80_2_i;
chip_pool_pkg::mc68705p3_i_t nyc_mc68705p3_0_i;
chip_pool_pkg::ay8910_i_t nyc_ay8910_0_i;
chip_pool_pkg::ay8910_i_t nyc_ay8910_1_i;
ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] nyc_pr_i;
logic [2:0][15:0]  nyc_prog_a;
logic        nyc_ce, nyc_hs, nyc_vs, nyc_hb, nyc_vb;
logic  [7:0] nyc_r, nyc_g, nyc_b, nyc_hs_d;
logic signed [15:0] nyc_audio_l, nyc_audio_r;
logic [7:0]       nyc_rom_req;
logic [7:0][24:0] nyc_rom_addr;
chip_pool_pkg::msm5232_i_t nyc_msm5232_0_i;

ram_pool_pkg::pram_i_t [0:0] tc_pr_i;
logic [11:0] tc_rom_a;

/////////////////////////////  Shared CPU / sound chip pool  /////////////////////////////

chip_pool_pkg::z80r_i_t z80_0_i;
chip_pool_pkg::z80r_o_t z80_0_o;
chip_pool_pkg::z80r_i_t z80_1_i;
chip_pool_pkg::z80r_o_t z80_1_o;
chip_pool_pkg::z80r_i_t z80_2_i;
chip_pool_pkg::z80r_o_t z80_2_o;
chip_pool_pkg::mc68705p3_i_t mc68705p3_0_i;
chip_pool_pkg::mc68705p3_o_t mc68705p3_0_o;
logic [3:0] mcu_pc_out, mcu_pc_ddr;
chip_pool_pkg::ay8910_i_t ay8910_0_i;
chip_pool_pkg::ay8910_o_t ay8910_0_o;
chip_pool_pkg::ay8910_i_t ay8910_1_i;
chip_pool_pkg::ay8910_o_t ay8910_1_o;

logic mcu_rom_wr;
assign mcu_rom_wr = ioctl_wr0 && ioctl_addr[24:11] == 14'h0178;

always_comb begin
    z80_0_i = '0;
    case (variant)
        V_FLS: z80_0_i = fls_z80_0_i;
        V_LKG: z80_0_i = lkg_z80_0_i;
        V_WYV: z80_0_i = wyv_z80_0_i;
        V_FTL: z80_0_i = ftl_z80_0_i;
        V_BEV: z80_0_i = bev_z80_0_i;
        V_BUG: z80_0_i = bug_z80_0_i;
        V_LSA: z80_0_i = lsa_z80_0_i;
        V_NYC: z80_0_i = nyc_z80_0_i;
        default: ;
    endcase
end

always_comb begin
    z80_1_i = '0;
    case (variant)
        V_FLS: z80_1_i = fls_z80_1_i;
        V_LKG: z80_1_i = lkg_z80_1_i;
        V_WYV: z80_1_i = wyv_z80_1_i;
        V_FTL: z80_1_i = ftl_z80_1_i;
        V_BEV: z80_1_i = bev_z80_1_i;
        V_BUG: z80_1_i = bug_z80_1_i;
        V_LSA: z80_1_i = lsa_z80_1_i;
        V_NYC: z80_1_i = nyc_z80_1_i;
        default: ;
    endcase
end

always_comb begin
    z80_2_i = '0;
    case (variant)
        V_BEV: z80_2_i = bev_z80_2_i;
        V_NYC: z80_2_i = nyc_z80_2_i;
        default: ;
    endcase
end

always_comb begin
    mc68705p3_0_i = '0;
    mc68705p3_0_i.reset = 1'b1;
    case (variant)
        V_FLS: mc68705p3_0_i = fls_mc68705p3_0_i;
        V_LKG: mc68705p3_0_i = lkg_mc68705p3_0_i;
        V_WYV: mc68705p3_0_i = wyv_mc68705p3_0_i;
        V_FTL: mc68705p3_0_i = ftl_mc68705p3_0_i;
        V_BEV: mc68705p3_0_i = bev_mc68705p3_0_i;
        V_BUG: mc68705p3_0_i = bug_mc68705p3_0_i;
        V_LSA: mc68705p3_0_i = lsa_mc68705p3_0_i;
        V_NYC: mc68705p3_0_i = nyc_mc68705p3_0_i;
        default: ;
    endcase
    mc68705p3_0_i.rom_wr   = mcu_rom_wr;
    mc68705p3_0_i.rom_addr = {1'b0, ioctl_addr[10:0]};
    mc68705p3_0_i.rom_data = ioctl_dout;
end

always_comb begin
    ay8910_0_i = '0;
    ay8910_0_i.rst = 1'b1;
    case (variant)
        V_FLS: ay8910_0_i = fls_ay8910_0_i;
        V_LKG: ay8910_0_i = lkg_ay8910_0_i;
        V_WYV: ay8910_0_i = wyv_ay8910_0_i;
        V_FTL: ay8910_0_i = ftl_ay8910_0_i;
        V_BEV: ay8910_0_i = bev_ay8910_0_i;
        V_BUG: ay8910_0_i = bug_ay8910_0_i;
        V_LSA: ay8910_0_i = lsa_ay8910_0_i;
        V_NYC: ay8910_0_i = nyc_ay8910_0_i;
        default: ;
    endcase
end

always_comb begin
    ay8910_1_i = '0;
    ay8910_1_i.rst = 1'b1;
    case (variant)
        V_LKG: ay8910_1_i = lkg_ay8910_1_i;
        V_WYV: ay8910_1_i = wyv_ay8910_1_i;
        V_BUG: ay8910_1_i = bug_ay8910_1_i;
        V_NYC: ay8910_1_i = nyc_ay8910_1_i;
        default: ;
    endcase
end

// z80_0: main CPU. Users: fls, lkg, wyv, ftl, bev, bug, lsa, nyc
t80sv_T80s #(.Mode(0), .T2Write(1), .IOWait(1)) z80_0
(
    .RESET_n(z80_0_i.reset_n), .CLK(clk), .CEN(z80_0_i.ce), .WAIT_n(z80_0_i.wait_n), .INT_n(z80_0_i.int_n),
    .NMI_n(z80_0_i.nmi_n), .BUSRQ_n(1'b1), .M1_n(z80_0_o.m1_n), .MREQ_n(z80_0_o.mreq_n), .IORQ_n(z80_0_o.iorq_n),
    .RD_n(z80_0_o.rd_n), .WR_n(z80_0_o.wr_n), .RFSH_n(z80_0_o.rfsh_n), .HALT_n(), .BUSAK_n(), .OUT0(1'b0),
    .A(z80_0_o.a), .DI(z80_0_i.di), .DO(z80_0_o.dout)
);

// z80_1: sound CPU. Users: fls, lkg, wyv, ftl, bev, bug, lsa, nyc
t80sv_T80s #(.Mode(0), .T2Write(1), .IOWait(1)) z80_1
(
    .RESET_n(z80_1_i.reset_n), .CLK(clk), .CEN(z80_1_i.ce), .WAIT_n(z80_1_i.wait_n), .INT_n(z80_1_i.int_n),
    .NMI_n(z80_1_i.nmi_n), .BUSRQ_n(1'b1), .M1_n(z80_1_o.m1_n), .MREQ_n(z80_1_o.mreq_n), .IORQ_n(z80_1_o.iorq_n),
    .RD_n(z80_1_o.rd_n), .WR_n(z80_1_o.wr_n), .RFSH_n(z80_1_o.rfsh_n), .HALT_n(), .BUSAK_n(), .OUT0(1'b0),
    .A(z80_1_o.a), .DI(z80_1_i.di), .DO(z80_1_o.dout)
);

// z80_2: sub CPU. Users: bev, nyc
t80sv_T80s #(.Mode(0), .T2Write(1), .IOWait(1)) z80_2
(
    .RESET_n(z80_2_i.reset_n), .CLK(clk), .CEN(z80_2_i.ce), .WAIT_n(z80_2_i.wait_n), .INT_n(z80_2_i.int_n),
    .NMI_n(z80_2_i.nmi_n), .BUSRQ_n(1'b1), .M1_n(z80_2_o.m1_n), .MREQ_n(z80_2_o.mreq_n), .IORQ_n(z80_2_o.iorq_n),
    .RD_n(z80_2_o.rd_n), .WR_n(z80_2_o.wr_n), .RFSH_n(z80_2_o.rfsh_n), .HALT_n(), .BUSAK_n(), .OUT0(1'b0),
    .A(z80_2_o.a), .DI(z80_2_i.di), .DO(z80_2_o.dout)
);

// mc68705p3_0: Taito 68705P5 MCU (EPROM loaded from index 0 by address). Users: fls, lkg, wyv, ftl, bev, bug, lsa, nyc
mc68705p3 mc68705p3_0
(
    .clk(clk), .ce_4m(mc68705p3_0_i.ce_4m), .reset(mc68705p3_0_i.reset), .irq_n(mc68705p3_0_i.irq_n),
    .pa_in(mc68705p3_0_i.pa_in), .pa_out(mc68705p3_0_o.pa_out), .pa_latch_out(mc68705p3_0_o.pa_latch_out), .pa_wr_stb(mc68705p3_0_o.pa_wr_stb),
    .pb_in(mc68705p3_0_i.pb_in), .pb_out(mc68705p3_0_o.pb_out), .pb_ddr(mc68705p3_0_o.pb_ddr),
    .pc_in(mc68705p3_0_i.pc_in[3:0]), .pc_out(mcu_pc_out), .pc_ddr(mcu_pc_ddr),
    .pd_in(mc68705p3_0_i.pd_in), .an_in(mc68705p3_0_i.an_in),
    .rom_wr(mc68705p3_0_i.rom_wr), .rom_addr(mc68705p3_0_i.rom_addr[10:0]), .rom_data(mc68705p3_0_i.rom_data)
);
assign mc68705p3_0_o.pc_out = {4'h0, mcu_pc_out};               // P3: port C is 4 bits
assign mc68705p3_0_o.pc_ddr = {4'h0, mcu_pc_ddr};

// ay8910_0: YM2149 / AY-3-8910 (TYPE 4: ym from the board, taken during rst). Users: fls, lkg, wyv, ftl, bev, bug, lsa, nyc
ay8910sv_fleet #(.TYPE(4)) ay8910_0
(
    .clk(clk), .i(ay8910_0_i), .o(ay8910_0_o)
);

// ay8910_1: second YM2149 / AY-3-8910. Users: lkg, wyv, bug, nyc
ay8910sv_fleet #(.TYPE(4)) ay8910_1
(
    .clk(clk), .i(ay8910_1_i), .o(ay8910_1_o)
);

// Sound chip slots (rtl/rodimus msm5232 / ta7630 / mb14241 / ym2203sv), sized to the largest board:
//   msm5232_0:          users fls, lkg (lkagem, msisaac), wyv, ftl, bev, bug, nyc. One per board; every user runs it at
//                       2 MHz with 1 uF on all eight voices (the drivers' configs), which are the chip's defaults
//   ta7630_0:           users fls, lkg (lkagem, msisaac), ftl, bug. 4 gain channels (lkagem and bug use all four)
//   mb14241_0:          users ftl (pixel-layer shifter)
//   ym2203_0, ym2203_1: users lkg (lkage / lkagea / lkageb / bygone: two at 4 MHz), lsa (ym2203_0 at 3 MHz)
chip_pool_pkg::msm5232_i_t msm5232_0_i;
chip_pool_pkg::msm5232_o_t msm5232_0_o;
chip_pool_pkg::ta7630_i_t  ta7630_0_i;
chip_pool_pkg::ta7630_o_t  ta7630_0_o;
chip_pool_pkg::mb14241_i_t mb14241_0_i;
chip_pool_pkg::mb14241_o_t mb14241_0_o;
chip_pool_pkg::ym2203sv_i_t ym2203_0_i, ym2203_1_i;
chip_pool_pkg::ym2203sv_o_t ym2203_0_o, ym2203_1_o;

always_comb begin
    msm5232_0_i = '0;
    msm5232_0_i.rst  = 1'b1;
    msm5232_0_i.cs_n = 1'b1;
    msm5232_0_i.wr_n = 1'b1;
    ta7630_0_i = '0;
    ta7630_0_i.rst = 1'b1;
    mb14241_0_i = '0;
    mb14241_0_i.rst = 1'b1;
    ym2203_0_i = '0;
    ym2203_0_i.rst  = 1'b1;
    ym2203_0_i.cs_n = 1'b1;
    ym2203_1_i = '0;
    ym2203_1_i.rst  = 1'b1;
    ym2203_1_i.cs_n = 1'b1;
    case (variant)
        V_FLS: begin msm5232_0_i = fls_msm5232_0_i; ta7630_0_i = fls_ta7630_0_i; end
        V_LKG: begin
            msm5232_0_i = lkg_msm5232_0_i; ta7630_0_i = lkg_ta7630_0_i;
            ym2203_0_i = lkg_ym2203_0_i; ym2203_1_i = lkg_ym2203_1_i;
        end
        V_WYV: msm5232_0_i = wyv_msm5232_0_i;
        V_FTL: begin msm5232_0_i = ftl_msm5232_0_i; ta7630_0_i = ftl_ta7630_0_i; mb14241_0_i = ftl_mb14241_0_i; end
        V_BEV: msm5232_0_i = bev_msm5232_0_i;
        V_BUG: begin msm5232_0_i = bug_msm5232_0_i; ta7630_0_i = bug_ta7630_0_i; end
        V_LSA: ym2203_0_i = lsa_ym2203_0_i;
        V_NYC: msm5232_0_i = nyc_msm5232_0_i;
        default: ;
    endcase
end

msm5232_fleet #(.SR(125000), .US(4096), .NSTEP(8192)) msm5232_0
(
    .clk(clk), .i(msm5232_0_i), .o(msm5232_0_o)
);

ta7630_fleet ta7630_0
(
    .clk(clk), .i(ta7630_0_i), .o(ta7630_0_o)
);

mb14241_fleet mb14241_0
(
    .clk(clk), .i(mb14241_0_i), .o(mb14241_0_o)
);

ym2203sv_fleet ym2203_0
(
    .clk(clk), .i(ym2203_0_i), .o(ym2203_0_o)
);

ym2203sv_fleet ym2203_1
(
    .clk(clk), .i(ym2203_1_i), .o(ym2203_1_o)
);

/////////////////////////////  Shared ROM blocks  /////////////////////////////

// Index 0 0x00000-0xB7FFF (CPU programs, banked data, graphics): DDR3 store, ddr_rom (tools/gen_mra.py ROM_OFFCHIP).
// The top level has no DDRAM path for ddr_rom next to artwork and screen_rotate; the store is wired with that path.
// LUT store, index 0 0xB8000-0xBBFFF: colour PROMs (+0), priority PROM (+0x800), sprite zoom table (+0). Port A loads
// during the download and is the board's second reader afterwards; port B is the first reader.
// MCU EPROM, index 0 0xBC000-0xBC7FF: written into mc68705p3_0 (mcu_rom_wr above).

logic [LUT_AW-1:0] lut_a, lut2_a, lut_load_a;
logic  [7:0] lut_d, lut2_d;
logic        lut_we;

assign lut_we     = ioctl_wr0 && ioctl_addr[24:LUT_AW] == 11'h02E;
assign lut_load_a = ioctl_wr0 ? ioctl_addr[LUT_AW-1:0] : lut2_a;

always_comb begin
    lut_a  = {2'd0, tc_rom_a};
    lut2_a = '0;
    case (variant)
        V_FLS: begin lut_a = fls_lut_a; lut2_a = fls_lut2_a; end
        V_LKG: begin lut_a = lkg_lut_a; lut2_a = lkg_lut2_a; end
        V_WYV: begin lut_a = wyv_lut_a; lut2_a = wyv_lut2_a; end
        V_FTL: begin lut_a = ftl_lut_a; lut2_a = ftl_lut2_a; end
        V_BEV: begin lut_a = bev_lut_a; lut2_a = bev_lut2_a; end
        V_BUG: begin lut_a = bug_lut_a; lut2_a = bug_lut2_a; end
        V_LSA: begin lut_a = lsa_lut_a; lut2_a = lsa_lut2_a; end
        default: ;
    endcase
end

dpram_dc #(.widthad_a(LUT_AW)) lut
(
    .clock_a(clk), .address_a(lut_load_a), .data_a(ioctl_dout), .wren_a(lut_we),
    .q_a(lut2_d),
    .clock_b(clk), .address_b(lut_a), .data_b(8'd0), .wren_b(1'b0),
    .q_b(lut_d)
);

// Program store: the fixed (unbanked) CPU code in block RAM, so code fetches never wait on DDR3. Sized to the largest
// set (the drivers' ROM loads; tools/gen_mra.py ROM_PARALLEL): main CPU 0x0000-0xDFFF (lkage), sound CPU 0x0000-0xBFFF
// (victnine, 40love family, bigevglf), sub CPU 0x0000-0x7FFF (nycaptor family). Each is power-of-two dpram_dc blocks
// (main 32K + 16K + 8K, sound 32K + 16K, sub 32K = 136 M10K). Port A takes the index-0 bytes during the download
// (main 0x00000, audiocpu 0x50000, sub 0x60000: the same bytes also go to DDR3); port B is the board's reader,
// prog_a[0] main / [1] sound / [2] sub = CPU address, data 1 clock later. Banked code / data stay in DDR3.
logic [2:0][15:0] prog_a;
logic [2:0][7:0]  prog_q;
logic  [7:0] pm_q0, pm_q1, pm_q2, ps_q0, ps_q1;
logic  [1:0] pm_sel;
logic        ps_sel;

wire pm_ld = ioctl_wr0 && ioctl_addr[24:16] == 9'h000 && ioctl_addr[15:13] != 3'b111;   // 0x00000-0x0DFFF
wire ps_ld = ioctl_wr0 && ioctl_addr[24:16] == 9'h005 && ioctl_addr[15:14] != 2'b11;    // 0x50000-0x5BFFF
wire px_ld = ioctl_wr0 && ioctl_addr[24:15] == 10'h00C;                                  // 0x60000-0x67FFF

always_comb begin
    prog_a = '0;
    case (variant)
        V_FLS: prog_a = fls_prog_a;
        V_LKG: prog_a = lkg_prog_a;
        V_WYV: prog_a = wyv_prog_a;
        V_FTL: prog_a = ftl_prog_a;
        V_BEV: prog_a = bev_prog_a;
        V_BUG: prog_a = bug_prog_a;
        V_LSA: prog_a = lsa_prog_a;
        V_NYC: prog_a = nyc_prog_a;
        default: ;
    endcase
end

dpram_dc #(.widthad_a(15)) prog_m0
(
    .clock_a(clk), .address_a(ioctl_addr[14:0]), .data_a(ioctl_dout), .wren_a(pm_ld && !ioctl_addr[15]), .q_a(),
    .clock_b(clk), .address_b(prog_a[0][14:0]), .data_b(8'd0), .wren_b(1'b0), .q_b(pm_q0)
);
dpram_dc #(.widthad_a(14)) prog_m1
(
    .clock_a(clk), .address_a(ioctl_addr[13:0]), .data_a(ioctl_dout), .wren_a(pm_ld && ioctl_addr[15:14] == 2'b10),
    .q_a(),
    .clock_b(clk), .address_b(prog_a[0][13:0]), .data_b(8'd0), .wren_b(1'b0), .q_b(pm_q1)
);
dpram_dc #(.widthad_a(13)) prog_m2
(
    .clock_a(clk), .address_a(ioctl_addr[12:0]), .data_a(ioctl_dout), .wren_a(pm_ld && ioctl_addr[15:13] == 3'b110),
    .q_a(),
    .clock_b(clk), .address_b(prog_a[0][12:0]), .data_b(8'd0), .wren_b(1'b0), .q_b(pm_q2)
);
dpram_dc #(.widthad_a(15)) prog_s0
(
    .clock_a(clk), .address_a(ioctl_addr[14:0]), .data_a(ioctl_dout), .wren_a(ps_ld && !ioctl_addr[15]), .q_a(),
    .clock_b(clk), .address_b(prog_a[1][14:0]), .data_b(8'd0), .wren_b(1'b0), .q_b(ps_q0)
);
dpram_dc #(.widthad_a(14)) prog_s1
(
    .clock_a(clk), .address_a(ioctl_addr[13:0]), .data_a(ioctl_dout), .wren_a(ps_ld && ioctl_addr[15]), .q_a(),
    .clock_b(clk), .address_b(prog_a[1][13:0]), .data_b(8'd0), .wren_b(1'b0), .q_b(ps_q1)
);
dpram_dc #(.widthad_a(15)) prog_x
(
    .clock_a(clk), .address_a(ioctl_addr[14:0]), .data_a(ioctl_dout), .wren_a(px_ld), .q_a(),
    .clock_b(clk), .address_b(prog_a[2][14:0]), .data_b(8'd0), .wren_b(1'b0), .q_b(prog_q[2])
);

always_ff @(posedge clk) begin
    pm_sel <= !prog_a[0][15] ? 2'd0 : !prog_a[0][14] ? 2'd1 : 2'd2;
    ps_sel <= prog_a[1][15];
end
assign prog_q[0] = pm_sel == 2'd0 ? pm_q0 : pm_sel == 2'd1 ? pm_q1 : pm_q2;
assign prog_q[1] = ps_sel ? ps_q1 : ps_q0;

// ROM channels of the active board -> the DDR3 store's row port (taitoz80_romarb). Channel use per board is in
// its header; the answer pulse goes to every board, only the requesting one takes it.
logic [ROM_CH-1:0]       brd_rom_req, rom_ch_rdy;
logic [ROM_CH-1:0][24:0] brd_rom_addr;
logic [63:0]             rom_ch_q;

always_comb begin
    brd_rom_req  = '0;
    brd_rom_addr = '0;
    case (variant)
        V_FLS: begin brd_rom_req[7:0] = fls_rom_req; brd_rom_addr[7:0] = fls_rom_addr; end
        V_LKG: begin brd_rom_req[15:0] = lkg_rom_req; brd_rom_addr[15:0] = lkg_rom_addr; end
        V_WYV: begin brd_rom_req = wyv_rom_req; brd_rom_addr = wyv_rom_addr; end
        V_FTL: begin brd_rom_req[7:0] = ftl_rom_req; brd_rom_addr[7:0] = ftl_rom_addr; end
        V_BEV: begin brd_rom_req = bev_rom_req; brd_rom_addr = bev_rom_addr; end
        V_BUG: begin brd_rom_req = bug_rom_req; brd_rom_addr = bug_rom_addr; end
        V_LSA: begin brd_rom_req[15:0] = lsa_rom_req; brd_rom_addr[15:0] = lsa_rom_addr; end
        V_NYC: begin brd_rom_req[7:0] = nyc_rom_req; brd_rom_addr[7:0] = nyc_rom_addr; end
        default: ;
    endcase
end

taitoz80_romarb #(.NCH(ROM_CH), .INFL(16)) romarb
(
    .clk(clk), .reset(reset), .req(brd_rom_req), .addr(brd_rom_addr), .rdy(rom_ch_rdy), .q(rom_ch_q),
    .row_req(rom_req), .row_addr(rom_addr), .row_q(rom_q), .row_rdy(rom_rdy)
);

/////////////////////////////  Shared RAM pool  /////////////////////////////

//   block 0 (8K)   main CPU work RAM on every board; port B = hiscore. fls: work 2K, nyc: main / sub shared 8K, lkg 2K, wyv 4K, ftl 2K, bev 4K, bug 4K (two 6116), lsa 8K
//   block 1 (2K)   sound CPU RAM on every board (2K each)
//   block 2 (512)  sprite line buffer, low byte (two lines x 256), every board
//   block 3 (512)  sprite line buffer, high byte, every board
//   block 4 (32K)  ftl pixel RAM (2 x 16K, CPU bank / display bank); wyv object RAM 8K; bug char RAM 8K;
//                  lsa screen RAM 8K; fls video RAM 2K; nyc video RAM 2K / 4K (cyclshtg, bronx, colt); lkg video RAM 3K;
//                  bev palette 2K
//   block 5 (8K)   bug sprite lookup 8K; wyv video RAM 2 x 2K; ftl video RAM 2K; lsa scroll RAM 1K; bev sprite
//                  templates 2K; fls / nyc palette 1K; lkg palette 2K
//   block 6 (2K)   bev sub CPU RAM 2K; bug video RAM 2K; wyv palette 1K; lsa object RAM 512 / 1K (daikaiju);
//                  ftl video control + sprites + colour RAM 256; fls / nyc sprite + scroll RAM 256; lkg sprite RAM 128
//   block 7 (1K)   bev main / sub shared RAM 1K; bug scroll H 256; wyv sprite RAM 256
//   block 8 (256)  bev sprite RAM 192; bug sprite RAM 128
//   block 9 (128)  bug palette RAM 128
//   Every RAM is 8 bits wide; no private board RAM. bev frame buffer (4 x 64K) goes to DDR3 with the ROM store.

ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] pool_i;
ram_pool_pkg::pram_o_t [RAM_BLOCKS-1:0] pool_o;

always_comb begin
    pool_i = '0;
    case (variant)
        V_TC:  pool_i[0] = tc_pr_i[0];
        V_FLS: pool_i = fls_pr_i;
        V_LKG: pool_i = lkg_pr_i;
        V_WYV: pool_i = wyv_pr_i;
        V_FTL: pool_i = ftl_pr_i;
        V_BEV: pool_i = bev_pr_i;
        V_BUG: pool_i = bug_pr_i;
        V_LSA: pool_i = lsa_pr_i;
        V_NYC: pool_i = nyc_pr_i;
        default: ;
    endcase
end

function automatic int ram_aw(input int n);
    case (n)
        0:       ram_aw = 13;
        1:       ram_aw = 11;
        2, 3:    ram_aw = 9;
        4:       ram_aw = 15;
        5:       ram_aw = 13;
        6:       ram_aw = 11;
        7:       ram_aw = 10;
        8:       ram_aw = 8;
        default: ram_aw = 7;
    endcase
endfunction

genvar pn;
generate
    for (pn = 0; pn < RAM_BLOCKS; pn = pn + 1) begin : rpool
        localparam int AW = ram_aw(pn);
        dpram_dc #(.widthad_a(AW)) ram
        (
            .clock_a(clk), .address_a(pool_i[pn].a_addr[AW-1:0]), .data_a(pool_i[pn].a_d), .wren_a(pool_i[pn].a_we),
            .q_a(pool_o[pn].a_q),
            .clock_b(clk), .address_b(pool_i[pn].b_addr[AW-1:0]), .data_b(pool_i[pn].b_d), .wren_b(pool_i[pn].b_we),
            .q_b(pool_o[pn].b_q)
        );
    end
endgenerate

/////////////////////////////  Boards  /////////////////////////////

logic        tc_ce, tc_hs, tc_vs, tc_hb, tc_vb;
logic  [7:0] tc_r, tc_g, tc_b, tc_hs_d;
logic signed [15:0] tc_audio;

testcard_board testcard
(
    .clk(clk),
    .reset(reset | ~is_tc),
    .pause(pause),
    .ce_pix(tc_ce),
    .in_ports(in_ports[47:0]),
    .rom_a(tc_rom_a),
    .rom_d(lut_d),
    .crt_flip(crt_flip),
    .h_adj(h_adj),
    .v_adj(v_adj),
    .video_r(tc_r),
    .video_g(tc_g),
    .video_b(tc_b),
    .video_hs(tc_hs),
    .video_vs(tc_vs),
    .video_hblank(tc_hb),
    .video_vblank(tc_vb),
    .audio(tc_audio),
    .hs_address(hs_address),
    .hs_data_in(hs_data_in),
    .hs_data_out(tc_hs_d),
    .hs_write(hs_write),
    .pr_i(tc_pr_i),
    .pr_o(pool_o[0:0])
);

// flstory board: flstory, onna34ro, victnine, rumba (flstory.cpp)
fls_board fls
(
    .clk(clk),
    .reset(reset | variant != V_FLS),
    .pause(pause),
    .game_flags2(game_flags2),
    .ce_pix(fls_ce),
    .in_ports(in_ports),
    .z80_0_i(fls_z80_0_i), .z80_0_o(z80_0_o),
    .z80_1_i(fls_z80_1_i), .z80_1_o(z80_1_o),
    .mc68705p3_0_i(fls_mc68705p3_0_i), .mc68705p3_0_o(mc68705p3_0_o),
    .ay8910_0_i(fls_ay8910_0_i), .ay8910_0_o(ay8910_0_o),
    .prog_a(fls_prog_a), .prog_q(prog_q),
    .pr_i(fls_pr_i), .pr_o(pool_o),
    .rom_req(fls_rom_req), .rom_addr(fls_rom_addr), .rom_rdy(rom_ch_rdy[7:0]), .rom_q(rom_ch_q),
    .msm5232_0_i(fls_msm5232_0_i), .msm5232_0_o(msm5232_0_o),
    .ta7630_0_i(fls_ta7630_0_i), .ta7630_0_o(ta7630_0_o),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(fls_r), .video_g(fls_g), .video_b(fls_b),
    .video_hs(fls_hs), .video_vs(fls_vs), .video_hblank(fls_hb), .video_vblank(fls_vb),
    .audio_l(fls_audio_l), .audio_r(fls_audio_r),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(fls_hs_d), .hs_write(hs_write)
);

always_comb begin
    fls_lut_a  = '0;
    fls_lut2_a = '0;
end

// lkage board: lkage family, bygone (lkage.cpp); msisaac (msisaac.cpp)
lkg_board lkg
(
    .clk(clk),
    .reset(reset | variant != V_LKG),
    .pause(pause),
    .game_flags2(game_flags2),
    .ce_pix(lkg_ce),
    .in_ports(in_ports),
    .z80_0_i(lkg_z80_0_i), .z80_0_o(z80_0_o),
    .z80_1_i(lkg_z80_1_i), .z80_1_o(z80_1_o),
    .mc68705p3_0_i(lkg_mc68705p3_0_i), .mc68705p3_0_o(mc68705p3_0_o),
    .ay8910_0_i(lkg_ay8910_0_i), .ay8910_0_o(ay8910_0_o),
    .ay8910_1_i(lkg_ay8910_1_i), .ay8910_1_o(ay8910_1_o),
    .prog_a(lkg_prog_a), .prog_q(prog_q),
    .pr_i(lkg_pr_i), .pr_o(pool_o),
    .rom_req(lkg_rom_req), .rom_addr(lkg_rom_addr), .rom_rdy(rom_ch_rdy[15:0]), .rom_q(rom_ch_q),
    .ym2203_0_i(lkg_ym2203_0_i), .ym2203_0_o(ym2203_0_o),
    .ym2203_1_i(lkg_ym2203_1_i), .ym2203_1_o(ym2203_1_o),
    .msm5232_0_i(lkg_msm5232_0_i), .msm5232_0_o(msm5232_0_o),
    .ta7630_0_i(lkg_ta7630_0_i), .ta7630_0_o(ta7630_0_o),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(lkg_r), .video_g(lkg_g), .video_b(lkg_b),
    .video_hs(lkg_hs), .video_vs(lkg_vs), .video_hblank(lkg_hb), .video_vblank(lkg_vb),
    .audio_l(lkg_audio_l), .audio_r(lkg_audio_r),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(lkg_hs_d), .hs_write(hs_write)
);

always_comb begin
    lkg_lut_a  = '0;
    lkg_lut2_a = '0;
end

// wyvernf0 board: wyvernf0, wyvernf0a (wyvernf0.cpp)
wyv_board wyv
(
    .clk(clk),
    .reset(reset | variant != V_WYV),
    .pause(pause),
    .game_flags2(game_flags2),
    .ce_pix(wyv_ce),
    .in_ports(in_ports),
    .z80_0_i(wyv_z80_0_i), .z80_0_o(z80_0_o),
    .z80_1_i(wyv_z80_1_i), .z80_1_o(z80_1_o),
    .mc68705p3_0_i(wyv_mc68705p3_0_i), .mc68705p3_0_o(mc68705p3_0_o),
    .ay8910_0_i(wyv_ay8910_0_i), .ay8910_0_o(ay8910_0_o),
    .ay8910_1_i(wyv_ay8910_1_i), .ay8910_1_o(ay8910_1_o),
    .prog_a(wyv_prog_a), .prog_q(prog_q),
    .pr_i(wyv_pr_i), .pr_o(pool_o),
    .rom_req(wyv_rom_req), .rom_addr(wyv_rom_addr), .rom_rdy(rom_ch_rdy), .rom_q(rom_ch_q),
    .msm5232_0_i(wyv_msm5232_0_i), .msm5232_0_o(msm5232_0_o),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(wyv_r), .video_g(wyv_g), .video_b(wyv_b),
    .video_hs(wyv_hs), .video_vs(wyv_vs), .video_hblank(wyv_hb), .video_vblank(wyv_vb),
    .audio_l(wyv_audio_l), .audio_r(wyv_audio_r),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(wyv_hs_d), .hs_write(hs_write)
);

always_comb begin
    wyv_lut_a  = '0;
    wyv_lut2_a = '0;
end

// fortyl board: 40love, 40lovej, 40lovebl, fieldday, undoukai (40love.cpp)
ftl_board ftl
(
    .clk(clk),
    .reset(reset | variant != V_FTL),
    .pause(pause),
    .game_flags2(game_flags2),
    .ce_pix(ftl_ce),
    .in_ports(in_ports),
    .z80_0_i(ftl_z80_0_i), .z80_0_o(z80_0_o),
    .z80_1_i(ftl_z80_1_i), .z80_1_o(z80_1_o),
    .mc68705p3_0_i(ftl_mc68705p3_0_i), .mc68705p3_0_o(mc68705p3_0_o),
    .ay8910_0_i(ftl_ay8910_0_i), .ay8910_0_o(ay8910_0_o),
    .lut_a(ftl_lut_a), .lut_d(lut_d), .lut2_a(ftl_lut2_a), .lut2_d(lut2_d),
    .prog_a(ftl_prog_a), .prog_q(prog_q),
    .pr_i(ftl_pr_i), .pr_o(pool_o),
    .rom_req(ftl_rom_req), .rom_addr(ftl_rom_addr), .rom_rdy(rom_ch_rdy[7:0]), .rom_q(rom_ch_q),
    .msm5232_0_i(ftl_msm5232_0_i), .msm5232_0_o(msm5232_0_o),
    .ta7630_0_i(ftl_ta7630_0_i), .ta7630_0_o(ta7630_0_o),
    .mb14241_0_i(ftl_mb14241_0_i), .mb14241_0_o(mb14241_0_o),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(ftl_r), .video_g(ftl_g), .video_b(ftl_b),
    .video_hs(ftl_hs), .video_vs(ftl_vs), .video_hblank(ftl_hb), .video_vblank(ftl_vb),
    .audio_l(ftl_audio_l), .audio_r(ftl_audio_r),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(ftl_hs_d), .hs_write(hs_write)
);

// bigevglf board: bigevglf, bigevglfj (bigevglf.cpp)
bev_board bev
(
    .clk(clk),
    .reset(reset | variant != V_BEV),
    .pause(pause),
    .game_flags2(game_flags2),
    .ce_pix(bev_ce),
    .in_ports(in_ports), .trackball(analog[47:16]),
    .z80_0_i(bev_z80_0_i), .z80_0_o(z80_0_o),
    .z80_1_i(bev_z80_1_i), .z80_1_o(z80_1_o),
    .z80_2_i(bev_z80_2_i), .z80_2_o(z80_2_o),
    .mc68705p3_0_i(bev_mc68705p3_0_i), .mc68705p3_0_o(mc68705p3_0_o),
    .ay8910_0_i(bev_ay8910_0_i), .ay8910_0_o(ay8910_0_o),
    .prog_a(bev_prog_a), .prog_q(prog_q),
    .pr_i(bev_pr_i), .pr_o(pool_o),
    .rom_req(bev_rom_req), .rom_addr(bev_rom_addr), .rom_rdy(rom_ch_rdy), .rom_q(rom_ch_q),
    .fb_we(bev_fb_we), .fb_addr(bev_fb_addr), .fb_din(bev_fb_din), .fb_busy(ram_wbusy || variant != V_BEV),
    .msm5232_0_i(bev_msm5232_0_i), .msm5232_0_o(msm5232_0_o),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(bev_r), .video_g(bev_g), .video_b(bev_b),
    .video_hs(bev_hs), .video_vs(bev_vs), .video_hblank(bev_hb), .video_vblank(bev_vb),
    .audio_l(bev_audio_l), .audio_r(bev_audio_r),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(bev_hs_d), .hs_write(hs_write)
);

always_comb begin
    bev_lut_a  = '0;
    bev_lut2_a = '0;
end

// bev frame buffer (4 x 64K) in DDR3 above the index-0 image: index-0 byte address 0x100000 + plane x 0x10000 + offset
assign ram_we   = variant == V_BEV && bev_fb_we;
assign ram_addr = 25'h100000 + {7'd0, bev_fb_addr};
assign ram_din  = {8{bev_fb_din}};
assign ram_be   = 8'd1 << bev_fb_addr[2:0];

// buggychl board: buggychl, buggychlt (buggychl.cpp)
bug_board bug
(
    .clk(clk),
    .reset(reset | variant != V_BUG),
    .pause(pause),
    .game_flags2(game_flags2),
    .ce_pix(bug_ce),
    .in_ports(in_ports), .analog(analog[15:0]),
    .z80_0_i(bug_z80_0_i), .z80_0_o(z80_0_o),
    .z80_1_i(bug_z80_1_i), .z80_1_o(z80_1_o),
    .mc68705p3_0_i(bug_mc68705p3_0_i), .mc68705p3_0_o(mc68705p3_0_o),
    .ay8910_0_i(bug_ay8910_0_i), .ay8910_0_o(ay8910_0_o),
    .ay8910_1_i(bug_ay8910_1_i), .ay8910_1_o(ay8910_1_o),
    .lut_a(bug_lut_a), .lut_d(lut_d), .lut2_a(bug_lut2_a), .lut2_d(lut2_d),
    .prog_a(bug_prog_a), .prog_q(prog_q),
    .pr_i(bug_pr_i), .pr_o(pool_o),
    .rom_req(bug_rom_req), .rom_addr(bug_rom_addr), .rom_rdy(rom_ch_rdy), .rom_q(rom_ch_q),
    .msm5232_0_i(bug_msm5232_0_i), .msm5232_0_o(msm5232_0_o),
    .ta7630_0_i(bug_ta7630_0_i), .ta7630_0_o(ta7630_0_o),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(bug_r), .video_g(bug_g), .video_b(bug_b),
    .video_hs(bug_hs), .video_vs(bug_vs), .video_hblank(bug_hb), .video_vblank(bug_vb),
    .audio_l(bug_audio_l), .audio_r(bug_audio_r),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(bug_hs_d), .hs_write(hs_write)
);

// lsasquad board: lsasquad, storming, storminga, daikaiju (lsasquad.cpp)
lsa_board lsa
(
    .clk(clk),
    .reset(reset | variant != V_LSA),
    .pause(pause),
    .game_flags2(game_flags2),
    .ce_pix(lsa_ce),
    .in_ports(in_ports),
    .z80_0_i(lsa_z80_0_i), .z80_0_o(z80_0_o),
    .z80_1_i(lsa_z80_1_i), .z80_1_o(z80_1_o),
    .mc68705p3_0_i(lsa_mc68705p3_0_i), .mc68705p3_0_o(mc68705p3_0_o),
    .ay8910_0_i(lsa_ay8910_0_i), .ay8910_0_o(ay8910_0_o),
    .lut_a(lsa_lut_a), .lut_d(lut_d),
    .prog_a(lsa_prog_a), .prog_q(prog_q),
    .pr_i(lsa_pr_i), .pr_o(pool_o),
    .rom_req(lsa_rom_req), .rom_addr(lsa_rom_addr), .rom_rdy(rom_ch_rdy[15:0]), .rom_q(rom_ch_q),
    .ym2203_0_i(lsa_ym2203_0_i), .ym2203_0_o(ym2203_0_o),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(lsa_r), .video_g(lsa_g), .video_b(lsa_b),
    .video_hs(lsa_hs), .video_vs(lsa_vs), .video_hblank(lsa_hb), .video_vblank(lsa_vb),
    .audio_l(lsa_audio_l), .audio_r(lsa_audio_r),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(lsa_hs_d), .hs_write(hs_write)
);

always_comb lsa_lut2_a = '0;

// nycaptor board: nycaptor, colt, cyclshtg, bronx (nycaptor.cpp)
nyc_board nyc
(
    .clk(clk),
    .reset(reset | variant != V_NYC),
    .pause(pause),
    .game_flags2(game_flags2),
    .ce_pix(nyc_ce),
    .in_ports(in_ports), .gun(analog[63:48]),
    .z80_0_i(nyc_z80_0_i), .z80_0_o(z80_0_o),
    .z80_1_i(nyc_z80_1_i), .z80_1_o(z80_1_o),
    .z80_2_i(nyc_z80_2_i), .z80_2_o(z80_2_o),
    .mc68705p3_0_i(nyc_mc68705p3_0_i), .mc68705p3_0_o(mc68705p3_0_o),
    .ay8910_0_i(nyc_ay8910_0_i), .ay8910_0_o(ay8910_0_o),
    .ay8910_1_i(nyc_ay8910_1_i), .ay8910_1_o(ay8910_1_o),
    .prog_a(nyc_prog_a), .prog_q(prog_q),
    .pr_i(nyc_pr_i), .pr_o(pool_o),
    .rom_req(nyc_rom_req), .rom_addr(nyc_rom_addr), .rom_rdy(rom_ch_rdy[7:0]), .rom_q(rom_ch_q),
    .msm5232_0_i(nyc_msm5232_0_i), .msm5232_0_o(msm5232_0_o),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(nyc_r), .video_g(nyc_g), .video_b(nyc_b),
    .video_hs(nyc_hs), .video_vs(nyc_vs), .video_hblank(nyc_hb), .video_vblank(nyc_vb),
    .audio_l(nyc_audio_l), .audio_r(nyc_audio_r),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(nyc_hs_d), .hs_write(hs_write)
);

always_comb begin
    ce_pix = 1'b0; video_r = 8'd0; video_g = 8'd0; video_b = 8'd0;
    video_hs = 1'b0; video_vs = 1'b0; video_hblank = 1'b1; video_vblank = 1'b1;
    audio_l = 16'sd0; audio_r = 16'sd0; hs_data_out = 8'd0;
    case (variant)
        V_TC: begin
            ce_pix = tc_ce; video_r = tc_r; video_g = tc_g; video_b = tc_b;
            video_hs = tc_hs; video_vs = tc_vs; video_hblank = tc_hb; video_vblank = tc_vb;
            audio_l = tc_audio; audio_r = tc_audio; hs_data_out = tc_hs_d;
        end
        V_FLS: begin
            ce_pix = fls_ce; video_r = fls_r; video_g = fls_g; video_b = fls_b;
            video_hs = fls_hs; video_vs = fls_vs; video_hblank = fls_hb; video_vblank = fls_vb;
            audio_l = fls_audio_l; audio_r = fls_audio_r; hs_data_out = fls_hs_d;
        end
        V_LKG: begin
            ce_pix = lkg_ce; video_r = lkg_r; video_g = lkg_g; video_b = lkg_b;
            video_hs = lkg_hs; video_vs = lkg_vs; video_hblank = lkg_hb; video_vblank = lkg_vb;
            audio_l = lkg_audio_l; audio_r = lkg_audio_r; hs_data_out = lkg_hs_d;
        end
        V_WYV: begin
            ce_pix = wyv_ce; video_r = wyv_r; video_g = wyv_g; video_b = wyv_b;
            video_hs = wyv_hs; video_vs = wyv_vs; video_hblank = wyv_hb; video_vblank = wyv_vb;
            audio_l = wyv_audio_l; audio_r = wyv_audio_r; hs_data_out = wyv_hs_d;
        end
        V_FTL: begin
            ce_pix = ftl_ce; video_r = ftl_r; video_g = ftl_g; video_b = ftl_b;
            video_hs = ftl_hs; video_vs = ftl_vs; video_hblank = ftl_hb; video_vblank = ftl_vb;
            audio_l = ftl_audio_l; audio_r = ftl_audio_r; hs_data_out = ftl_hs_d;
        end
        V_BEV: begin
            ce_pix = bev_ce; video_r = bev_r; video_g = bev_g; video_b = bev_b;
            video_hs = bev_hs; video_vs = bev_vs; video_hblank = bev_hb; video_vblank = bev_vb;
            audio_l = bev_audio_l; audio_r = bev_audio_r; hs_data_out = bev_hs_d;
        end
        V_BUG: begin
            ce_pix = bug_ce; video_r = bug_r; video_g = bug_g; video_b = bug_b;
            video_hs = bug_hs; video_vs = bug_vs; video_hblank = bug_hb; video_vblank = bug_vb;
            audio_l = bug_audio_l; audio_r = bug_audio_r; hs_data_out = bug_hs_d;
        end
        V_LSA: begin
            ce_pix = lsa_ce; video_r = lsa_r; video_g = lsa_g; video_b = lsa_b;
            video_hs = lsa_hs; video_vs = lsa_vs; video_hblank = lsa_hb; video_vblank = lsa_vb;
            audio_l = lsa_audio_l; audio_r = lsa_audio_r; hs_data_out = lsa_hs_d;
        end
        V_NYC: begin
            ce_pix = nyc_ce; video_r = nyc_r; video_g = nyc_g; video_b = nyc_b;
            video_hs = nyc_hs; video_vs = nyc_vs; video_hblank = nyc_hb; video_vblank = nyc_vb;
            audio_l = nyc_audio_l; audio_r = nyc_audio_r; hs_data_out = nyc_hs_d;
        end
        default: ;
    endcase
end

endmodule
