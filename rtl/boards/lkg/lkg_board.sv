//============================================================================
//  lkg_board - Taito Legend of Kage board (lkage, lkagea, lkageb, lkagem, lkagebl1-4, bygone)
//  Copyright (C) 2026 Rodimus
//  Based on MAME lkage.cpp (Phil Stroffolino, BSD-3-Clause)
//  Based on MAME msisaac.cpp (Jarek Burczynski, GPL-2.0+)
//
//  game_flags2: 0 lkage (2 x YM2203, MCU), 1 lkagem (2 x YM2149, MSM5232, TA7630, MCU), 2 lkagebl (no MCU: the
//  bootleg's own MCU program is not dumped; its port reads 0xFF), 3 msisaac (main Z80 4 MHz, lkagem's sound and MCU
//  ports; 32 sprites F100-F17F; fixed layer banks / colours, F000 = bg2 text bank; no flip; visible x 0-255, lines
//  8-247; MCU EPROM = our reconstruction, tools/msisaac_mcu/).
//  Clock 48 MHz: main Z80 6 MHz (/8), sound Z80 4 MHz, YM2203 4 MHz, YM2149 / MSM5232 2 MHz, 68705 3 MHz (/16),
//  pixel 6 MHz, raster 384 x 262, visible x 16-255, lines 16-239.
//  Pools: z80_0 main, z80_1 sound, mc68705p3_0, ay8910_0 / _1 (lkagem). RAM blocks: 0 work RAM 2K (port B hiscore),
//  1 sound RAM, 2 / 3 line buffer (palette index bits 7-0 / {sprite mark, priority 2-0, index 9-8}), 4 tile RAM 3K
//  (text, foreground, background), 5 palette RAM 2K, 6 sprite RAM 96.
//  Program store (dispatcher block RAM, prog_a / prog_q): main 0000-dfff, sound 0000-bfff, no wait states.
//  ROM channels: 0 main CPU (unused: all main code is in the program store), 1 sound CPU (e000 socket), 2 data ROM, 3-6 / 7-10 tile slots A / B (the four plane quarters),
//  3-10 sprite row (left block quarters, right block quarters). Index 0: maincpu 0x00000, audiocpu 0x50000,
//  data 0x68000, gfx 0x78000.
//  Sound chip slots (chip_pool_pkg): ym2203_0 / _1 (lkage), msm5232_0 + ta7630_0 (lkagem; TA7630 channel 0 =
//  MSM5232 group 1, 1 = group 2, 2 = YM2149 0, 3 = YM2149 1).
//============================================================================

module lkg_board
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
    output chip_pool_pkg::mc68705p3_i_t mc68705p3_0_i,
    input  chip_pool_pkg::mc68705p3_o_t mc68705p3_0_o,
    output chip_pool_pkg::ay8910_i_t    ay8910_0_i,
    input  chip_pool_pkg::ay8910_o_t    ay8910_0_o,
    output chip_pool_pkg::ay8910_i_t    ay8910_1_i,
    input  chip_pool_pkg::ay8910_o_t    ay8910_1_o,

    output ram_pool_pkg::pram_i_t [9:0] pr_i,
    input  ram_pool_pkg::pram_o_t [9:0] pr_o,

    output logic [15:0]       rom_req,
    output logic [15:0][24:0] rom_addr,
    input  logic [15:0]       rom_rdy,
    input  logic [63:0]       rom_q,

    output logic [2:0][15:0]  prog_a,
    input  logic [2:0][7:0]   prog_q,

    output chip_pool_pkg::ym2203sv_i_t ym2203_0_i,
    input  chip_pool_pkg::ym2203sv_o_t ym2203_0_o,
    output chip_pool_pkg::ym2203sv_i_t ym2203_1_i,
    input  chip_pool_pkg::ym2203sv_o_t ym2203_1_o,
    output chip_pool_pkg::msm5232_i_t  msm5232_0_i,
    input  chip_pool_pkg::msm5232_o_t  msm5232_0_o,
    output chip_pool_pkg::ta7630_i_t   ta7630_0_i,
    input  chip_pool_pkg::ta7630_o_t   ta7630_0_o,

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

localparam logic [24:0] MAIN_BASE = 25'h00000;
localparam logic [24:0] SND_BASE  = 25'h50000;
localparam logic [24:0] DATA_BASE = 25'h68000;
localparam logic [24:0] GFX_BASE  = 25'h78000;

wire built   = game_flags2 <= 8'd3;
wire msmv    = game_flags2 == 8'd1;
wire msv     = game_flags2 == 8'd3;                   // msisaac
wire msnd    = msmv || msv;                           // lkagem's sound board and MCU ports
wire has_mcu = game_flags2 != 8'd2;
wire run_rst = reset || !built;

logic        mreq, sreq, dreq;
logic [24:0] maddr, saddr, daddr;
logic [10:3] vreq = 8'd0;
logic [24:0] va [3:10];
always_comb begin
    rom_req = {5'd0, vreq, dreq, sreq, mreq};
    rom_addr = '0;
    rom_addr[0] = maddr;
    rom_addr[1] = saddr;
    rom_addr[2] = daddr;
    for (int k = 3; k <= 10; k++) rom_addr[k] = va[k];
end

wire [7:0] dsw1  = in_ports[ 7: 0];
wire [7:0] dsw2  = in_ports[15: 8];
wire [7:0] dsw3  = in_ports[23:16];
wire [7:0] sys_p = in_ports[31:24];
wire [7:0] p1    = in_ports[39:32];
wire [7:0] p2    = in_ports[47:40];

/////////////////////////////  Clock enables  /////////////////////////////

logic [3:0] div16 = 4'd0;
logic [3:0] div12 = 4'd0;
logic [4:0] div24 = 5'd0;
logic [2:0] ph    = 3'd0;

always_ff @(posedge clk) begin
    div16 <= div16 + 4'd1;
    div12 <= (div12 == 4'd11) ? 4'd0 : div12 + 4'd1;
    div24 <= (div24 == 5'd23) ? 5'd0 : div24 + 5'd1;
    ph    <= ph + 3'd1;
end

wire ce6    = ph == 3'd3 && !pause;
wire ce4    = div12 == 4'd0 && !pause;
wire ce2    = div24 == 5'd0 && !pause;
wire ce_mcu = div16 == 4'd0 && !pause;
assign ce_pix = ph == 3'd7;

/////////////////////////////  Raster  /////////////////////////////

logic [8:0] hcnt = 9'd0;
logic [8:0] vcnt = 9'd0;

always_ff @(posedge clk) begin
    if (ce_pix) begin
        if (hcnt == 9'd383) begin
            hcnt <= 9'd0;
            vcnt <= (vcnt == 9'd261) ? 9'd0 : vcnt + 9'd1;
        end
        else hcnt <= hcnt + 9'd1;
    end
end

wire [8:0] hs_start = 9'd288 + {{5{h_adj[3]}}, h_adj};
wire [8:0] vs_start = 9'd250 + {{5{v_adj[3]}}, v_adj};
wire       hb_now   = msv ? hcnt[8] : hcnt < 9'd16 || hcnt[8];
wire       vb_now   = msv ? vcnt < 9'd8 || vcnt > 9'd247 : vcnt < 9'd16 || vcnt > 9'd239;
wire       hs_now   = hcnt >= hs_start && hcnt < hs_start + 9'd32;
wire       vs_now   = vcnt >= vs_start && vcnt < vs_start + 9'd4;
wire       line_start = ce_pix && hcnt == 9'd383;
wire       vblank_irq = line_start && vcnt == (msv ? 9'd247 : 9'd239);

/////////////////////////////  Main CPU  /////////////////////////////

wire [15:0] ma     = z80_0_o.a;
wire        m_mreq = !z80_0_o.mreq_n && z80_0_o.rfsh_n;
wire        m_rd   = m_mreq && !z80_0_o.rd_n;
wire        m_wr   = m_mreq && !z80_0_o.wr_n;
wire        m_iord = !z80_0_o.iorq_n && !z80_0_o.rd_n && z80_0_o.m1_n;
wire        m_ack  = !z80_0_o.m1_n && !z80_0_o.iorq_n;

logic m_wr_q = 1'b0, m_rd_q = 1'b0;
always_ff @(posedge clk) begin m_wr_q <= m_wr; m_rd_q <= m_rd; end
wire m_wr_stb = m_wr && !m_wr_q;
wire m_rd_stb = m_rd && !m_rd_q;

wire sel_rom  = ma < 16'hE000;
wire m_fix    = sel_rom;                      // program store (block RAM), no wait
wire sel_ram  = ma[15:11] == 5'b11100;
wire sel_pal  = ma[15:11] == 5'b11101;
wire sel_vreg = ma[15:2] == 14'h3C00;
wire sel_scrl = ma >= 16'hF0C0 && ma <= 16'hF0C5;
wire sel_spr  = msmv ? (ma[15:6] == 10'h3C4 || ma[15:5] == 11'h78B) : msv ? ma[15:7] == 9'h1E2 :
                ma >= 16'hF100 && ma <= 16'hF15F;
wire sel_vram = ma >= 16'hF400;
wire sel_mcud = has_mcu && (msnd ? ma == 16'hF0E0 : ma == 16'hF062);
wire sel_mcus = msnd ? ma == 16'hF0E1 : ma == 16'hF087;
wire sel_exr  = msmv && ma == 16'hF0A0;
wire sel_wdog = ma == 16'hF0A3;
wire [6:0] spr_wa = msmv ? (ma[6] ? {2'b10, ma[4:0]} : {1'b0, ma[5:0]}) : ma[6:0];

logic [7:0] vreg [0:3];
logic [7:0] scrl [0:5];
logic [7:0] exr_lo = 8'd0, exr_hi = 8'd0;

// data ROM: main CPU I/O reads 0x4000-0x7FFF (lkage), the f0a0 window (lkagem)
wire        d_rd   = (m_iord && ma[15:14] == 2'b01 && !msnd) || (m_rd && sel_exr);
wire [13:0] d_off  = msmv ? {exr_hi[5:0], exr_lo} : ma[13:0];
logic [7:0] d_q;
logic       d_wait_n;

taitoz80_romline data_rom
(
    .clk(clk), .reset(run_rst), .rd(d_rd), .addr(DATA_BASE + {11'd0, d_off}), .q(d_q),
    .wait_n(d_wait_n), .req(dreq), .req_addr(daddr), .rdy(rom_rdy[2]), .rdq(rom_q)
);

logic [7:0] m_rom_q;
logic       m_wait_n;

taitoz80_romline main_rom
(
    .clk(clk), .reset(run_rst), .rd(m_rd && sel_rom && !m_fix), .addr(MAIN_BASE + {9'd0, ma}), .q(m_rom_q),
    .wait_n(m_wait_n), .req(mreq), .req_addr(maddr), .rdy(rom_rdy[0]), .rdq(rom_q)
);

logic [7:0] mcu_latch, mcu_status, mcu_pa_in;
logic [3:0] mcu_pc_in;
logic       mcu_irq_n;

taitoz80_mcuhost mcuhost
(
    .clk(clk), .reset(run_rst || !has_mcu),
    .host_wr(m_wr_stb && sel_mcud), .host_rd(m_rd_stb && sel_mcud),
    .host_d(z80_0_o.dout), .mcu_latch(mcu_latch), .status(mcu_status),
    .pa_out(mc68705p3_0_o.pa_out), .pb_out(mc68705p3_0_o.pb_out), .pa_in(mcu_pa_in), .pc_in(mcu_pc_in),
    .irq_n(mcu_irq_n)
);

assign mc68705p3_0_i.reset    = run_rst || !has_mcu;
assign mc68705p3_0_i.ce_4m    = ce_mcu;
assign mc68705p3_0_i.irq_n    = mcu_irq_n;
assign mc68705p3_0_i.pa_in    = mcu_pa_in;
assign mc68705p3_0_i.pb_in    = 8'hFF;
assign mc68705p3_0_i.pc_in    = {4'hF, mcu_pc_in};     // P3: port C is bits 3:0
assign mc68705p3_0_i.rom_wr   = 1'b0;
assign mc68705p3_0_i.rom_addr = 12'd0;
assign mc68705p3_0_i.rom_data = 8'd0;
assign mc68705p3_0_i.pd_in    = 8'hFF;              // R3-only fields of the pool type: tied (P3)
assign mc68705p3_0_i.an_in    = 32'hFFFFFFFF;

logic [7:0] latch1 = 8'd0;
logic       pend1 = 1'b0;

logic [7:0] io_q;
always_comb begin
    io_q = 8'h00;
    case (ma)
        16'hF061: io_q = 8'hFF;
        16'hF080: io_q = dsw1;
        16'hF081: io_q = dsw2;
        16'hF082: io_q = dsw3;
        16'hF083: io_q = sys_p;
        16'hF084: io_q = p1;
        16'hF086: io_q = p2;
        default: ;
    endcase
    if (sel_mcud)      io_q = mcu_latch;
    else if (sel_mcus) io_q = has_mcu ? mcu_status : 8'hFF;
    if (!has_mcu && ma == 16'hF062) io_q = 8'hFF;
end

logic m_irq = 1'b0;
always_ff @(posedge clk) begin
    if (run_rst) m_irq <= 1'b0;
    else if (vblank_irq) m_irq <= 1'b1;
    else if (m_ack) m_irq <= 1'b0;
end

logic [7:0] m_di;
always_comb begin
    m_di = 8'h00;
    if (m_ack)          m_di = 8'hFF;
    else if (m_iord)    m_di = ma[15:14] == 2'b01 ? d_q : 8'h00;
    else if (sel_rom)   m_di = m_fix ? prog_q[0] : m_rom_q;
    else if (sel_ram)   m_di = pr_o[0].a_q;
    else if (sel_pal)   m_di = pr_o[5].a_q;
    else if (sel_vram)  m_di = pr_o[4].a_q;
    else if (sel_vreg)  m_di = vreg[ma[1:0]];
    else if (sel_scrl)  m_di = scrl[ma[2:0]];
    else if (sel_exr)   m_di = d_q;
    else                m_di = io_q;
end

// watchdog: 128 frames without an f0a3 access reset the board (frozen while paused)
logic [7:0] wdog = 8'd0;
logic       wd_rst = 1'b0;
wire        m_rst = run_rst || wd_rst;
always_ff @(posedge clk) begin
    wd_rst <= 1'b0;
    if (run_rst || (sel_wdog && (m_rd_stb || m_wr_stb))) wdog <= 8'd0;
    else if (vblank_irq && !pause) begin
        if (wdog == 8'd127) begin wdog <= 8'd0; wd_rst <= 1'b1; end
        else wdog <= wdog + 8'd1;
    end
end

assign z80_0_i.reset_n = !m_rst;
assign z80_0_i.ce      = msv ? ce4 : ce6;
assign z80_0_i.wait_n  = m_wait_n && d_wait_n;
assign z80_0_i.int_n   = !m_irq;
assign z80_0_i.nmi_n   = 1'b1;
assign z80_0_i.di      = m_di;

always_ff @(posedge clk) begin
    if (m_rst) begin
        for (int k = 0; k < 4; k++) vreg[k] <= 8'd0;
        for (int k = 0; k < 6; k++) scrl[k] <= 8'd0;
        exr_lo <= 8'd0; exr_hi <= 8'd0;
    end
    else if (m_wr_stb) begin
        if (sel_vreg) vreg[ma[1:0]] <= z80_0_o.dout;
        if (sel_scrl) scrl[ma[2:0]] <= z80_0_o.dout;
        if (msmv && ma == 16'hF0A0) exr_lo <= z80_0_o.dout;
        if (msmv && ma == 16'hF0A1) exr_hi <= z80_0_o.dout;
    end
end

/////////////////////////////  Sound CPU  /////////////////////////////

wire [15:0] sa     = z80_1_o.a;
wire        s_mreq = !z80_1_o.mreq_n && z80_1_o.rfsh_n;
wire        s_rd   = s_mreq && !z80_1_o.rd_n;
wire        s_wr   = s_mreq && !z80_1_o.wr_n;
wire        s_ack  = !z80_1_o.m1_n && !z80_1_o.iorq_n;

logic s_wr_q = 1'b0, s_rd_q = 1'b0;
always_ff @(posedge clk) begin s_wr_q <= s_wr; s_rd_q <= s_rd; end
wire s_wr_stb = s_wr && !s_wr_q;
wire s_rd_stb = s_rd && !s_rd_q;

// lkage: 0000-7fff ROM, 8000 RAM, 9000 / a000 YM2203, b000 latch, b001 / b002 NMI on / off
// lkagem: 0000-3fff ROM, 4000 RAM, 8000 / 8002 YM2149, 8010 MSM5232, 8020 volume, c000 latch, c001 / c002 NMI
wire s_sel_rom = msnd ? (sa[15:14] == 2'b00 || sa[15:12] == 4'hE) : (!sa[15] || sa[15:12] == 4'hE);
wire s_fix     = s_sel_rom && sa[15:14] != 2'b11;   // program store; e000 (empty socket) via DDR3
assign prog_a = {16'd0, sa, ma};
wire s_sel_ram = msnd ? sa[15:11] == 5'b01000 : sa[15:11] == 5'b10000;
wire s_sel_y1  = !msnd && sa[15:1] == 15'h4800;
wire s_sel_y2  = !msnd && sa[15:1] == 15'h5000;
wire s_sel_lat = msnd ? sa == 16'hC000 : sa == 16'hB000;
wire s_sel_nme = msnd ? sa == 16'hC001 : sa == 16'hB001;
wire s_sel_nmd = msnd ? sa == 16'hC002 : sa == 16'hB002;
wire s_sel_ay0 = msnd && sa[15:1] == 15'h4000;
wire s_sel_ay1 = msnd && sa[15:1] == 15'h4001;
wire s_sel_msm = msnd && sa[15:4] == 12'h801 && sa[3:0] <= 4'hD;
wire s_sel_vol = msnd && sa == 16'h8020;

logic [7:0] s_rom_q;
logic       s_wait_n;

taitoz80_romline snd_rom
(
    .clk(clk), .reset(run_rst), .rd(s_rd && s_sel_rom && !s_fix), .addr(SND_BASE + {9'd0, sa}), .q(s_rom_q),
    .wait_n(s_wait_n), .req(sreq), .req_addr(saddr), .rdy(rom_rdy[1]), .rdq(rom_q)
);

logic [19:0] tmr = 20'd0;
logic        s_irq = 1'b0, nmi_en = 1'b0;

always_ff @(posedge clk) begin
    if (run_rst) begin
        tmr <= 20'd0; s_irq <= 1'b0; nmi_en <= 1'b0; latch1 <= 8'd0; pend1 <= 1'b0;
    end
    else begin
        if (!pause) tmr <= (tmr == 20'd799999) ? 20'd0 : tmr + 20'd1;
        if (msnd && !pause && tmr == 20'd799999) s_irq <= 1'b1;
        else if (s_ack) s_irq <= 1'b0;
        if (s_wr_stb && s_sel_nme) nmi_en <= 1'b1;
        if (s_wr_stb && s_sel_nmd) nmi_en <= 1'b0;
        if (m_wr_stb && ma == 16'hF060) begin latch1 <= z80_0_o.dout; pend1 <= 1'b1; end
        if (s_rd_stb && s_sel_lat) pend1 <= 1'b0;
    end
end

logic [7:0] s_di;
always_comb begin
    s_di = 8'h00;
    if (s_ack)          s_di = 8'hFF;
    else if (s_sel_rom) s_di = s_fix ? prog_q[1] : s_rom_q;
    else if (s_sel_ram) s_di = pr_o[1].a_q;
    else if (s_sel_y1)  s_di = ym2203_0_o.dout;
    else if (s_sel_y2)  s_di = ym2203_1_o.dout;
    else if (s_sel_lat) s_di = latch1;
end

assign z80_1_i.reset_n = !m_rst;
assign z80_1_i.ce      = ce4;
assign z80_1_i.wait_n  = s_wait_n;
assign z80_1_i.int_n   = msnd ? !s_irq : ym2203_0_o.irq_n;
assign z80_1_i.nmi_n   = !(pend1 && nmi_en);
assign z80_1_i.di      = s_di;

// YM2203 x 2 (lkage)
wire y1_bus = (s_wr || s_rd) && s_sel_y1;
wire y2_bus = (s_wr || s_rd) && s_sel_y2;

assign ym2203_0_i.rst    = run_rst || msnd;
assign ym2203_0_i.ce     = ce4;
assign ym2203_0_i.ic_n   = 1'b1;
assign ym2203_0_i.cs_n   = !y1_bus;
assign ym2203_0_i.we_n   = !s_wr;
assign ym2203_0_i.rd_n   = !s_rd;
assign ym2203_0_i.a0     = sa[0];
assign ym2203_0_i.din    = z80_1_o.dout;
assign ym2203_0_i.ioa_in = 8'hFF;
assign ym2203_0_i.iob_in = 8'hFF;

assign ym2203_1_i.rst    = run_rst || msnd;
assign ym2203_1_i.ce     = ce4;
assign ym2203_1_i.ic_n   = 1'b1;
assign ym2203_1_i.cs_n   = !y2_bus;
assign ym2203_1_i.we_n   = !s_wr;
assign ym2203_1_i.rd_n   = !s_rd;
assign ym2203_1_i.a0     = sa[0];
assign ym2203_1_i.din    = z80_1_o.dout;
assign ym2203_1_i.ioa_in = 8'hFF;
assign ym2203_1_i.iob_in = 8'hFF;

// YM2149 x 2, MSM5232, TA7630 (lkagem)
wire ay0_wr = s_wr_stb && s_sel_ay0;
wire ay1_wr = s_wr_stb && s_sel_ay1;

assign ay8910_0_i.rst    = run_rst || !msnd;
assign ay8910_0_i.ce     = ce2;
assign ay8910_0_i.sel    = 1'b1;
assign ay8910_0_i.bdir   = ay0_wr;
assign ay8910_0_i.bc2    = 1'b1;
assign ay8910_0_i.bc1    = ay0_wr && !sa[0];
assign ay8910_0_i.din    = z80_1_o.dout;
assign ay8910_0_i.ioa_in = 8'hFF;
assign ay8910_0_i.iob_in = 8'hFF;
assign ay8910_0_i.ym     = 1'b1;

assign ay8910_1_i.rst    = run_rst || !msnd;
assign ay8910_1_i.ce     = ce2;
assign ay8910_1_i.sel    = 1'b1;
assign ay8910_1_i.bdir   = ay1_wr;
assign ay8910_1_i.bc2    = 1'b1;
assign ay8910_1_i.bc1    = ay1_wr && !sa[0];
assign ay8910_1_i.din    = z80_1_o.dout;
assign ay8910_1_i.ioa_in = 8'hFF;
assign ay8910_1_i.iob_in = 8'hFF;
assign ay8910_1_i.ym     = 1'b1;

wire msm_bus = s_wr && s_sel_msm;
assign msm5232_0_i.rst    = run_rst || !msnd;
assign msm5232_0_i.ce     = ce2;
assign msm5232_0_i.sreset = 1'b0;
assign msm5232_0_i.cs_n   = !msm_bus;
assign msm5232_0_i.wr_n   = !msm_bus;
assign msm5232_0_i.a      = sa[3:0];
assign msm5232_0_i.din    = z80_1_o.dout;

logic [3:0] vol0 = 4'd15, vol1 = 4'd15, vol_a0 = 4'd15, vol_a1 = 4'd15;
always_ff @(posedge clk) begin
    if (run_rst) begin vol0 <= 4'd15; vol1 <= 4'd15; vol_a0 <= 4'd15; vol_a1 <= 4'd15; end
    else begin
        if (s_wr_stb && s_sel_vol) begin vol0 <= z80_1_o.dout[3:0]; vol1 <= z80_1_o.dout[7:4]; end
        if (ay8910_0_o.ioa_wr) vol_a0 <= ay8910_0_o.ioa_out[7:4];
        if (ay8910_1_o.ioa_wr) vol_a1 <= ay8910_1_o.ioa_out[7:4];
    end
end

wire signed [17:0] msm_g1 = $signed(msm5232_0_o.g1_2) + $signed(msm5232_0_o.g1_4) + $signed(msm5232_0_o.g1_8)
                          + $signed(msm5232_0_o.g1_16);
wire signed [17:0] msm_g2 = $signed(msm5232_0_o.g2_2) + $signed(msm5232_0_o.g2_4) + $signed(msm5232_0_o.g2_8)
                          + $signed(msm5232_0_o.g2_16);

assign ta7630_0_i.rst    = run_rst || !msnd;
assign ta7630_0_i.vol    = {vol_a1, vol_a0, vol1, vol0};
assign ta7630_0_i.snd_in = {ay8910_1_o.mix, ay8910_0_o.mix, msm_g2, msm_g1};

// lkage: YM2203 SSG x 0.15 each channel, FM x 0.40; lkagem: MSM5232 x 1.0, YM2149 x 0.2 (1.0 = 32768)
logic signed [19:0] mix_sum;
logic signed [23:0] p_ssg, p_fm, p_ay;
always_comb begin
    p_ssg = ($signed({1'b0, ym2203_0_o.ssg_a}) + $signed({1'b0, ym2203_0_o.ssg_b}) + $signed({1'b0, ym2203_0_o.ssg_c})
           + $signed({1'b0, ym2203_1_o.ssg_a}) + $signed({1'b0, ym2203_1_o.ssg_b}) + $signed({1'b0, ym2203_1_o.ssg_c}))
           * 24'sd19;
    p_fm  = ($signed(ym2203_0_o.fm) + $signed(ym2203_1_o.fm)) * 24'sd51;
    p_ay  = ($signed(ta7630_0_o.snd_out[53:36]) + $signed(ta7630_0_o.snd_out[71:54])) * 24'sd26;
    if (msnd) mix_sum = $signed(ta7630_0_o.snd_out[17:0]) + $signed(ta7630_0_o.snd_out[35:18]) + $signed(p_ay[23:7]);
    else      mix_sum = $signed(p_ssg[23:7]) + $signed(p_fm[23:7]);
end

always_ff @(posedge clk) begin
    if (mix_sum > 20'sd32767)       audio_l <= 16'sd32767;
    else if (mix_sum < -20'sd32768) audio_l <= -16'sd32768;
    else                            audio_l <= mix_sum[15:0];
end
assign audio_r = audio_l;

/////////////////////////////  RAM pool  /////////////////////////////

logic       lb_we2, lb_we3;
logic [8:0] lb_wa;
logic [7:0] lb_wd2, lb_wd3;
wire  [7:0] dx  = crt_flip ? (msv ? 8'd255 : 8'd15) - hcnt[7:0] : hcnt[7:0];   // mirror inside x 16-255 (msisaac 0-255)
wire  [8:0] lb_ra = {vcnt[0], dx};

logic [11:0] vr4_a;
logic  [6:0] vr6_a;
logic [10:0] pal_ra;

always_comb begin
    pr_i = '0;
    pr_i[0].a_addr = {5'd0, ma[10:0]};
    pr_i[0].a_d    = z80_0_o.dout;
    pr_i[0].a_we   = m_wr && sel_ram;
    pr_i[0].b_addr = {5'd0, hs_address[10:0]};
    pr_i[0].b_d    = hs_data_in;
    pr_i[0].b_we   = hs_write && hs_address[15:11] == 5'b11100;

    pr_i[1].a_addr = {5'd0, sa[10:0]};
    pr_i[1].a_d    = z80_1_o.dout;
    pr_i[1].a_we   = s_wr && s_sel_ram;

    pr_i[2].a_addr = {7'd0, lb_ra};
    pr_i[2].b_addr = {7'd0, lb_wa};
    pr_i[2].b_d    = lb_wd2;
    pr_i[2].b_we   = lb_we2;
    pr_i[3].a_addr = {7'd0, lb_ra};
    pr_i[3].b_addr = {7'd0, lb_wa};
    pr_i[3].b_d    = lb_wd3;
    pr_i[3].b_we   = lb_we3;

    if (pause) begin
        pr_i[4].a_addr = {4'd0, hs_address[11:0] - 12'h400};
        pr_i[4].a_d    = hs_data_in;
        pr_i[4].a_we   = hs_write && hs_address >= 16'hF400;
    end
    else begin
        pr_i[4].a_addr = {4'd0, ma[11:0] - 12'h400};
        pr_i[4].a_d    = z80_0_o.dout;
        pr_i[4].a_we   = m_wr && sel_vram;
    end
    pr_i[4].b_addr = {4'd0, vr4_a};

    pr_i[5].a_addr = {5'd0, ma[10:0]};
    pr_i[5].a_d    = z80_0_o.dout;
    pr_i[5].a_we   = m_wr && sel_pal;
    pr_i[5].b_addr = {5'd0, pal_ra};

    pr_i[6].a_addr = {9'd0, spr_wa};
    pr_i[6].a_d    = z80_0_o.dout;
    pr_i[6].a_we   = m_wr && sel_spr;
    pr_i[6].b_addr = {9'd0, vr6_a};
end

assign hs_data_out = hs_address >= 16'hF400 ? pr_o[4].a_q : pr_o[0].b_q;

/////////////////////////////  Line renderer  /////////////////////////////
// During line V the renderer builds line V + 1 (mirrored for CRT flip) in the other half of the line buffer:
// background (opaque; when off the line is filled with its palette's pen 0), foreground and text (pen 0
// transparent), each writing its priority (background 1, foreground 2 or 4, text 4), then the sprites in RAM order:
// the first sprite on a pixel claims it; attribute bit 7 = hidden behind priority >= 2, else behind priority 4.

logic [8:0] rv = 9'd0;
wire  [8:0] rv_next = (vcnt >= 9'd260) ? vcnt - 9'd260 : vcnt + 9'd2;
always_ff @(posedge clk) if (line_start) rv <= rv_next;
wire  [7:0] ry      = crt_flip ? 8'd255 - rv[7:0] : rv[7:0];
wire        rv_vis  = msv ? rv_next >= 9'd8 && rv_next <= 9'd247 : rv_next >= 9'd16 && rv_next <= 9'd239;

wire flip_x = !msv && !vreg[2][0];
wire flip_y = !msv && !vreg[2][1];

typedef struct packed {
    logic        spr;
    logic        rev;
    logic        wide;
    logic        wrap;      // x wraps at 256 (tile layers)
    logic        trans;     // pen 0 transparent
    logic        sbit;      // sprite attribute bit 7
    logic  [2:0] pri;
    logic  [8:0] x;
    logic  [9:0] base;
    logic [63:0] pens;
} item_t;

item_t      nxt, cur;
logic       nxt_v = 1'b0, cur_v = 1'b0;
logic [3:0] wi;
logic       wph = 1'b0;

wire [3:0] wlen = cur.wide ? 4'd15 : 4'd7;
wire [3:0] pidx = cur.rev ? wlen - wi : wi;
wire [3:0] pen  = cur.pens[{pidx, 2'b00} +: 4];
wire [8:0] wxf  = cur.x + {5'd0, wi};
wire [8:0] wx   = cur.wrap ? {1'b0, wxf[7:0]} : wxf;

wire [7:0] old3    = pr_o[3].b_q;
wire       covered = old3[4] || (cur.sbit && old3[3]);
wire       claimed = old3[5];
wire       opaque  = !(cur.trans && pen == 4'd0);
wire       spr_pix = cur_v && cur.spr && opaque && !wx[8];

always_comb begin
    lb_wa  = {rv[0], wx[7:0]};
    lb_we2 = 1'b0;
    lb_we3 = 1'b0;
    lb_wd2 = cur.base[7:0] | {4'd0, pen};
    lb_wd3 = {2'b00, 1'b0, cur.pri, cur.base[9:8]};
    if (cur_v && !cur.spr && opaque && !wx[8]) begin
        lb_we2 = 1'b1;
        lb_we3 = 1'b1;
    end
    else if (spr_pix && wph && !claimed) begin
        lb_we3 = 1'b1;
        lb_wd3 = {2'b00, 1'b1, old3[4:2], covered ? old3[1:0] : 2'b00};
        lb_we2 = !covered;
    end
end

wire step = !cur_v || !spr_pix || wph;
wire take = !cur_v || (wi == wlen && step);

always_ff @(posedge clk) begin
    if (line_start) begin
        cur_v <= 1'b0; wi <= 4'd0; wph <= 1'b0;
    end
    else if (take) begin
        cur_v <= nxt_v; cur <= nxt; wi <= 4'd0; wph <= 1'b0;
    end
    else if (step) begin
        wi <= wi + 4'd1; wph <= 1'b0;
    end
    else wph <= 1'b1;
end

// tile slots A (channels 3-6) and B (7-10): code read and request on the issue side, item on the completion side
typedef enum logic [4:0] {
    P_IDLE, P_FILL, P_L_SETUP, P_T_ISSUE, P_T_CODE, P_T_CODE2, P_T_NEXT,
    P_S_B0, P_S_B1, P_S_B2, P_S_B3, P_S_TEST, P_S_REQ, P_S_WAIT, P_DONE, P_DRAIN
} pstate_t;

pstate_t     ps = P_IDLE, drain_to = P_IDLE;
logic  [1:0] layer;            // 0 background, 1 foreground, 2 text
logic  [5:0] k_iss, k_cmp;     // tile columns issued / completed in this layer
logic  [7:0] ty;
logic  [1:0] slot_busy;
logic  [7:0] slot_x [0:1];
logic  [3:0] slot_got [0:1];
logic [63:0] slot_w [0:1][0:3];
logic  [6:0] sk;
logic  [7:0] sb0, sb1, sb2;
logic  [3:0] srow;
logic        sfx;
logic  [8:0] sxs;
logic  [7:0] sgot;
logic [63:0] sw [0:7];
logic        nxt_push;
item_t       nxt_new;

// layer parameters
wire  [7:0] l_sx   = layer == 2'd0 ? scrl[4] : layer == 2'd1 ? scrl[2] : scrl[0];
wire  [7:0] l_sy   = layer == 2'd0 ? scrl[5] : layer == 2'd1 ? scrl[3] : scrl[1];
wire  [7:0] l_dx   = msv ? (layer == 2'd0 ? 8'd11 : layer == 2'd1 ? 8'd13 : 8'd9)    // msisaac scroll x offsets: bg 11, bg2 13, fg 9
                   : layer == 2'd0 ? 8'd5 : layer == 2'd1 ? 8'd3 : 8'd1;      // -dx
wire  [7:0] l_dxf  = layer == 2'd0 ? 8'd27 : layer == 2'd1 ? 8'd25 : 8'd23;   // dx when flipped
wire  [9:0] l_pal  = (layer == 2'd0 ? 10'h300 : layer == 2'd1 ? 10'h200 : 10'h100) + (msv ? 10'd0 : {2'b00, vreg[1][7:4], 4'd0});
wire  [2:0] l_pri  = layer == 2'd0 ? 3'd1 : layer == 2'd1 ? (msv || vreg[1][1] ? 3'd2 : 3'd4) : 3'd4;
wire        l_on   = msv || (layer == 2'd0 ? vreg[2][6] : layer == 2'd1 ? vreg[2][5] : vreg[2][4]);
wire  [7:0] l_ty   = flip_y ? 8'd255 - (ry - l_sy) : ry + l_sy;
wire  [7:0] l_val  = 8'd16 - l_dxf + l_sx;                                     // flipped x offset
wire  [7:0] l_tile = pr_o[4].b_q;
// msisaac: bg = gfx2 char 0x100 + n (combined 0x500 + n), bg2 = gfx1 / gfx2 by F000 bit 3, fg = gfx1 char n
wire [10:0] l_code = msv ? (layer == 2'd0 ? 11'h500 + {3'd0, l_tile} : layer == 2'd1 ? {vreg[0][3], 2'b00, l_tile}
                                                                                     : {3'd0, l_tile})
                   : layer == 2'd0 ? {3'd0, l_tile} + (vreg[1][3] ? 11'h500 : 11'h100)
                   : layer == 2'd1 ? {2'b00, vreg[0][2], l_tile}
                   : {vreg[0][1], 2'b00, l_tile};
wire  [4:0] col_i  = k_iss[4:0];
wire  [7:0] x_of   = flip_x ? l_val + 8'd248 - {col_i, 3'b000} : {col_i, 3'b000} - (l_sx + l_dx);

function automatic logic [31:0] row8(input logic [63:0] q0, input logic [63:0] q1, input logic [63:0] q2,
                                     input logic [63:0] q3, input logic [2:0] r);
    logic [7:0] b0, b1, b2, b3;
    b0 = q0[{r, 3'b000} +: 8]; b1 = q1[{r, 3'b000} +: 8]; b2 = q2[{r, 3'b000} +: 8]; b3 = q3[{r, 3'b000} +: 8];
    for (int i = 0; i < 8; i++) row8[4 * i +: 4] = {b1[i], b0[i], b3[i], b2[i]};
endfunction

wire        cslot = k_cmp[0];
wire        islot = k_iss[0];

// sprite fields
wire        s_h2   = sb2[3];
wire  [8:0] s_sx   = flip_x ? {1'b0, 8'd0 - sb0} + {1'b0, msmv ? 8'd252 : 8'd242} :
                     {1'b0, sb0 + (msmv ? 8'd8 : msv ? 8'd0 : 8'd242)};
wire  [9:0] s_syn  = 10'd255 - (s_h2 ? 10'd32 : 10'd16) - {2'b00, sb1};
wire  [9:0] s_sy   = flip_y ? 10'd254 - (s_h2 ? 10'd32 : 10'd16) - s_syn : s_syn;
wire  [9:0] s_dy   = {2'b00, ry} - s_sy;
wire        s_fy   = sb2[1] ^ flip_y;
wire  [8:0] s_num0 = {sb2[2], pr_o[6].b_q} ^ {8'd0, s_h2 && !s_fy};
wire  [8:0] s_num  = s_num0 ^ {8'd0, s_dy[4]};
wire  [3:0] s_r    = s_fy ? 4'd15 - s_dy[3:0] : s_dy[3:0];

always_ff @(posedge clk) begin
    nxt_push = 1'b0;
    nxt_new  = nxt;
    if (take) nxt_v <= 1'b0;

    // tile completion (either slot, in order)
    if (layer != 2'd3 && slot_busy[cslot] && slot_got[cslot] == 4'b1111 && (!nxt_v || take) && ps != P_FILL) begin
        nxt_new.spr   = 1'b0;
        nxt_new.rev   = flip_x;
        nxt_new.wide  = 1'b0;
        nxt_new.wrap  = 1'b1;
        nxt_new.trans = layer != 2'd0;
        nxt_new.sbit  = 1'b0;
        nxt_new.pri   = l_pri;
        nxt_new.x     = {1'b0, slot_x[cslot]};
        nxt_new.base  = l_pal;
        nxt_new.pens  = {32'd0, row8(slot_w[cslot][0], slot_w[cslot][1], slot_w[cslot][2], slot_w[cslot][3],
                                     ty[2:0])};
        nxt_push = 1'b1;
        slot_busy[cslot] <= 1'b0;
        k_cmp <= k_cmp + 6'd1;
    end
    for (int s = 0; s < 2; s++)
        for (int q = 0; q < 4; q++)
            if (rom_rdy[3 + 4 * s + q] && ps != P_S_WAIT && ps != P_DRAIN) begin
                slot_w[s][q] <= rom_q;
                slot_got[s][q] <= 1'b1;
                vreq[3 + 4 * s + q] <= 1'b0;
            end

    case (ps)
        P_IDLE: ;
        P_FILL: begin
            // background off: fill with its pen 0
            nxt_new.spr = 1'b0; nxt_new.rev = 1'b0; nxt_new.wide = 1'b1; nxt_new.wrap = 1'b1;
            nxt_new.trans = 1'b0; nxt_new.sbit = 1'b0; nxt_new.pri = 3'd0; nxt_new.base = l_pal;
            nxt_new.pens = 64'd0;
            if (!nxt_v || take) begin
                nxt_new.x = {1'b0, k_iss[3:0], 4'd0};
                nxt_push = 1'b1;
                k_iss <= k_iss + 6'd1;
                if (k_iss == 6'd15) begin layer <= 2'd1; ps <= P_L_SETUP; end
            end
        end
        P_L_SETUP: begin
            ty    <= l_ty;
            k_iss <= 6'd0;
            k_cmp <= 6'd0;
            if (!l_on) begin
                if (layer == 2'd0) begin k_iss <= 6'd0; ps <= P_FILL; end
                else if (layer == 2'd2) begin layer <= 2'd3; sk <= 7'd0; ps <= P_S_B0; end
                else layer <= layer + 2'd1;
            end
            else ps <= P_T_ISSUE;
        end
        P_T_ISSUE: begin
            if (k_iss == 6'd32) begin
                if (k_cmp == 6'd32) begin
                    if (layer == 2'd2) begin layer <= 2'd3; sk <= 7'd0; ps <= P_S_B0; end
                    else begin layer <= layer + 2'd1; ps <= P_L_SETUP; end
                end
            end
            else if (!slot_busy[islot]) begin
                vr4_a <= {layer == 2'd0 ? 2'd2 : layer == 2'd1 ? 2'd1 : 2'd0, ty[7:3], col_i};
                ps <= P_T_CODE;
            end
        end
        P_T_CODE: ps <= P_T_CODE2;
        P_T_CODE2: begin
            for (int q = 0; q < 4; q++) begin
                va[3 + 4 * islot + q] <= GFX_BASE + {q[1:0], 14'd0} + {11'd0, l_code, 3'b000};
                vreq[3 + 4 * islot + q] <= 1'b1;
            end
            slot_busy[islot] <= 1'b1;
            slot_got[islot]  <= 4'd0;
            slot_x[islot]    <= x_of;
            k_iss <= k_iss + 6'd1;
            ps <= P_T_ISSUE;
        end

        // sprites, RAM order 0..23 (msisaac 0..31)
        P_S_B0: begin vr6_a <= {sk[4:0], 2'b00}; ps <= P_S_B1; end
        P_S_B1: begin vr6_a <= {sk[4:0], 2'b01}; ps <= P_S_B2; end
        P_S_B2: begin vr6_a <= {sk[4:0], 2'b10}; sb0 <= pr_o[6].b_q; ps <= P_S_B3; end
        P_S_B3: begin vr6_a <= {sk[4:0], 2'b11}; sb1 <= pr_o[6].b_q; ps <= P_S_TEST; end
        P_S_TEST: begin
            sb2 <= pr_o[6].b_q;
            ps  <= P_S_REQ;
        end
        P_S_REQ: begin
            // sb2 = attribute, q = code
            if ((msv || vreg[2][7]) && s_dy < (s_h2 ? 10'd32 : 10'd16)) begin
                srow <= s_r;
                sfx  <= sb2[0] ^ flip_x;
                sxs  <= {1'b0, s_sx[7:0]};
                for (int q = 0; q < 4; q++) begin
                    va[3 + q] <= GFX_BASE + {q[1:0], 14'd0} + {11'd0, s_num, s_r[3], 4'd0};
                    va[7 + q] <= GFX_BASE + {q[1:0], 14'd0} + {11'd0, s_num, s_r[3], 4'd8};
                end
                vreq <= 8'hFF;
                sgot <= 8'd0;
                ps   <= P_S_WAIT;
            end
            else if (sk == (msv ? 7'd31 : 7'd23)) ps <= P_DONE;
            else begin sk <= sk + 7'd1; ps <= P_S_B0; end
        end
        P_S_WAIT: begin
            for (int k = 0; k < 8; k++) if (rom_rdy[3 + k]) begin sw[k] <= rom_q; sgot[k] <= 1'b1; vreq[3 + k] <= 1'b0; end
            if (sgot == 8'hFF && (!nxt_v || take)) begin
                nxt_new.spr   = 1'b1;
                nxt_new.rev   = sfx;
                nxt_new.wide  = 1'b1;
                nxt_new.wrap  = 1'b0;
                nxt_new.trans = 1'b1;
                nxt_new.sbit  = sb2[7] && !msv;               // msisaac: bit 7 is colour
                nxt_new.pri   = 3'd0;
                nxt_new.x     = {1'b0, sxs[7:0]};
                nxt_new.base  = {2'b00, sb2[7] && msv, sb2[6:4], 4'd0};
                nxt_new.pens  = {row8(sw[4], sw[5], sw[6], sw[7], srow[2:0]), row8(sw[0], sw[1], sw[2], sw[3], srow[2:0])};
                nxt_push = 1'b1;
                if (sk == (msv ? 7'd31 : 7'd23)) ps <= P_DONE;
                else begin sk <= sk + 7'd1; ps <= P_S_B0; end
            end
        end
        P_DONE: ;
        P_DRAIN: begin
            if (vreq == 8'd0 || vreq == (rom_rdy[10:3] & vreq)) ps <= drain_to;
            vreq <= vreq & ~rom_rdy[10:3];
        end
        default: ps <= P_IDLE;
    endcase

    if (nxt_push) begin nxt <= nxt_new; nxt_v <= 1'b1; end

    if (run_rst) begin
        nxt_v <= 1'b0; vreq <= 8'd0; ps <= P_IDLE; slot_busy <= 2'b00; layer <= 2'd3;
    end
    else if (line_start) begin
        nxt_v     <= 1'b0;
        slot_busy <= 2'b00;
        layer     <= 2'd0;
        drain_to  <= rv_vis ? P_L_SETUP : P_IDLE;
        ps        <= (vreq != 8'd0) ? P_DRAIN : rv_vis ? P_L_SETUP : P_IDLE;
    end
end

/////////////////////////////  Display  /////////////////////////////
// pixel = 8 clocks: line buffer at ph 0, palette RAM even byte at ph 1, odd byte at ph 2 (xRGB 444)

wire [9:0] lb_q = {pr_o[3].a_q[1:0], pr_o[2].a_q};
logic [7:0] pal_b0;
logic [3:0] cr, cg, cb;

always_comb pal_ra = (ph == 3'd1) ? {lb_q, 1'b0} : {lb_q, 1'b1};

always_ff @(posedge clk) begin
    if (ph == 3'd2) pal_b0 <= pr_o[5].b_q;
    if (ph == 3'd3) begin cr <= pr_o[5].b_q[3:0]; cg <= pal_b0[7:4]; cb <= pal_b0[3:0]; end
    if (ce_pix) begin
        video_hblank <= hb_now;
        video_vblank <= vb_now;
        video_hs     <= hs_now;
        video_vs     <= vs_now;
        if (hb_now || vb_now || !built) begin
            video_r <= 8'd0; video_g <= 8'd0; video_b <= 8'd0;
        end
        else begin
            video_r <= {cr, cr}; video_g <= {cg, cg}; video_b <= {cb, cb};
        end
    end
end

endmodule
