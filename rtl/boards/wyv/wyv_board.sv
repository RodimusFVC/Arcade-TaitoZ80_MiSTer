//============================================================================
//  wyv_board - Taito Wyvern F-0 board (wyvernf0, wyvernf0a)
//  Copyright (C) 2026 Rodimus
//  Based on MAME wyvernf0.cpp (Luca Elia, BSD-3-Clause)
//
//  Clock 48 MHz: main Z80 6 MHz (/8), sound Z80 4 MHz, YM2149 x 2 / MSM5232 2 MHz, 68705 3 MHz (/16), pixel 6 MHz,
//  raster 384 x 262, visible 256 x 224 (lines 16-239).
//  Pools: z80_0 main, z80_1 sound, mc68705p3_0, ay8910_0 / _1. RAM blocks: 0 work RAM 4K (port B hiscore), 1 sound
//  RAM, 2 / 3 line buffer (palette index bits 7-0 / 8), 4 object RAM 8K (sprite tile codes, CPU window banked
//  4K), 5 tile RAM 2 x 2K (foreground c000, background c800), 6 palette RAM 1K (big-endian xRGB 444),
//  7 sprite RAM 256.
//  Program store (dispatcher block RAM, prog_a / prog_q): main 0000-7fff, sound 0000-3fff, no wait states.
//  ROM channels: 0 main CPU (unused: all main code is in the program store), 1 sound CPU (e000 socket), 2 banked data ROM (a000-bfff), 3-22 cell slots 0-4, four channels each (the four
//  plane quarters of one 8 x 8 cell). Index 0: maincpu 0x00000, audiocpu 0x50000, rombank 0x68000, tiles 0x78000,
//  sprites 0x98000.
//  Sound chip slot (chip_pool_pkg): msm5232_0 (no TA7630 on this board).
//  Picture order: background tiles (pen 0 = palette 0), background sprites, foreground sprites, foreground tiles.
//============================================================================

module wyv_board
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

    output logic [23:0]       rom_req,
    output logic [23:0][24:0] rom_addr,
    input  logic [23:0]       rom_rdy,
    input  logic [63:0]       rom_q,

    output logic [2:0][15:0]  prog_a,
    input  logic [2:0][7:0]   prog_q,

    output chip_pool_pkg::msm5232_i_t msm5232_0_i,
    input  chip_pool_pkg::msm5232_o_t msm5232_0_o,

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
localparam logic [24:0] BANK_BASE = 25'h68000;
localparam logic [24:0] TILE_BASE = 25'h78000;
localparam logic [24:0] SPR_BASE  = 25'h98000;

wire built   = game_flags2 == 8'd0;
wire run_rst = reset || !built;

logic        mreq, sreq, dreq;
logic [24:0] maddr, saddr, daddr;
logic [22:3] vreq = 20'd0;
logic [24:0] va [3:22];
always_comb begin
    rom_req = {1'b0, vreq, dreq, sreq, mreq};
    rom_addr = '0;
    rom_addr[0] = maddr;
    rom_addr[1] = saddr;
    rom_addr[2] = daddr;
    for (int k = 3; k <= 22; k++) rom_addr[k] = va[k];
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
wire m_fix    = sel_rom;                      // program store (block RAM), no wait
wire sel_ram  = ma[15:12] == 4'h8;
wire sel_obj  = ma[15:12] == 4'h9;
wire sel_bank = ma[15:13] == 3'b101;
wire sel_vram = ma[15:12] == 4'hC;
wire sel_scrl = ma[15:2] == 14'h34C0;
wire sel_mcud = ma == 16'hD400;
wire sel_mcus = ma == 16'hD401;
wire sel_spr  = ma[15:8] == 8'hD5;
wire sel_port = ma[15:3] == 13'h1AC0;
wire sel_lat  = ma == 16'hD610;
wire sel_pal  = ma[15:10] == 6'b110110;

logic [7:0] rambank_r = 8'd0;
logic [2:0] rombank = 3'd0;
logic [7:0] scrl [0:3];
wire        flip_x = rambank_r[0];
wire        flip_y = rambank_r[1];

logic [7:0] m_rom_q, d_q;
logic       m_wait_n, d_wait_n;

taitoz80_romline main_rom
(
    .clk(clk), .reset(run_rst), .rd(m_rd && sel_rom && !m_fix), .addr(MAIN_BASE + {10'd0, ma[14:0]}), .q(m_rom_q),
    .wait_n(m_wait_n), .req(mreq), .req_addr(maddr), .rdy(rom_rdy[0]), .rdq(rom_q)
);

taitoz80_romline bank_rom
(
    .clk(clk), .reset(run_rst), .rd(m_rd && sel_bank), .addr(BANK_BASE + {9'd0, rombank, ma[12:0]}), .q(d_q),
    .wait_n(d_wait_n), .req(dreq), .req_addr(daddr), .rdy(rom_rdy[2]), .rdq(rom_q)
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

// one sound latch, read and written from both sides
logic [7:0] latch = 8'd0;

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
    else if (sel_rom)   m_di = m_fix ? prog_q[0] : m_rom_q;
    else if (sel_ram)   m_di = pr_o[0].a_q;
    else if (sel_obj)   m_di = pr_o[4].a_q;
    else if (sel_bank)  m_di = d_q;
    else if (sel_vram)  m_di = pr_o[5].a_q;
    else if (sel_scrl)  m_di = scrl[ma[1:0]];
    else if (sel_mcud)  m_di = mcu_latch;
    else if (sel_mcus)  m_di = mcu_status;
    else if (sel_spr)   m_di = pr_o[7].a_q;
    else if (sel_port)  m_di = in_ports[{ma[2:0], 3'b000} +: 8];
    else if (sel_lat)   m_di = latch;
    else if (sel_pal)   m_di = pr_o[6].a_q;
end

assign z80_0_i.reset_n = !run_rst;
assign z80_0_i.ce      = ce6;
assign z80_0_i.wait_n  = m_wait_n && d_wait_n;
assign z80_0_i.int_n   = !m_irq;
assign z80_0_i.nmi_n   = 1'b1;
assign z80_0_i.di      = m_di;

always_ff @(posedge clk) begin
    if (run_rst) begin
        rambank_r <= 8'd0; rombank <= 3'd0;
        for (int k = 0; k < 4; k++) scrl[k] <= 8'd0;
    end
    else if (m_wr_stb) begin
        if (ma == 16'hD100) rambank_r <= z80_0_o.dout;
        if (ma == 16'hD200) rombank <= z80_0_o.dout[2:0];
        if (sel_scrl) scrl[ma[1:0]] <= z80_0_o.dout;
    end
end

/////////////////////////////  Sound CPU  /////////////////////////////

wire [15:0] sa     = z80_1_o.a;
wire        s_mreq = !z80_1_o.mreq_n && z80_1_o.rfsh_n;
wire        s_rd   = s_mreq && !z80_1_o.rd_n;
wire        s_wr   = s_mreq && !z80_1_o.wr_n;
wire        s_ack  = !z80_1_o.m1_n && !z80_1_o.iorq_n;

logic s_wr_q = 1'b0;
always_ff @(posedge clk) s_wr_q <= s_wr;
wire s_wr_stb = s_wr && !s_wr_q;

wire s_sel_rom = sa[15:14] == 2'b00 || sa[15:12] == 4'hE;
wire s_fix     = sa[15:14] == 2'b00;           // program store; e000 (empty socket) via DDR3
assign prog_a = {16'd0, sa, ma};
wire s_sel_ram = sa[15:11] == 5'b11000;
wire s_sel_ay0 = sa[15:1] == 15'h6400;
wire s_sel_ay1 = sa[15:1] == 15'h6401;
wire s_sel_msm = sa[15:4] == 12'hC90 && sa[3:0] <= 4'hD;

logic [7:0] s_rom_q;
logic       s_wait_n;

taitoz80_romline snd_rom
(
    .clk(clk), .reset(run_rst), .rd(s_rd && s_sel_rom && !s_fix), .addr(SND_BASE + {9'd0, sa}), .q(s_rom_q),
    .wait_n(s_wait_n), .req(sreq), .req_addr(saddr), .rdy(rom_rdy[1]), .rdq(rom_q)
);

// NMI: a command write pulses NMI when enabled, else it waits for the enable
logic [18:0] tmr = 19'd0;
logic        s_irq = 1'b0, nmi_en = 1'b0, nmi_pend = 1'b0, nmi_n = 1'b1;
logic  [7:0] dac = 8'h80;
logic  [3:0] nmi_w = 4'd0;

always_ff @(posedge clk) begin
    if (run_rst) begin
        tmr <= 19'd0; s_irq <= 1'b0; nmi_en <= 1'b0; nmi_pend <= 1'b0; nmi_w <= 4'd0; dac <= 8'h80; latch <= 8'd0;
    end
    else begin
        if (!pause) tmr <= (tmr == 19'd399999) ? 19'd0 : tmr + 19'd1;
        if (!pause && tmr == 19'd399999) s_irq <= 1'b1;
        else if (s_ack) s_irq <= 1'b0;
        if (nmi_w != 4'd0 && ce4) nmi_w <= nmi_w - 4'd1;
        if (m_wr_stb && sel_lat) begin
            latch <= z80_0_o.dout;
            if (nmi_en) nmi_w <= 4'd8; else nmi_pend <= 1'b1;
        end
        if (s_wr_stb && sa == 16'hD000) latch <= z80_1_o.dout;
        if (s_wr_stb && sa == 16'hD200) begin
            nmi_en <= 1'b1;
            if (nmi_pend) begin nmi_w <= 4'd8; nmi_pend <= 1'b0; end
        end
        if (s_wr_stb && sa == 16'hD400) nmi_en <= 1'b0;
        if (s_wr_stb && sa == 16'hD600) dac <= z80_1_o.dout;
    end
end

logic [7:0] s_di;
always_comb begin
    s_di = 8'h00;
    if (s_ack)               s_di = 8'hFF;
    else if (s_sel_rom)      s_di = s_fix ? prog_q[1] : s_rom_q;
    else if (s_sel_ram)      s_di = pr_o[1].a_q;
    else if (sa == 16'hD000) s_di = latch;
end

assign z80_1_i.reset_n = !run_rst;
assign z80_1_i.ce      = ce4;
assign z80_1_i.wait_n  = s_wait_n;
assign z80_1_i.int_n   = !s_irq;
assign z80_1_i.nmi_n   = nmi_w == 4'd0;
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

// YM2149 x 0.25 each, MSM5232 x 0.5 each output, DAC x 0.15 (1.0 = 32768)
logic signed [23:0] p_ay, p_msm;
logic signed [19:0] mix_sum;
always_comb begin
    p_ay  = ($signed(ay8910_0_o.mix) + $signed(ay8910_1_o.mix)) * 24'sd32;
    p_msm = ($signed(msm5232_0_o.g1_2) + $signed(msm5232_0_o.g1_4) + $signed(msm5232_0_o.g1_8) + $signed(msm5232_0_o.g1_16)
           + $signed(msm5232_0_o.g2_2) + $signed(msm5232_0_o.g2_4) + $signed(msm5232_0_o.g2_8) + $signed(msm5232_0_o.g2_16))
           * 24'sd64;
    mix_sum = $signed(p_ay[23:7]) + $signed(p_msm[23:7]) + ($signed({1'b0, dac}) * 20'sd38 - 20'sd4864);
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
logic [8:0] lb_wd;
wire  [8:0] lb_ra = {vcnt[0], crt_flip ? ~hcnt[7:0] : hcnt[7:0]};

logic [12:0] vr4_a;
logic [11:0] vr5_a;
logic  [7:0] vr7_a;
logic  [9:0] pal_ra;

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
    pr_i[2].b_d    = lb_wd[7:0];
    pr_i[2].b_we   = lb_we;
    pr_i[3].a_addr = {7'd0, lb_ra};
    pr_i[3].b_addr = {7'd0, lb_wa};
    pr_i[3].b_d    = {7'd0, lb_wd[8]};
    pr_i[3].b_we   = lb_we;

    pr_i[4].a_addr = {3'd0, rambank_r[7], ma[11:0]};
    pr_i[4].a_d    = z80_0_o.dout;
    pr_i[4].a_we   = m_wr && sel_obj;
    pr_i[4].b_addr = {3'd0, vr4_a};

    pr_i[5].a_addr = {4'd0, ~ma[11], ma[10:0]};             // background (c800) at 0, foreground (c000) at 0x800
    pr_i[5].a_d    = z80_0_o.dout;
    pr_i[5].a_we   = m_wr && sel_vram;
    pr_i[5].b_addr = {4'd0, vr5_a};

    pr_i[6].a_addr = {6'd0, ma[9:0]};
    pr_i[6].a_d    = z80_0_o.dout;
    pr_i[6].a_we   = m_wr && sel_pal;
    pr_i[6].b_addr = {6'd0, pal_ra};

    pr_i[7].a_addr = {8'd0, ma[7:0]};
    pr_i[7].a_d    = z80_0_o.dout;
    pr_i[7].a_we   = m_wr && sel_spr;
    pr_i[7].b_addr = {8'd0, vr7_a};
end

assign hs_data_out = pr_o[0].b_q;

/////////////////////////////  Line renderer  /////////////////////////////
// During line V the renderer builds line V + 1 (mirrored for CRT flip) in the other half of the line buffer, in
// painter's order: background tiles (pen 0 = palette 0), background sprites (RAM 00-7F), foreground sprites (80-FF),
// foreground tiles (pen 0 transparent). Every 8 x 8 cell (tile, or one of a sprite's 4 x 4 cells) goes through
// five fetch slots (four plane-quarter words each, of which the slot keeps the row's byte), completed in issue order.

logic [8:0] rv = 9'd0;
wire  [8:0] rv_next = (vcnt >= 9'd260) ? vcnt - 9'd260 : vcnt + 9'd2;
always_ff @(posedge clk) if (line_start) rv <= rv_next;
wire  [7:0] ry      = crt_flip ? 8'd255 - rv[7:0] : rv[7:0];
wire        rv_vis  = rv_next >= 9'd16 && rv_next <= 9'd239;

typedef struct packed {
    logic        rev;
    logic        wrap;
    logic        zero0;     // pen 0 = palette entry 0 (else pen 0 transparent)
    logic  [8:0] x;
    logic  [8:0] base;
    logic [31:0] pens;
} item_t;

item_t      nxt, cur;
logic       nxt_v = 1'b0, cur_v = 1'b0;
logic [2:0] wi;

wire [2:0] pidx = cur.rev ? 3'd7 - wi : wi;
wire [3:0] pen  = cur.pens[{pidx, 2'b00} +: 4];
wire [8:0] wxf  = cur.x + {6'd0, wi};
wire [8:0] wx   = cur.wrap ? {1'b0, wxf[7:0]} : wxf;

always_comb begin
    lb_wa = {rv[0], wx[7:0]};
    lb_wd = (pen == 4'd0) ? 9'd0 : cur.base | {5'd0, pen};
    lb_we = cur_v && !wx[8] && (pen != 4'd0 || cur.zero0);
end

// a cell row with no opaque pixel (pen 0 everywhere, pen 0 transparent) writes nothing: done in one clock
wire blank = !cur.zero0 && cur.pens == 32'd0;
wire take  = !cur_v || wi == 3'd7 || blank;

always_ff @(posedge clk) begin
    if (line_start) begin cur_v <= 1'b0; wi <= 3'd0; end
    else if (take) begin cur_v <= nxt_v; cur <= nxt; wi <= 3'd0; end
    else wi <= wi + 3'd1;
end

typedef enum logic [4:0] {
    P_IDLE, P_L_SETUP, P_T_LO, P_T_HI, P_T_WAIT, P_T_ISSUE,
    P_S_B0, P_S_B1, P_S_B2, P_S_B3, P_S_TEST, P_S_CLO, P_S_NEXT, P_S_CHI, P_S_CWAIT, P_S_ISSUE, P_FLUSH, P_DONE, P_DRAIN
} pstate_t;

pstate_t     ps = P_IDLE, drain_to = P_IDLE;
logic  [1:0] phase;            // 0 background tiles, 1 background sprites, 2 foreground sprites, 3 foreground tiles
logic  [5:0] col;
logic  [7:0] ty;
logic  [7:0] c_lo;
logic  [5:0] sk;
logic  [1:0] cx;
logic  [7:0] sb0, sb1, sb2, sb3;
logic  [7:0] k_iss, k_cmp;
logic  [4:0] slot_busy;
logic  [3:0] slot_got [0:4];
logic  [7:0] slot_b [0:4][0:3];   // the row's byte of each plane quarter word, taken when the word lands
logic  [8:0] slot_x [0:4];
logic        slot_rev [0:4], slot_wrap [0:4], slot_z [0:4];
logic  [8:0] slot_base [0:4];
logic  [2:0] slot_row [0:4];
logic  [2:0] islot = 3'd0, cslot = 3'd0;
logic        nxt_push;
item_t       nxt_new;

// cell to issue
logic [24:0] cl_addr;          // word address of plane quarter 0
logic [16:0] cl_qsz;           // plane quarter size
logic  [8:0] cl_x, cl_base;
logic        cl_rev, cl_wrap, cl_z;
logic  [2:0] cl_row;

// tile layer parameters (layer 0 = background at vram 0, scroll 2 / 3, dx 0x12 / 0xf4; layer 1 = foreground)
wire        lay_fg = phase == 2'd3;
wire  [7:0] l_sx   = lay_fg ? scrl[0] : scrl[2];
wire  [7:0] l_sy   = lay_fg ? scrl[1] : scrl[3];
wire  [7:0] l_dx   = lay_fg ? 8'h10 : 8'h12;
wire  [7:0] l_dxf  = lay_fg ? 8'hF6 : 8'hF4;
wire  [7:0] l_ty   = flip_y ? 8'd255 - (ry - l_sy) : ry + l_sy;
wire [15:0] t_ent  = {pr_o[5].b_q, c_lo};
wire  [4:0] col_s  = col[4:0];
wire  [7:0] t_x    = flip_x ? (l_sx - l_dxf) + 8'd248 - {col_s, 3'b000} : {col_s, 3'b000} - (l_sx - l_dx);

// sprite fields (bytes: y, flip y / code, x high / colour, x)
wire        s_fg   = phase == 2'd2;
wire  [9:0] s_sxn  = {2'b00, sb3} - (sb2[7] ? 10'd256 : 10'd0);
wire  [9:0] s_sx   = flip_x ? 10'd224 - s_sxn : s_sxn;
wire  [9:0] s_syn  = 10'd225 - {2'b00, sb0};
wire  [9:0] s_sy   = flip_y ? 10'd224 - s_syn : s_syn;
wire  [9:0] s_dy   = {2'b00, ry} - s_sy;
wire        s_fy   = sb1[7] ^ flip_y;
wire  [1:0] s_crow = s_fy ? 2'd3 - s_dy[4:3] : s_dy[4:3];
wire  [7:0] s_code = {s_fg, sb1[6:0]};
wire  [1:0] s_ccol = flip_x ? 2'd3 - cx : cx;
wire [15:0] s_ent  = {pr_o[4].b_q, c_lo};
wire  [8:0] s_cx   = s_sx[8:0] + {5'd0, cx, 3'b000};
wire        s_off  = s_cx[8] && s_cx[7:0] < 8'd249;    // whole cell at x 256-504: nothing visible, no fetch

function automatic logic [31:0] row8(input logic [7:0] b0, input logic [7:0] b1, input logic [7:0] b2,
                                     input logic [7:0] b3);
    for (int i = 0; i < 8; i++) row8[4 * i +: 4] = {b0[i], b1[i], b2[i], b3[i]};
endfunction

wire done_iss = k_iss == k_cmp;

always_ff @(posedge clk) begin
    nxt_push = 1'b0;
    nxt_new  = nxt;
    if (take) nxt_v <= 1'b0;

    // completion
    if (slot_busy[cslot] && slot_got[cslot] == 4'b1111 && (!nxt_v || take)) begin
        nxt_new.rev   = slot_rev[cslot];
        nxt_new.wrap  = slot_wrap[cslot];
        nxt_new.zero0 = slot_z[cslot];
        nxt_new.x     = slot_x[cslot];
        nxt_new.base  = slot_base[cslot];
        nxt_new.pens  = row8(slot_b[cslot][0], slot_b[cslot][1], slot_b[cslot][2], slot_b[cslot][3]);
        nxt_push = 1'b1;
        slot_busy[cslot] <= 1'b0;
        k_cmp <= k_cmp + 8'd1;
        cslot <= (cslot == 3'd4) ? 3'd0 : cslot + 3'd1;
    end
    for (int s = 0; s < 5; s++)
        for (int q = 0; q < 4; q++)
            if (rom_rdy[3 + 4 * s + q] && ps != P_DRAIN) begin
                slot_b[s][q] <= rom_q[{slot_row[s], 3'b000} +: 8];
                slot_got[s][q] <= 1'b1;
                vreq[3 + 4 * s + q] <= 1'b0;
            end

    case (ps)
        P_IDLE: ;
        P_L_SETUP: begin
            ty  <= l_ty;
            col <= 6'd0;
            ps  <= P_T_LO;
        end
        // tile entry: low byte, high byte
        P_T_LO: begin vr5_a <= {lay_fg, ty[7:3], col_s, 1'b0}; ps <= P_T_HI; end
        P_T_HI: begin vr5_a <= {lay_fg, ty[7:3], col_s, 1'b1}; ps <= P_T_WAIT; end
        P_T_WAIT: begin c_lo <= pr_o[5].b_q; ps <= P_T_ISSUE; end
        P_T_ISSUE: if (!slot_busy[islot]) begin
            // t_ent valid now (high byte on the RAM output)
            for (int q = 0; q < 4; q++) begin
                va[3 + 4 * islot + q] <= TILE_BASE + {q[1:0], 13'd0} + {12'd0, t_ent[9:0], 3'b000};
                vreq[3 + 4 * islot + q] <= 1'b1;
            end
            slot_busy[islot] <= 1'b1;
            slot_got[islot]  <= 4'd0;
            slot_x[islot]    <= {1'b0, t_x};
            slot_rev[islot]  <= t_ent[14] ^ flip_x;
            slot_wrap[islot] <= 1'b1;
            slot_z[islot]    <= !lay_fg;
            slot_base[islot] <= {1'b0, lay_fg, 1'b0, t_ent[13:12], 4'd0};
            slot_row[islot]  <= (t_ent[15] ^ flip_y) ? ~ty[2:0] : ty[2:0];
            k_iss <= k_iss + 8'd1;
            islot <= (islot == 3'd4) ? 3'd0 : islot + 3'd1;
            col   <= col + 6'd1;
            if (col == 6'd31) begin
                if (lay_fg) ps <= P_FLUSH;
                else begin phase <= 2'd1; sk <= 6'd0; ps <= P_S_B0; end
            end
            else ps <= P_T_LO;
        end

        // sprites
        P_S_B0: begin vr7_a <= {s_fg, sk[4:0], 2'b00}; ps <= P_S_B1; end
        P_S_B1: begin vr7_a <= {s_fg, sk[4:0], 2'b01}; ps <= P_S_B2; end
        P_S_B2: begin vr7_a <= {s_fg, sk[4:0], 2'b10}; sb0 <= pr_o[7].b_q; ps <= P_S_B3; end
        P_S_B3: begin vr7_a <= {s_fg, sk[4:0], 2'b11}; sb1 <= pr_o[7].b_q; ps <= P_S_TEST; end
        P_S_TEST: begin sb2 <= pr_o[7].b_q; ps <= P_S_CLO; cx <= 2'd0; end
        P_S_CLO: begin
            sb3 <= pr_o[7].b_q;
            if (s_dy < 10'd32) begin
                vr4_a <= {s_code, s_crow, s_ccol, 1'b0};
                ps <= P_S_CHI;
            end
            else if (sk == 6'd31) begin
                if (s_fg) begin phase <= 2'd3; ps <= P_L_SETUP; end
                else begin phase <= 2'd2; sk <= 6'd0; ps <= P_S_B0; end
            end
            else begin sk <= sk + 6'd1; ps <= P_S_B0; end
        end
        P_S_NEXT: begin vr4_a <= {s_code, s_crow, s_ccol, 1'b0}; ps <= P_S_CHI; end
        P_S_CHI: begin vr4_a <= {s_code, s_crow, s_ccol, 1'b1}; ps <= P_S_CWAIT; end
        P_S_CWAIT: begin c_lo <= pr_o[4].b_q; ps <= P_S_ISSUE; end
        P_S_ISSUE: if (!slot_busy[islot] || s_off) begin
            if (!s_off) begin
                for (int q = 0; q < 4; q++) begin
                    va[3 + 4 * islot + q] <= SPR_BASE + {q[1:0], 14'd0} + {11'd0, s_ent[10:0], 3'b000};
                    vreq[3 + 4 * islot + q] <= 1'b1;
                end
                slot_busy[islot] <= 1'b1;
                slot_got[islot]  <= 4'd0;
                slot_x[islot]    <= s_cx;
                slot_rev[islot]  <= flip_x;
                slot_wrap[islot] <= 1'b0;
                slot_z[islot]    <= 1'b0;
                slot_base[islot] <= {s_fg, sb2[3:0], 4'd0};
                slot_row[islot]  <= s_fy ? ~s_dy[2:0] : s_dy[2:0];
                k_iss <= k_iss + 8'd1;
                islot <= (islot == 3'd4) ? 3'd0 : islot + 3'd1;
            end
            cx    <= cx + 2'd1;
            if (cx == 2'd3) begin
                if (sk == 6'd31) begin
                    if (s_fg) begin phase <= 2'd3; ps <= P_L_SETUP; end
                    else begin phase <= 2'd2; sk <= 6'd0; ps <= P_S_B0; end
                end
                else begin sk <= sk + 6'd1; ps <= P_S_B0; end
            end
            else ps <= P_S_NEXT;
        end
        P_FLUSH: if (done_iss) ps <= P_DONE;
        P_DONE: ;
        P_DRAIN: begin
            if (vreq == 20'd0 || vreq == (rom_rdy[22:3] & vreq)) ps <= drain_to;
            vreq <= vreq & ~rom_rdy[22:3];
        end
        default: ps <= P_IDLE;
    endcase

    if (nxt_push) begin nxt <= nxt_new; nxt_v <= 1'b1; end

    if (run_rst) begin
        nxt_v <= 1'b0; vreq <= 20'd0; ps <= P_IDLE; slot_busy <= 5'd0; k_iss <= 8'd0; k_cmp <= 8'd0;
        islot <= 3'd0; cslot <= 3'd0;
    end
    else if (line_start) begin
        nxt_v     <= 1'b0;
        slot_busy <= 5'd0;
        k_iss     <= 8'd0;
        k_cmp     <= 8'd0;
        islot     <= 3'd0;
        cslot     <= 3'd0;
        phase     <= 2'd0;
        drain_to  <= rv_vis ? P_L_SETUP : P_IDLE;
        ps        <= (vreq != 20'd0) ? P_DRAIN : rv_vis ? P_L_SETUP : P_IDLE;
    end
end

/////////////////////////////  Display  /////////////////////////////
// pixel = 8 clocks: line buffer at ph 0, palette RAM even (big-endian high) byte at ph 1, odd byte at ph 2

wire [8:0] lb_q = {pr_o[3].a_q[0], pr_o[2].a_q};
logic [7:0] pal_b0;
logic [3:0] cr, cg, cb;

always_comb pal_ra = (ph == 3'd1) ? {lb_q, 1'b0} : {lb_q, 1'b1};

always_ff @(posedge clk) begin
    if (ph == 3'd2) pal_b0 <= pr_o[6].b_q;
    if (ph == 3'd3) begin cr <= pal_b0[3:0]; cg <= pr_o[6].b_q[7:4]; cb <= pr_o[6].b_q[3:0]; end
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
