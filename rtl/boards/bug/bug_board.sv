//============================================================================
//  bug_board - Taito Buggy Challenge board (buggychl, buggychlt)
//  Copyright (C) 2026 Rodimus
//  Based on MAME buggychl.cpp (Ernesto Corvi, Nicola Salmoria, BSD-3-Clause)
//
//  Clock 48 MHz: main Z80 6 MHz (48 / 8), sound Z80 4 MHz (8 / 2: /12), YM2149 x 2 / MSM5232 2 MHz, 68705 3 MHz
//  (/16), pixel 6 MHz, raster 384 x 262, visible 256 x 224 (lines 16-239). Pixel clock / raster unknown
//  (8 MHz, 510 x 262 is another candidate) #unverified.
//  Pools: z80_0 main, z80_1 sound, mc68705p3_0, ay8910_0 / _1. RAM blocks: 0 work RAM 4K (8000, port B hiscore),
//  1 sound RAM 2K, 2 line buffer (palette index, two lines x 256), 4 char RAM 8K (a000 writes), 5 sprite lookup 8K
//  (9000 writes + d303 bank), 6 video RAM 2K (c800 foreground, cc00 background), 7 scroll RAM 1K (db00 row scroll at
//  0x000, d840 column scroll at 0x100, d820 RAM at 0x120), 8 sprite RAM 128 (d500), 9 palette RAM 128 (d700,
//  64 x big-endian xRGB 444).
//  Program store (dispatcher block RAM, prog_a / prog_q): main 0000-7fff, sound 0000-3fff. ROM channels: 0 main bank
//  window a000-bfff (ROM 0x10000 + bank x 0x2000, DDR3), 1 sound e000-efff (empty socket), 2-9 / 10-17 two sprite
//  slots (eight words each: the four plane quarters x two halves of one 16-pixel sprite row). Index 0: maincpu
//  0x00000, audiocpu 0x50000, sprites 0x98000. LUT store: sprite zoom table +0 (y: 0x0000, x: 0x2000), port 1 = y
//  table, port 2 = x table.
//  Sound chip slots (chip_pool_pkg): msm5232_0 + ta7630_0 (channel 0 = MSM5232 group 1, 1 = group 2,
//  2 = YM2149 0, 3 = YM2149 1).
//  Wheel (d608, a dial counter) and pedal (d609 bits 7-4 = pedal level >> 4) come from the top level's controllers on
//  `analog` = {pedal, wheel}.
//  GAPS (see the core note):
//  Sky gradient (the circuit is unknown; the reference blends a made-up green ramp into pen 0x20): not built, pen 0x20
//  shows its palette colour. Sprite x zoom: the reference's zoom x table walk, itself marked uncertain #unverified.
//============================================================================

module bug_board
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    input  logic  [7:0] game_flags2,
    output logic        ce_pix,

    input  logic [63:0] in_ports,
    input  logic [15:0] analog,         // {pedal 0-FF, wheel counter}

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

    output logic [13:0] lut_a,
    input  logic  [7:0] lut_d,
    output logic [13:0] lut2_a,
    input  logic  [7:0] lut2_d,

    output ram_pool_pkg::pram_i_t [9:0] pr_i,
    input  ram_pool_pkg::pram_o_t [9:0] pr_o,

    output logic [23:0]       rom_req,
    output logic [23:0][24:0] rom_addr,
    input  logic [23:0]       rom_rdy,
    input  logic [63:0]       rom_q,

    output logic [2:0][15:0]  prog_a,
    input  logic [2:0][7:0]   prog_q,

    output chip_pool_pkg::msm5232_i_t msm5232_0_i,
    input  chip_pool_pkg::msm5232_o_t msm5232_0_o,
    output chip_pool_pkg::ta7630_i_t  ta7630_0_i,
    input  chip_pool_pkg::ta7630_o_t  ta7630_0_o,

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
localparam logic [24:0] SPR_BASE  = 25'h98000;

wire built   = game_flags2 == 8'd0;
wire run_rst = reset || !built;

logic        mreq, sreq;
logic [24:0] maddr, saddr;
logic [17:2] vreq = 16'd0;
logic [24:0] va [2:17];
always_comb begin
    rom_req = {6'd0, vreq, sreq, mreq};
    rom_addr = '0;
    rom_addr[0] = maddr;
    rom_addr[1] = saddr;
    for (int k = 2; k <= 17; k++) rom_addr[k] = va[k];
end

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
wire       hb_now   = hcnt[8];
wire       vb_now   = vcnt < 9'd16 || vcnt > 9'd239;
wire       hs_now   = hcnt >= hs_start && hcnt < hs_start + 9'd32;
wire       vs_now   = vcnt >= vs_start && vcnt < vs_start + 9'd4;
wire       line_start = ce_pix && hcnt == 9'd383;
wire       vblank_irq = line_start && vcnt == 9'd239;

/////////////////////////////  Main CPU  /////////////////////////////

wire [15:0] ma     = z80_0_o.a;
wire        m_mreq = !z80_0_o.mreq_n && z80_0_o.rfsh_n;
wire        m_rd   = m_mreq && !z80_0_o.rd_n;
wire        m_wr   = m_mreq && !z80_0_o.wr_n;
wire        m_ack  = !z80_0_o.m1_n && !z80_0_o.iorq_n;

logic m_wr_q = 1'b0, m_rd_q = 1'b0;
always_ff @(posedge clk) begin m_wr_q <= m_wr; m_rd_q <= m_rd; end
wire m_wr_stb = m_wr && !m_wr_q;
wire m_rd_stb = m_rd && !m_rd_q;

wire sel_rom  = !ma[15];
wire sel_ram  = ma[15:12] == 4'h8;
wire sel_slk  = ma[15:12] == 4'h9;                       // sprite lookup (write)
wire sel_bank = ma[15:13] == 3'b101;                     // banked ROM read, char RAM write
wire sel_vram = ma[15:11] == 5'b11001;                   // c800-cfff
wire sel_mcud = ma[15:8] == 8'hD4 && ma[1:0] == 2'd0;
wire sel_mcus = ma[15:8] == 8'hD4 && ma[1:0] == 2'd1;
wire sel_spr  = ma[15:7] == 9'b1101_0101_0;              // d500-d57f
wire sel_io   = ma[15:8] == 8'hD6;
wire [3:0] io_i = {ma[4:3], ma[1:0]};                 // d600-d603 = 00xx, d608 / d609 = 01xx, d610 / d611 = 10xx
wire sel_pal  = ma[15:7] == 9'b1101_0111_0;              // d700-d77f
wire sel_sram = ma[15:5] == 11'b1101_1000_001;           // d820-d83f
wire sel_scv  = ma[15:5] == 11'b1101_1000_010;           // d840-d85f
wire sel_sch  = ma[15:8] == 8'hDB;                       // db00-dbff

logic [7:0] ctrl = 8'd0, bgsx = 8'd0;
logic [2:0] bank = 3'd0;
logic       sl_bank = 1'b0;
wire        fy = ctrl[0], fx = ctrl[1], bg_clip = ctrl[2];
wire  [5:0] spr_cb = ctrl[4] ? 6'h10 : 6'h30;

logic [7:0] m_rom_q;
logic       m_wait_n;

taitoz80_romline main_rom
(
    .clk(clk), .reset(run_rst), .rd(m_rd && sel_bank), .addr(MAIN_BASE + 25'h10000 + {9'd0, bank, ma[12:0]}),
    .q(m_rom_q), .wait_n(m_wait_n), .req(mreq), .req_addr(maddr), .rdy(rom_rdy[0]), .rdq(rom_q)
);

logic [7:0] mcu_latch, mcu_status, mcu_pa_in;
logic [3:0] mcu_pc_in;
logic       mcu_irq_n;

taitoz80_mcuhost mcuhost
(
    .clk(clk), .reset(run_rst),
    .host_wr(m_wr_stb && sel_mcud), .host_rd(m_rd_stb && sel_mcud),
    .host_d(z80_0_o.dout), .mcu_latch(mcu_latch), .status(mcu_status),
    .pa_out(mc68705p3_0_o.pa_out), .pb_out(mc68705p3_0_o.pb_out), .pa_in(mcu_pa_in), .pc_in(mcu_pc_in),
    .irq_n(mcu_irq_n)
);

assign mc68705p3_0_i.reset    = run_rst;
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

// sound latches: 1 main -> sound (d610 write, 5000 read), 2 sound -> main (5000 write, d610 read)
logic [7:0] latch1 = 8'd0, latch2 = 8'd0;
logic       pend1 = 1'b0, pend2 = 1'b0;

logic [7:0] io_q;
always_comb begin
    io_q = 8'h00;
    case (io_i)
        4'b0000: io_q = in_ports[ 7: 0];         // DSW1
        4'b0001: io_q = in_ports[15: 8];         // DSW2
        4'b0010: io_q = in_ports[23:16];         // DSW3
        4'b0011: io_q = in_ports[31:24];         // IN0
        4'b0100: io_q = analog[7:0];                    // d608 WHEEL (dial counter)
        4'b0101: io_q = {analog[15:12], in_ports[35:32]}; // d609 IN1: bits 7-4 pedal >> 4; coins, service, tilt
        4'b1000: io_q = latch2;                  // d610
        4'b1001: io_q = {6'd0, !pend1, pend2};   // d611
        default: ;
    endcase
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
    else if (sel_rom)   m_di = prog_q[0];
    else if (sel_ram)   m_di = pr_o[0].a_q;
    else if (sel_bank)  m_di = m_rom_q;
    else if (sel_vram)  m_di = pr_o[6].a_q;
    else if (sel_mcud)  m_di = mcu_latch;
    else if (sel_mcus)  m_di = mcu_status;
    else if (sel_io)    m_di = io_q;
    else if (sel_sram)  m_di = pr_o[7].a_q;
end

// watchdog: 128 frames without a d300 write reset the board (frozen while paused)
logic [7:0] wdog = 8'd0;
logic       wd_rst = 1'b0;
wire        m_rst = run_rst || wd_rst;
always_ff @(posedge clk) begin
    wd_rst <= 1'b0;
    if (run_rst || (m_wr_stb && ma[15:8] == 8'hD3 && ma[2:0] == 3'd0)) wdog <= 8'd0;
    else if (vblank_irq && !pause) begin
        if (wdog == 8'd127) begin wdog <= 8'd0; wd_rst <= 1'b1; end
        else wdog <= wdog + 8'd1;
    end
end

assign z80_0_i.reset_n = !m_rst;
assign z80_0_i.ce      = ce6;
assign z80_0_i.wait_n  = m_wait_n;
assign z80_0_i.int_n   = !m_irq;
assign z80_0_i.nmi_n   = 1'b1;
assign z80_0_i.di      = m_di;

always_ff @(posedge clk) begin
    if (m_rst) begin
        ctrl <= 8'd0; bank <= 3'd0; sl_bank <= 1'b0; bgsx <= 8'd0;
    end
    else if (m_wr_stb) begin
        if (ma[15:8] == 8'hD1) ctrl <= z80_0_o.dout;
        if (ma[15:8] == 8'hD2) bank <= z80_0_o.dout[2:0];
        if (ma[15:8] == 8'hD3 && ma[2:0] == 3'd3) sl_bank <= z80_0_o.dout[4];
        if (ma == 16'hDC06) bgsx <= z80_0_o.dout;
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

// 0000-3fff ROM, 4000-47ff RAM, 4800 / 4802 YM2149, 4810 MSM5232, 4820 volume, 5000 latch, 5001 status / NMI on,
// 5002 NMI off, 5003 sound enable, e000-efff ROM (empty socket)
wire s_fix     = sa[15:14] == 2'b00;
wire s_sel_rom = s_fix || sa[15:12] == 4'hE;
wire s_sel_ram = sa[15:11] == 5'b01000;
wire s_sel_ay0 = sa[15:1] == 15'h2400;
wire s_sel_ay1 = sa[15:1] == 15'h2401;
wire s_sel_msm = sa[15:4] == 12'h481 && sa[3:0] <= 4'hD;
wire s_sel_vol = sa == 16'h4820;
wire s_sel_lat = sa == 16'h5000;
wire s_sel_st  = sa == 16'h5001;

assign prog_a = {16'd0, sa, ma};

logic [7:0] s_rom_q;
logic       s_wait_n;

taitoz80_romline snd_rom
(
    .clk(clk), .reset(run_rst), .rd(s_rd && s_sel_rom && !s_fix), .addr(SND_BASE + {9'd0, sa}), .q(s_rom_q),
    .wait_n(s_wait_n), .req(sreq), .req_addr(saddr), .rdy(rom_rdy[1]), .rdq(rom_q)
);

// timer IRQ 4 MHz / 2 / 256 / 64 = 122.07 Hz (393216 clocks of 48 MHz), held until acknowledged
logic [18:0] tmr = 19'd0;
logic        s_irq = 1'b0, nmi_en = 1'b0;
logic  [7:0] snd_en = 8'd0;

always_ff @(posedge clk) begin
    if (m_rst) begin
        tmr <= 19'd0; s_irq <= 1'b0; nmi_en <= 1'b0; snd_en <= 8'd0;
        latch1 <= 8'd0; latch2 <= 8'd0; pend1 <= 1'b0; pend2 <= 1'b0;
    end
    else begin
        if (!pause) tmr <= (tmr == 19'd393215) ? 19'd0 : tmr + 19'd1;
        if (!pause && tmr == 19'd393215) s_irq <= 1'b1;
        else if (s_ack) s_irq <= 1'b0;
        if (m_wr_stb && sel_io && io_i == 4'b1000) begin latch1 <= z80_0_o.dout; pend1 <= 1'b1; end
        if (s_rd_stb && s_sel_lat) pend1 <= 1'b0;
        if (s_wr_stb && s_sel_lat) begin latch2 <= z80_1_o.dout; pend2 <= 1'b1; end
        if (m_rd_stb && sel_io && io_i == 4'b1000) pend2 <= 1'b0;
        if (s_wr_stb && s_sel_st) nmi_en <= 1'b1;
        if (s_wr_stb && sa == 16'h5002) nmi_en <= 1'b0;
        if (s_wr_stb && sa == 16'h5003) snd_en <= z80_1_o.dout;   // meaning unclear (sound mute on bit 0 = 0?): kept, unused
    end
end

logic [7:0] s_di;
always_comb begin
    s_di = 8'h00;
    if (s_ack)          s_di = 8'hFF;
    else if (s_sel_rom) s_di = s_fix ? prog_q[1] : s_rom_q;
    else if (s_sel_ram) s_di = pr_o[1].a_q;
    else if (s_sel_lat) s_di = latch1;
    else if (s_sel_st)  s_di = {6'd0, pend2, !pend1};
end

assign z80_1_i.reset_n = !m_rst;
assign z80_1_i.ce      = ce4;
assign z80_1_i.wait_n  = s_wait_n;
assign z80_1_i.int_n   = !s_irq;
assign z80_1_i.nmi_n   = !(pend1 && nmi_en);
assign z80_1_i.di      = s_di;

wire ay0_wr = s_wr_stb && s_sel_ay0;
wire ay1_wr = s_wr_stb && s_sel_ay1;

assign ay8910_0_i.rst    = run_rst;
assign ay8910_0_i.ce     = ce2;
assign ay8910_0_i.sel    = 1'b1;
assign ay8910_0_i.bdir   = ay0_wr;
assign ay8910_0_i.bc2    = 1'b1;
assign ay8910_0_i.bc1    = ay0_wr && !sa[0];
assign ay8910_0_i.din    = z80_1_o.dout;
assign ay8910_0_i.ioa_in = 8'hFF;
assign ay8910_0_i.iob_in = 8'hFF;
assign ay8910_0_i.ym     = 1'b1;

assign ay8910_1_i.rst    = run_rst;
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
assign msm5232_0_i.rst    = run_rst;
assign msm5232_0_i.ce     = ce2;
assign msm5232_0_i.sreset = 1'b0;
assign msm5232_0_i.cs_n   = !msm_bus;
assign msm5232_0_i.wr_n   = !msm_bus;
assign msm5232_0_i.a      = sa[3:0];
assign msm5232_0_i.din    = z80_1_o.dout;

// TA7630 volumes: MSM5232 (both groups) from 4820 bits 7-4, each YM2149 from its port A bits 7-4
logic [3:0] vol_m = 4'd15, vol_a0 = 4'd15, vol_a1 = 4'd15;
always_ff @(posedge clk) begin
    if (run_rst) begin vol_m <= 4'd15; vol_a0 <= 4'd15; vol_a1 <= 4'd15; end
    else begin
        if (s_wr_stb && s_sel_vol) vol_m <= z80_1_o.dout[7:4];
        if (ay8910_0_o.ioa_wr) vol_a0 <= ay8910_0_o.ioa_out[7:4];
        if (ay8910_1_o.ioa_wr) vol_a1 <= ay8910_1_o.ioa_out[7:4];
    end
end

wire signed [17:0] msm_g1 = $signed(msm5232_0_o.g1_2) + $signed(msm5232_0_o.g1_4) + $signed(msm5232_0_o.g1_8)
                          + $signed(msm5232_0_o.g1_16);
wire signed [17:0] msm_g2 = $signed(msm5232_0_o.g2_2) + $signed(msm5232_0_o.g2_4) + $signed(msm5232_0_o.g2_8)
                          + $signed(msm5232_0_o.g2_16);

assign ta7630_0_i.rst    = run_rst;
assign ta7630_0_i.vol    = {vol_a1, vol_a0, vol_m, vol_m};
assign ta7630_0_i.snd_in = {ay8910_1_o.mix, ay8910_0_o.mix, msm_g2, msm_g1};

// MSM5232 x 1.0, YM2149 x 0.5 each (1.0 = 32768)
logic signed [19:0] mix_sum;
logic signed [23:0] p_ay;
always_comb begin
    p_ay    = ($signed(ta7630_0_o.snd_out[53:36]) + $signed(ta7630_0_o.snd_out[71:54])) * 24'sd64;
    mix_sum = $signed(ta7630_0_o.snd_out[17:0]) + $signed(ta7630_0_o.snd_out[35:18]) + $signed(p_ay[23:7]);
end

always_ff @(posedge clk) begin
    if (mix_sum > 20'sd32767)       audio_l <= 16'sd32767;
    else if (mix_sum < -20'sd32768) audio_l <= -16'sd32768;
    else                            audio_l <= mix_sum[15:0];
end
assign audio_r = audio_l;

/////////////////////////////  RAM pool  /////////////////////////////

logic       lb_we;
logic [8:0] lb_wa;
logic [7:0] lb_wd;
wire  [8:0] lb_ra = {vcnt[0], crt_flip ? ~hcnt[7:0] : hcnt[7:0]};

logic [12:0] vr4_a, vr5_a;
logic [10:0] vr6_a;
logic  [9:0] vr7_a;
logic  [6:0] vr8_a;
logic  [6:0] pal_ra;

always_comb begin
    pr_i = '0;
    pr_i[0].a_addr = {4'd0, ma[11:0]};
    pr_i[0].a_d    = z80_0_o.dout;
    pr_i[0].a_we   = m_wr && sel_ram;
    pr_i[0].b_addr = {4'd0, hs_address[11:0]};
    pr_i[0].b_d    = hs_data_in;
    pr_i[0].b_we   = hs_write && hs_address[15:12] == 4'h8;

    pr_i[1].a_addr = {5'd0, sa[10:0]};
    pr_i[1].a_d    = z80_1_o.dout;
    pr_i[1].a_we   = s_wr && s_sel_ram;

    pr_i[2].a_addr = {7'd0, lb_ra};
    pr_i[2].b_addr = {7'd0, lb_wa};
    pr_i[2].b_d    = lb_wd;
    pr_i[2].b_we   = lb_we;

    pr_i[4].a_addr = {3'd0, ma[12:0]};
    pr_i[4].a_d    = z80_0_o.dout;
    pr_i[4].a_we   = m_wr && sel_bank;
    pr_i[4].b_addr = {3'd0, vr4_a};

    pr_i[5].a_addr = {3'd0, sl_bank, ma[11:0]};
    pr_i[5].a_d    = z80_0_o.dout;
    pr_i[5].a_we   = m_wr && sel_slk;
    pr_i[5].b_addr = {3'd0, vr5_a};

    pr_i[6].a_addr = {5'd0, ma[10:0]};
    pr_i[6].a_d    = z80_0_o.dout;
    pr_i[6].a_we   = m_wr && sel_vram;
    pr_i[6].b_addr = {5'd0, vr6_a};

    pr_i[7].a_addr = {6'd0, sel_sch ? {2'b00, ma[7:0]} : {4'b0100, sel_sram, ma[4:0]}};
    pr_i[7].a_d    = z80_0_o.dout;
    pr_i[7].a_we   = m_wr && (sel_sch || sel_scv || sel_sram);
    pr_i[7].b_addr = {6'd0, vr7_a};

    pr_i[8].a_addr = {9'd0, ma[6:0]};
    pr_i[8].a_d    = z80_0_o.dout;
    pr_i[8].a_we   = m_wr && sel_spr;
    pr_i[8].b_addr = {9'd0, vr8_a};

    pr_i[9].a_addr = {9'd0, ma[6:0]};
    pr_i[9].a_d    = z80_0_o.dout;
    pr_i[9].a_we   = m_wr && sel_pal;
    pr_i[9].b_addr = {9'd0, pal_ra};
end

assign hs_data_out = pr_o[0].b_q;

/////////////////////////////  Line renderer  /////////////////////////////
// During line V the renderer builds line V + 1 in the other half of the line buffer, in this order:
//   background: 32 source columns; screen x = column x - (row scroll[y] + bg scroll x - 0x12), each column read at
//     line y + its column scroll; tile map flipped by the screen flips; opaque (pen 0 = colour 0x20). With the clip
//     bit (d100 bit 2) the right 64 pixels (left with flip x) show colour 0x20.
//   sprites 0-31 (sprite 31 on top): 64 lines each, line -> zoom y table row; four 16-pixel lookup chars per row,
//     each pixel placed at the x zoom table's position count, colour base 0x10 / 0x30 (d100 bit 4).
//   foreground: 32 tiles, colour 0, pen 0 transparent.
// Every item is up to 16 pixels painted one per clock: position step mask (zoom), pixel order, mirrored x.

logic [8:0] rv = 9'd0;
wire  [8:0] rv_next = (vcnt >= 9'd260) ? vcnt - 9'd260 : vcnt + 9'd2;
always_ff @(posedge clk) if (line_start) rv <= rv_next;
wire  [7:0] ry      = rv[7:0];
wire        rv_vis  = rv_next >= 9'd16 && rv_next <= 9'd239;

typedef struct packed {
    logic        wide;      // 16 pixels (sprite), else 8
    logic        rev;       // pens in reverse order
    logic        mir;       // screen x = 255 - position (sprite with flip x)
    logic        trans;     // pen 0 transparent
    logic        wrap;      // position wraps at 256 (tiles), else clipped to 0-255
    logic        clip;      // background clip: positions in the clipped 64 show colour 0x20
    logic signed [9:0] x;
    logic  [5:0] base;
    logic [15:0] step;
    logic [63:0] pens;
} item_t;

item_t      nxt, cur;
logic       nxt_v = 1'b0, cur_v = 1'b0;
logic [3:0] wi;
logic [9:0] acc;

wire [3:0] wlen  = cur.wide ? 4'd15 : 4'd7;
wire [3:0] pidx  = cur.rev ? wlen - wi : wi;
wire [3:0] pen   = cur.pens[{pidx, 2'b00} +: 4];
wire [9:0] posw  = cur.x + acc;
wire [7:0] pos8  = posw[7:0];
wire [7:0] scrx  = cur.mir ? 8'd255 - pos8 : pos8;
wire       inr   = cur.wrap || posw[9:8] == 2'b00;
wire       clipd = cur.clip && (fx ? scrx < 8'd64 : scrx >= 8'd192);
wire       blank = cur.trans && cur.pens == 64'd0;

always_comb begin
    lb_wa = {rv[0], scrx};
    lb_wd = {2'b00, clipd ? 6'h20 : (cur.base | {2'b00, pen})};
    lb_we = cur_v && inr && (!cur.trans || pen != 4'd0);
end

wire take = !cur_v || wi == wlen || blank;

always_ff @(posedge clk) begin
    if (line_start) begin cur_v <= 1'b0; wi <= 4'd0; acc <= 10'd0; end
    else if (take) begin cur_v <= nxt_v; cur <= nxt; wi <= 4'd0; acc <= 10'd0; end
    else begin wi <= wi + 4'd1; acc <= acc + {9'd0, cur.step[wi]}; end
end

typedef enum logic [4:0] {
    P_IDLE, P_B_SH, P_B_SH2, P_B_SH3, P_B_COL, P_B_COL2, P_B_CODE, P_B_CODE2, P_T_P0, P_T_P1, P_T_P2, P_T_P3,
    P_T_P4, P_T_ITEM, P_S_B0, P_S_B1, P_S_B2, P_S_B3, P_S_TEST, P_S_ZX, P_S_CH, P_S_CH2, P_S_CH3, P_S_ISSUE,
    P_F_CODE, P_F_CODE2, P_FLUSH, P_DONE, P_DRAIN
} pstate_t;

pstate_t     ps = P_IDLE, drain_to = P_IDLE;
logic        fgl;              // tile phase: 0 background, 1 foreground
logic  [4:0] col;
logic  [7:0] boff, yy, tcode;
logic  [7:0] tp [0:3];
logic  [2:0] tk;
logic  [4:0] sk;
logic  [7:0] s0, s1, s2;
logic signed [9:0] s_x;
logic  [5:0] s_y;
logic  [7:0] zy;
logic [63:0] zx;
logic  [3:0] zk;
logic  [1:0] ch;
logic  [7:0] lk0;
logic  [9:0] s_acc;
logic  [7:0] k_iss, k_cmp;
logic  [1:0] slot_busy;
logic  [7:0] slot_got [0:1];
logic  [7:0] slot_b [0:1][0:7];
logic  [2:0] slot_row [0:1];
logic signed [9:0] slot_x [0:1];
logic [15:0] slot_step [0:1];
logic        islot = 1'b0, cslot = 1'b0;
logic        nxt_push;
item_t       nxt_new;

// background column: tile map coordinates
wire  [7:0] b_sxs  = {col, 3'b000};
wire  [7:0] b_y0   = ry + pr_o[7].b_q;                  // + column scroll (on the RAM output in P_B_COL2)
wire  [7:0] b_ty   = fy ? 8'd255 - b_y0 : b_y0;         // background tile map row (flipped map)
wire  [7:0] f_ty   = fy ? 8'd255 - ry : ry;             // foreground tile map row
// sprite fields
wire  [9:0] s_sy   = 10'd192 - {2'b00, s0} + (s1[7] ? 10'd256 : 10'd0);
wire  [9:0] s_dyn  = {2'b00, ry} - s_sy;
wire  [9:0] s_dyf  = 10'd255 - s_sy - {2'b00, ry};
wire  [9:0] s_dy   = fy ? s_dyf : s_dyn;
wire        s_fy   = s1[6];
wire  [5:0] s_base = {zy[5:3] ^ {3{s_fy}}, 3'b000};     // base_pos (multiple of 8)
wire  [5:0] s_pos  = s_base + {3'd0, ch, 1'b0};
wire        s_rfy  = pr_o[5].b_q[7] ? !s_fy : s_fy;      // lookup byte 1 on the RAM output in P_S_CH3
wire [13:0] s_n    = {pr_o[5].b_q[2:0], lk0, 3'b000} + {11'd0, s_rfy ? ~zy[2:0] : zy[2:0]};
wire [15:0] s_mask = {zx[{3'd7 - {ch, 1'b1}, 3'b000} +: 8], zx[{3'd7 - {ch, 1'b0}, 3'b000} +: 8]};

function automatic logic [31:0] tile8(input logic [7:0] p0, input logic [7:0] p1, input logic [7:0] p2,
                                      input logic [7:0] p3);
    for (int i = 0; i < 8; i++) tile8[4 * i +: 4] = {p3[i], p2[i], p1[i], p0[i]};
endfunction

// sprite row: pixel x < 8 = second eighth (+0x4000: even words), x >= 8 = first eighth (odd words); quarters 0x8000
// apart, quarter 3 = pen msb; pixel x = bit x
function automatic logic [63:0] spr16(input logic [7:0] b [0:7]);
    for (int i = 0; i < 8; i++) begin
        spr16[4 * i +: 4]       = {b[6][i], b[4][i], b[2][i], b[0][i]};
        spr16[4 * (i + 8) +: 4] = {b[7][i], b[5][i], b[3][i], b[1][i]};
    end
endfunction

function automatic logic [4:0] pop16(input logic [15:0] m);
    pop16 = 5'd0;
    for (int i = 0; i < 16; i++) pop16 = pop16 + {4'd0, m[i]};
endfunction

wire done_iss = k_iss == k_cmp;

always_ff @(posedge clk) begin
    nxt_push = 1'b0;
    nxt_new  = nxt;
    if (take) nxt_v <= 1'b0;

    // sprite slot completion (in issue order); tile items are pushed by the producer itself
    if (slot_busy[cslot] && slot_got[cslot] == 8'hFF && (!nxt_v || take) && ps != P_T_ITEM) begin
        nxt_new.wide  = 1'b1;
        nxt_new.rev   = 1'b0;
        nxt_new.mir   = fx;
        nxt_new.trans = 1'b1;
        nxt_new.wrap  = 1'b0;
        nxt_new.clip  = 1'b0;
        nxt_new.x     = slot_x[cslot];
        nxt_new.base  = spr_cb;
        nxt_new.step  = slot_step[cslot];
        nxt_new.pens  = spr16(slot_b[cslot]);
        nxt_push = 1'b1;
        slot_busy[cslot] <= 1'b0;
        k_cmp <= k_cmp + 8'd1;
        cslot <= !cslot;
    end
    for (int s = 0; s < 2; s++)
        for (int q = 0; q < 8; q++)
            if (rom_rdy[2 + 8 * s + q] && ps != P_DRAIN) begin
                slot_b[s][q] <= rom_q[{slot_row[s], 3'b000} +: 8];
                slot_got[s][q] <= 1'b1;
                vreq[2 + 8 * s + q] <= 1'b0;
            end

    case (ps)
        P_IDLE: ;
        // background: row scroll of this line, then per column its column scroll, tile code, four planes
        P_B_SH:  begin vr7_a <= {2'b00, ry}; ps <= P_B_SH2; end
        P_B_SH2: ps <= P_B_SH3;
        P_B_SH3: begin boff <= pr_o[7].b_q + bgsx - 8'h12; col <= 5'd0; fgl <= 1'b0; ps <= P_B_COL; end
        P_B_COL: begin vr7_a <= {5'b01000, col}; ps <= P_B_COL2; end
        P_B_COL2: ps <= P_B_CODE;
        P_B_CODE: begin
            yy    <= b_ty;
            vr6_a <= {1'b1, b_ty[7:3], fx ? ~col : col};
            ps    <= P_B_CODE2;
        end
        P_B_CODE2: ps <= P_T_P0;
        // tile planes: char RAM code x 8 + row, planes 0x800 apart (plane 3 = pen msb)
        P_T_P0: begin tcode <= pr_o[6].b_q; vr4_a <= {2'd0, pr_o[6].b_q, yy[2:0]}; tk <= 3'd1; ps <= P_T_P1; end
        P_T_P1: begin vr4_a <= {2'd1, tcode, yy[2:0]}; ps <= P_T_P2; end
        P_T_P2: begin vr4_a <= {2'd2, tcode, yy[2:0]}; tp[0] <= pr_o[4].b_q; ps <= P_T_P3; end
        P_T_P3: begin vr4_a <= {2'd3, tcode, yy[2:0]}; tp[1] <= pr_o[4].b_q; ps <= P_T_P4; end
        P_T_P4: begin tp[2] <= pr_o[4].b_q; ps <= P_T_ITEM; end
        P_T_ITEM: if (!nxt_v || take) begin
            nxt_new.wide  = 1'b0;
            nxt_new.rev   = fx;
            nxt_new.mir   = 1'b0;
            nxt_new.trans = fgl;
            nxt_new.wrap  = 1'b1;
            nxt_new.clip  = !fgl && bg_clip;
            nxt_new.x     = fgl ? {2'b00, col, 3'b000} : {2'b00, b_sxs - boff};
            nxt_new.base  = fgl ? 6'h00 : 6'h20;
            nxt_new.step  = 16'hFFFF;
            nxt_new.pens  = {32'd0, tile8(tp[0], tp[1], tp[2], pr_o[4].b_q)};
            nxt_push = 1'b1;
            col <= col + 5'd1;
            if (col == 5'd31) begin
                if (fgl) ps <= P_FLUSH;
                else begin sk <= 5'd0; ps <= P_S_B0; end
            end
            else ps <= fgl ? P_F_CODE : P_B_COL;
        end

        // sprites 0..31: bytes 0-2, row test, zoom y byte, the eight zoom x bytes, then four lookup chars
        P_S_B0: begin vr8_a <= {sk, 2'd0}; ps <= P_S_B1; end
        P_S_B1: begin vr8_a <= {sk, 2'd1}; ps <= P_S_B2; end
        P_S_B2: begin vr8_a <= {sk, 2'd2}; s0 <= pr_o[8].b_q; ps <= P_S_B3; end
        P_S_B3: begin vr8_a <= {sk, 2'd3}; s1 <= pr_o[8].b_q; ps <= P_S_TEST; end
        P_S_TEST: begin
            s2 <= pr_o[8].b_q;
            if (s_dy[9:6] == 4'd0) begin
                s_y   <= s_dy[5:0];
                lut_a <= {2'b00, s1[5:0], s_dy[5:0]};
                zk    <= 4'd0;
                ps    <= P_S_ZX;
            end
            else if (sk == 5'd31) begin fgl <= 1'b1; col <= 5'd0; ps <= P_F_CODE; end
            else begin sk <= sk + 5'd1; ps <= P_S_B0; end
        end
        P_S_ZX: begin
            // zoom x bytes 0-7 through port 2 (address = zk, data one clock later), zoom y byte on port 1
            if (zk == 4'd0) s_x <= {2'b00, pr_o[8].b_q} - (s2[7] ? 10'sd256 : 10'sd0);
            if (zk == 4'd2) zy <= lut_d;
            if (zk >= 4'd1) zx[{zk[2:0] - 3'd1, 3'b000} +: 8] <= lut2_d;
            zk <= zk + 4'd1;
            if (zk == 4'd8) begin ch <= 2'd0; s_acc <= 10'd0; ps <= P_S_CH; end
        end
        P_S_CH:  begin vr5_a <= {s2[6:0], s_pos}; ps <= P_S_CH2; end
        P_S_CH2: begin vr5_a <= {s2[6:0], s_pos + 6'd1}; ps <= P_S_CH3; end
        P_S_CH3: begin lk0 <= pr_o[5].b_q; ps <= P_S_ISSUE; end
        P_S_ISSUE: if (!slot_busy[islot]) begin
            // lookup byte 1 on the RAM output now
            for (int q = 0; q < 8; q++) begin
                va[2 + 8 * islot + q] <= SPR_BASE + {8'd0, q[2:1], !q[0], s_n[13:3], 3'b000};
                vreq[2 + 8 * islot + q] <= 1'b1;
            end
            slot_busy[islot] <= 1'b1;
            slot_got[islot]  <= 8'd0;
            slot_row[islot]  <= s_n[2:0];
            slot_x[islot]    <= s_x + $signed(s_acc);
            slot_step[islot] <= s_mask;
            k_iss <= k_iss + 8'd1;
            islot <= !islot;
            s_acc <= s_acc + {5'd0, pop16(s_mask)};
            ch    <= ch + 2'd1;
            if (ch == 2'd3) begin
                if (sk == 5'd31) begin fgl <= 1'b1; col <= 5'd0; ps <= P_F_CODE; end
                else begin sk <= sk + 5'd1; ps <= P_S_B0; end
            end
            else ps <= P_S_CH;
        end

        // foreground: tile code at video RAM 0x000 + row x 32 + column (flipped map)
        P_F_CODE: begin
            yy    <= f_ty;
            vr6_a <= {1'b0, f_ty[7:3], fx ? ~col : col};
            ps    <= P_F_CODE2;
        end
        P_F_CODE2: ps <= P_T_P0;
        P_FLUSH: if (done_iss && !nxt_v) ps <= P_DONE;
        P_DONE: ;
        P_DRAIN: begin
            if (vreq == 16'd0 || vreq == (rom_rdy[17:2] & vreq)) ps <= drain_to;
            vreq <= vreq & ~rom_rdy[17:2];
        end
        default: ps <= P_IDLE;
    endcase

    if (nxt_push) begin nxt <= nxt_new; nxt_v <= 1'b1; end

    if (run_rst) begin
        nxt_v <= 1'b0; vreq <= 16'd0; ps <= P_IDLE; slot_busy <= 2'd0; k_iss <= 8'd0; k_cmp <= 8'd0;
        islot <= 1'b0; cslot <= 1'b0;
    end
    else if (line_start) begin
        nxt_v     <= 1'b0;
        slot_busy <= 2'd0;
        k_iss     <= 8'd0;
        k_cmp     <= 8'd0;
        islot     <= 1'b0;
        cslot     <= 1'b0;
        drain_to  <= rv_vis ? P_B_SH : P_IDLE;
        ps        <= (vreq != 16'd0) ? P_DRAIN : rv_vis ? P_B_SH : P_IDLE;
    end
end

// zoom x table address (port 2) follows the counter in P_S_ZX: 0x2000 + zoom x 8 + zk
always_comb lut2_a = {1'b1, 4'b0000, s1[5:0], zk[2:0]};

/////////////////////////////  Display  /////////////////////////////
// pixel = 8 clocks: line buffer at ph 0, palette RAM high byte at ph 1, low byte at ph 2 (big-endian xRGB 444)

wire [5:0] lb_q = pr_o[2].a_q[5:0];
logic [7:0] pal_b0;
logic [3:0] cr, cg, cb;

always_comb pal_ra = (ph == 3'd1) ? {lb_q, 1'b0} : {lb_q, 1'b1};

always_ff @(posedge clk) begin
    if (ph == 3'd2) pal_b0 <= pr_o[9].b_q;
    if (ph == 3'd3) begin cr <= pal_b0[3:0]; cg <= pr_o[9].b_q[7:4]; cb <= pr_o[9].b_q[3:0]; end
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
