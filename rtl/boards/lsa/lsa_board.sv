//============================================================================
//  lsa_board - Taito Land Sea Air Squad board (lsasquad, storming, storminga, daikaiju)
//  Copyright (C) 2026 Rodimus
//  Based on MAME lsasquad.cpp (Nicola Salmoria, BSD-3-Clause)
//
//  game_flags2: 0 lsasquad (68705 MCU, YM2149), 1 storming / storminga (bootleg: no MCU, AY-3-8910, coin port at
//  e803), 2 daikaiju (MCU, YM2149, 256 sprites, column groups by id, no sound-to-main latch).
//  Clock 48 MHz: main Z80 6 MHz (24 / 4: /8), sound Z80 3 MHz (24 / 8: /16), YM2203 / YM2149 3 MHz, 68705 3 MHz,
//  pixel 6 MHz, raster 384 x 262, visible 256 x 224 (lines 16-239). Real pixel clock / raster not stated #unverified.
//  Pools: z80_0 main, z80_1 sound, mc68705p3_0, ay8910_0. RAM blocks: 0 work RAM 8K (a000, port B hiscore), 1 sound
//  RAM 2K (hiscore: work RAM through block 0 port B, screen RAM through block 4 port A while paused), 2 / 3 line buffer (palette index bits 7-0 / 8), 4 screen RAM 8K (c000), 5 scroll RAM 1K (e000), 6 object
//  RAM 512 / 1K (e400; daikaiju 1K).
//  Program store (dispatcher block RAM, prog_a / prog_q): main 0000-7fff and the bank window 8000-9fff for banks
//  0-2 (ROM 0x8000-0xDFFF), sound 0000-7fff. ROM channels: 0 main bank window, banks 3-7 (ROM 0xE000-0x17FFF, DDR3),
//  1 sound e000-efff (empty socket), 2-15 seven cell slots (two words each: plane halves 0 / 1 of one 8-pixel row).
//  Index 0: maincpu 0x00000, audiocpu 0x50000, gfx1 0x78000 (tiles), gfx2 0x98000 (sprites); both inverted
//  (ROMREGION_INVERT: inverted on read). LUT store: colour PROMs +0 (red 0x000, green 0x200, blue 0x400),
//  priority PROM +0x800 (not used: the real priority logic is unknown; see the picture section).
//  Sound chip slots (chip_pool_pkg): ym2203_0 (its /IRQ is the sound CPU interrupt).
//============================================================================

module lsa_board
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

    output logic [13:0] lut_a,
    input  logic  [7:0] lut_d,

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
localparam logic [24:0] TILE_BASE = 25'h78000;
localparam logic [24:0] SPR_BASE  = 25'h98000;
localparam logic [24:0] HALF      = 25'h10000;     // plane halves of gfx1 / gfx2 (RGN_FRAC(1,2) of 0x20000)

wire built   = game_flags2 <= 8'd2;
wire boot    = game_flags2 == 8'd1;                // storming: no MCU, AY-3-8910
wire dkj     = game_flags2 == 8'd2;
wire run_rst = reset || !built;

logic        mreq, sreq;
logic [24:0] maddr, saddr;
logic [15:2] vreq = 14'd0;
logic [24:0] va [2:15];
always_comb begin
    rom_req = {vreq, sreq, mreq};
    rom_addr = '0;
    rom_addr[0] = maddr;
    rom_addr[1] = saddr;
    for (int k = 2; k <= 15; k++) rom_addr[k] = va[k];
end

/////////////////////////////  Clock enables  /////////////////////////////

logic [3:0] div16 = 4'd0;
logic [2:0] ph    = 3'd0;

always_ff @(posedge clk) begin
    div16 <= div16 + 4'd1;
    ph    <= ph + 3'd1;
end

wire ce6 = ph == 3'd3 && !pause;
wire ce3 = div16 == 4'd0 && !pause;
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

logic [2:0] bank = 3'd0;
logic       gflip = 1'b0;

// 8000-9fff = ROM 0x8000 + bank x 0x2000: banks 0-2 lie in the program store (ROM < 0xE000), 3-7 in DDR3
wire [16:0] bank_off = 17'h08000 + {1'b0, bank, 13'd0} + {4'd0, ma[12:0]};
wire        sel_rom  = !ma[15];
wire        sel_bank = ma[15:13] == 3'b100;
wire        bank_fix = bank_off < 17'h0E000;
wire        m_fix    = sel_rom || (sel_bank && bank_fix);   // program store, no wait
wire        sel_ram  = ma[15:13] == 3'b101;
wire        sel_vram = ma[15:13] == 3'b110;
wire        sel_scrl = ma[15:10] == 6'b111000;
wire        sel_obj  = dkj ? ma[15:10] == 6'b111001 : ma[15:9] == 7'b1110010;
wire        sel_port = ma[15:3] == 13'h1D00;
wire        sel_snd  = ma == 16'hEC00;
wire        sel_sst  = ma == 16'hEC01 && !dkj;
wire        sel_mcud = ma == 16'hEE00 && !boot;

logic [7:0] m_rom_q;
logic       m_wait_n;

taitoz80_romline main_rom
(
    .clk(clk), .reset(run_rst), .rd(m_rd && sel_bank && !bank_fix), .addr(MAIN_BASE + {8'd0, bank_off}),
    .q(m_rom_q), .wait_n(m_wait_n), .req(mreq), .req_addr(maddr), .rdy(rom_rdy[0]), .rdq(rom_q)
);

logic [7:0] mcu_latch, mcu_status, mcu_pa_in;
logic [3:0] mcu_pc_in;
logic       mcu_irq_n;

taitoz80_mcuhost mcuhost
(
    .clk(clk), .reset(run_rst || boot),
    .host_wr(m_wr_stb && sel_mcud), .host_rd(m_rd_stb && sel_mcud),
    .host_d(z80_0_o.dout), .mcu_latch(mcu_latch), .status(mcu_status),
    .pa_out(mc68705p3_0_o.pa_out), .pb_out(mc68705p3_0_o.pb_out), .pa_in(mcu_pa_in), .pc_in(mcu_pc_in),
    .irq_n(mcu_irq_n)
);

assign mc68705p3_0_i.reset    = run_rst || boot;
assign mc68705p3_0_i.ce_4m    = ce3;
assign mc68705p3_0_i.irq_n    = mcu_irq_n;
assign mc68705p3_0_i.pa_in    = mcu_pa_in;
assign mc68705p3_0_i.pb_in    = 8'hFF;
assign mc68705p3_0_i.pc_in    = {4'hF, mcu_pc_in};     // P3: port C is bits 3:0
assign mc68705p3_0_i.rom_wr   = 1'b0;
assign mc68705p3_0_i.rom_addr = 12'd0;
assign mc68705p3_0_i.rom_data = 8'd0;
assign mc68705p3_0_i.pd_in    = 8'hFF;              // R3-only fields of the pool type: tied (P3)
assign mc68705p3_0_i.an_in    = 32'hFFFFFFFF;

// sound latches: 1 main -> sound (ec00 write, d000 read), 2 sound -> main (d000 write, ec00 read; not on daikaiju)
logic [7:0] latch1 = 8'd0, latch2 = 8'd0;
logic       pend1 = 1'b0, pend2 = 1'b0;
wire  [7:0] snd_stat = dkj ? (pend1 ? 8'h02 : 8'h01) : {6'd0, pend2, pend1};

// e803: lsasquad / daikaiju = coin port bits 7-2 + MCU semaphores (bit 0 = MCU ready for a byte, bit 1 = no byte from
// the MCU); daikaiju bit 4 = no command pending for the sound CPU (an inverted latch-pending flag #unverified; the
// reference reads it as constant 1). storming: the coin port.
wire [7:0] coin_p = in_ports[31:24];
wire [7:0] e803   = boot ? coin_p
                  : {coin_p[7:5], dkj ? !pend1 : coin_p[4], coin_p[3:2], !mcu_status[1], mcu_status[0]};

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
    else if (m_fix)     m_di = prog_q[0];
    else if (sel_bank)  m_di = m_rom_q;
    else if (sel_ram)   m_di = pr_o[0].a_q;
    else if (sel_vram)  m_di = pr_o[4].a_q;
    else if (sel_scrl)  m_di = pr_o[5].a_q;
    else if (sel_obj)   m_di = pr_o[6].a_q;
    else if (sel_port)  m_di = ma[2:0] == 3'd3 ? e803 : (dkj && ma[2:0] == 3'd2) ? 8'h00 : in_ports[{ma[2:0], 3'b000} +: 8];
    else if (sel_snd)   m_di = dkj ? 8'h00 : latch2;
    else if (sel_sst)   m_di = snd_stat;
    else if (sel_mcud)  m_di = mcu_latch;
end

assign z80_0_i.reset_n = !run_rst;
assign z80_0_i.ce      = ce6;
assign z80_0_i.wait_n  = m_wait_n;
assign z80_0_i.int_n   = !m_irq;
assign z80_0_i.nmi_n   = 1'b1;
assign z80_0_i.di      = m_di;

always_ff @(posedge clk) begin
    if (run_rst) begin
        bank <= 3'd0; gflip <= 1'b0;
    end
    else if (m_wr_stb && ma == 16'hEA00) begin
        bank  <= z80_0_o.dout[2:0];          // bit 3 (sound CPU reset?): unknown, not used
        gflip <= z80_0_o.dout[4];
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

// 0000-7fff ROM, 8000-87ff RAM, a000 YM2203, c000 YM2149 / AY, d000 latch, d400 / d800 NMI off / on, d800 status,
// e000-efff ROM (empty diagnostics socket)
wire s_fix     = !sa[15];
wire s_sel_rom = s_fix || sa[15:12] == 4'hE;
wire s_sel_ram = sa[15:11] == 5'b10000;
wire s_sel_ym  = sa[15:1] == 15'h5000;
wire s_sel_ay  = sa[15:1] == 15'h6000;
wire s_sel_lat = sa == 16'hD000;
wire s_sel_st  = sa == 16'hD800;

// program store reads: main CPU address or the bank window's ROM offset; sound CPU address
assign prog_a = {16'd0, sa, sel_bank ? bank_off[15:0] : ma};

logic [7:0] s_rom_q;
logic       s_wait_n;

taitoz80_romline snd_rom
(
    .clk(clk), .reset(run_rst), .rd(s_rd && s_sel_rom && !s_fix), .addr(SND_BASE + {9'd0, sa}), .q(s_rom_q),
    .wait_n(s_wait_n), .req(sreq), .req_addr(saddr), .rdy(rom_rdy[1]), .rdq(rom_q)
);

logic nmi_en = 1'b0;

always_ff @(posedge clk) begin
    if (run_rst) begin
        nmi_en <= 1'b0; latch1 <= 8'd0; latch2 <= 8'd0; pend1 <= 1'b0; pend2 <= 1'b0;
    end
    else begin
        if (m_wr_stb && sel_snd) begin latch1 <= z80_0_o.dout; pend1 <= 1'b1; end
        if (s_rd_stb && s_sel_lat) pend1 <= 1'b0;
        if (s_wr_stb && s_sel_lat && !dkj) begin latch2 <= z80_1_o.dout; pend2 <= 1'b1; end
        if (m_rd_stb && sel_snd && !dkj) pend2 <= 1'b0;
        if (s_wr_stb && sa == 16'hD400) nmi_en <= 1'b0;
        if (s_wr_stb && sa == 16'hD800) nmi_en <= 1'b1;
    end
end

logic [7:0] s_di;
always_comb begin
    s_di = 8'h00;
    if (s_ack)          s_di = 8'hFF;
    else if (s_sel_rom) s_di = s_fix ? prog_q[1] : s_rom_q;
    else if (s_sel_ram) s_di = pr_o[1].a_q;
    else if (s_sel_ym)  s_di = ym2203_0_o.dout;
    else if (s_sel_lat) s_di = latch1;
    else if (s_sel_st)  s_di = snd_stat;
end

// NMI = command pending AND enabled (both high); IRQ = YM2203 timer IRQ
assign z80_1_i.reset_n = !run_rst;
assign z80_1_i.ce      = ce3;
assign z80_1_i.wait_n  = s_wait_n;
assign z80_1_i.int_n   = ym2203_0_o.irq_n;
assign z80_1_i.nmi_n   = !(pend1 && nmi_en);
assign z80_1_i.di      = s_di;

// YM2203 (3 MHz)
wire ym_bus = (s_wr || s_rd) && s_sel_ym;
assign ym2203_0_i.rst    = run_rst;
assign ym2203_0_i.ce     = ce3;
assign ym2203_0_i.ic_n   = 1'b1;
assign ym2203_0_i.cs_n   = !ym_bus;
assign ym2203_0_i.we_n   = !s_wr;
assign ym2203_0_i.rd_n   = !s_rd;
assign ym2203_0_i.a0     = sa[0];
assign ym2203_0_i.din    = z80_1_o.dout;
assign ym2203_0_i.ioa_in = 8'hFF;
assign ym2203_0_i.iob_in = 8'hFF;

// YM2149 (lsasquad, daikaiju) / AY-3-8910 (storming), 3 MHz, write only (address_data_w)
wire ay_wr = s_wr_stb && s_sel_ay;
assign ay8910_0_i.rst    = run_rst;
assign ay8910_0_i.ce     = ce3;
assign ay8910_0_i.sel    = 1'b1;
assign ay8910_0_i.bdir   = ay_wr;
assign ay8910_0_i.bc2    = 1'b1;
assign ay8910_0_i.bc1    = ay_wr && !sa[0];
assign ay8910_0_i.din    = z80_1_o.dout;
assign ay8910_0_i.ioa_in = 8'hFF;
assign ay8910_0_i.iob_in = 8'hFF;
assign ay8910_0_i.ym     = !boot;

// mix: AY x 0.12, YM2203 SSG x 0.12 each channel, FM x 0.63 (1.0 = 32768)
logic signed [23:0] p_ay, p_ssg, p_fm;
logic signed [19:0] mix_sum;
always_comb begin
    p_ay  = $signed(ay8910_0_o.mix) * 24'sd15;
    p_ssg = ($signed({1'b0, ym2203_0_o.ssg_a}) + $signed({1'b0, ym2203_0_o.ssg_b}) + $signed({1'b0, ym2203_0_o.ssg_c}))
            * 24'sd15;
    p_fm  = $signed(ym2203_0_o.fm) * 24'sd81;
    mix_sum = $signed(p_ay[23:7]) + $signed(p_ssg[23:7]) + $signed(p_fm[23:7]);
end

always_ff @(posedge clk) begin
    if (mix_sum > 20'sd32767)       audio_l <= 16'sd32767;
    else if (mix_sum < -20'sd32768) audio_l <= -16'sd32768;
    else                            audio_l <= mix_sum[15:0];
end
assign audio_r = audio_l;

/////////////////////////////  daikaiju column list  /////////////////////////////
// REF-APPROX-20261203 begin
// daikaiju's layers follow the reference model's reconstruction (its draw_layer_daikaiju / drawbg, marked "??" there;
// the board's real logic is unknown). Once per frame (line 10, renderer idle) the 256 scroll RAM entries {y scroll,
// column base, id, x scroll} are walked in order: an entry with an odd id is skipped and becomes the previous id; an
// even id starts a group that lasts while the id byte stays the same; all-zero entries are skipped; inside a group,
// unless the previous id was 1, every entry after the group's first adds the first entry's x scroll (global scroll).
// Each drawn column is 32 tiles at x = that x scroll (the reference never steps x between columns). The list
// {y scroll, base, x} goes to block 7, 4 bytes per column, up to 256 columns, in drawing order. The renderer draws it
// twice: tiles with colour D after the sprites (dk_pass_ok), all other tiles before them.
function automatic logic dk_pass_ok(input logic [3:0] colour, input logic top_pass);
    dk_pass_ok = (colour == 4'hD) == top_pass;
endfunction

typedef enum logic [3:0] {D_IDLE, D_R0, D_R1, D_R2, D_R3, D_R4, D_R5, D_EV, D_W1, D_W2} dstate_t;

dstate_t     ds = D_IDLE;
logic  [7:0] dk_j = 8'd0;                       // scroll RAM entry
logic  [8:0] dk_cnt = 9'd0;                     // columns in the list
logic  [9:0] dk_ra;                             // scroll RAM (block 5 port B) address while ds != D_IDLE
logic  [7:0] dk_b0, dk_b1, dk_b2, dk_b3;
logic        dk_in = 1'b0;                      // inside a group
logic  [7:0] dk_gid, dk_prev, dk_glob, dk_x;
logic        dk_we = 1'b0;
logic  [9:0] dk_wa;
logic  [7:0] dk_wd;

wire       dk_zero  = (dk_b0 | dk_b1 | dk_b2 | dk_b3) == 8'd0;
wire       dk_cont  = dk_in && dk_b2 == dk_gid;
wire       dk_start = !dk_cont && !dk_b2[0];
wire [7:0] dk_pe    = dk_in ? dk_gid : dk_prev;     // previous id seen by a group starting here

always_ff @(posedge clk) begin
    dk_we <= 1'b0;
    case (ds)
        D_IDLE: if (dkj && line_start && vcnt == 9'd10) begin
            dk_j <= 8'd0; dk_cnt <= 9'd0; dk_in <= 1'b0; dk_prev <= 8'hFF; ds <= D_R0;
        end
        D_R0: begin dk_ra <= {dk_j, 2'd0}; ds <= D_R1; end
        D_R1: begin dk_ra <= {dk_j, 2'd1}; ds <= D_R2; end
        D_R2: begin dk_ra <= {dk_j, 2'd2}; dk_b0 <= pr_o[5].b_q; ds <= D_R3; end
        D_R3: begin dk_ra <= {dk_j, 2'd3}; dk_b1 <= pr_o[5].b_q; ds <= D_R4; end
        D_R4: begin dk_b2 <= pr_o[5].b_q; ds <= D_R5; end
        D_R5: begin dk_b3 <= pr_o[5].b_q; ds <= D_EV; end
        D_EV: begin
            if (dk_start) begin
                dk_in   <= 1'b1;
                dk_gid  <= dk_b2;
                dk_prev <= dk_pe;
                dk_glob <= (dk_pe != 8'd1 && !dk_zero) ? dk_b3 : 8'd0;
            end
            else if (!dk_cont) begin dk_in <= 1'b0; dk_prev <= dk_b2; end
            dk_x <= (dk_start || dk_prev == 8'd1) ? dk_b3 : dk_b3 + dk_glob;
            if ((dk_start || dk_cont) && !dk_zero) begin
                dk_we <= 1'b1; dk_wa <= {dk_cnt[7:0], 2'd0}; dk_wd <= dk_b0; ds <= D_W1;
            end
            else if (dk_j == 8'd255) ds <= D_IDLE;
            else begin dk_j <= dk_j + 8'd1; ds <= D_R0; end
        end
        D_W1: begin dk_we <= 1'b1; dk_wa <= {dk_cnt[7:0], 2'd1}; dk_wd <= dk_b1; ds <= D_W2; end
        D_W2: begin
            dk_we <= 1'b1; dk_wa <= {dk_cnt[7:0], 2'd2}; dk_wd <= dk_x;
            dk_cnt <= dk_cnt + 9'd1;
            if (dk_j == 8'd255) ds <= D_IDLE;
            else begin dk_j <= dk_j + 8'd1; ds <= D_R0; end
        end
        default: ds <= D_IDLE;
    endcase
    if (run_rst || !dkj) begin ds <= D_IDLE; dk_cnt <= 9'd0; dk_we <= 1'b0; end
end
// REF-APPROX-20261203 end

/////////////////////////////  RAM pool  /////////////////////////////

logic       lb_we;
logic [8:0] lb_wa;
logic [8:0] lb_wd;
wire  [8:0] lb_ra = {vcnt[0], hcnt[7:0]};

logic [12:0] vr4_a;
logic  [9:0] vr5_a;
logic  [9:0] vr6_a;
logic  [9:0] vr7_a;

always_comb begin
    pr_i = '0;
    pr_i[0].a_addr = {3'd0, ma[12:0]};
    pr_i[0].a_d    = z80_0_o.dout;
    pr_i[0].a_we   = m_wr && sel_ram;
    pr_i[0].b_addr = {3'd0, hs_address[12:0]};
    pr_i[0].b_d    = hs_data_in;
    pr_i[0].b_we   = hs_write && hs_address[15:13] == 3'b101;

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

    // screen RAM: the hiscore port takes it while paused (lsasquad / daikaiju tables reach into d7xx)
    if (pause) begin
        pr_i[4].a_addr = {3'd0, hs_address[12:0]};
        pr_i[4].a_d    = hs_data_in;
        pr_i[4].a_we   = hs_write && hs_address[15:13] == 3'b110;
    end
    else begin
        pr_i[4].a_addr = {3'd0, ma[12:0]};
        pr_i[4].a_d    = z80_0_o.dout;
        pr_i[4].a_we   = m_wr && sel_vram;
    end
    pr_i[4].b_addr = {3'd0, vr4_a};

    pr_i[5].a_addr = {6'd0, ma[9:0]};
    pr_i[5].a_d    = z80_0_o.dout;
    pr_i[5].a_we   = m_wr && sel_scrl;
    pr_i[5].b_addr = {6'd0, ds != D_IDLE ? dk_ra : vr5_a};

    pr_i[6].a_addr = {6'd0, dkj ? ma[9] : 1'b0, ma[8:0]};
    pr_i[6].a_d    = z80_0_o.dout;
    pr_i[6].a_we   = m_wr && sel_obj;
    pr_i[6].b_addr = {6'd0, vr6_a};

    // daikaiju column list (written once per frame in vblank, read by the renderer)
    pr_i[7].a_addr = {6'd0, dk_wa};
    pr_i[7].a_d    = dk_wd;
    pr_i[7].a_we   = dk_we;
    pr_i[7].b_addr = {6'd0, vr7_a};
end

assign hs_data_out = hs_address[15:13] == 3'b110 ? pr_o[4].a_q : pr_o[0].b_q;

/////////////////////////////  Line renderer  /////////////////////////////
// During line V the renderer builds line V + 1 in the other half of the line buffer, in this order: fill with
// palette 511, layer 0 (scroll RAM 000), layer 1 (080), sprites (last to first: sprite 0 on top), layer 2 (100).
// Every item is one 8-pixel row (a tile, or half of a 16-pixel sprite row), pen 15 transparent, x wrapping at 256.
// The flip (bank register bit 4, CRT flip) is a 180-degree turn of the 256 x 256 picture: the renderer builds
// logical line 255 - y and writes pixel x at 255 - x.
// daikaiju: fill, the column list (daikaiju column list section) with colour D tiles skipped, sprites, the list again
// with only colour D tiles. Layers 0 / 1 / 2 are not drawn.
// Sprite / tile priority: this fixed order (the priority PROM a64-06 decides on the board, logic unknown) = gap.

logic [8:0] rv = 9'd0;
wire  [8:0] rv_next = (vcnt >= 9'd260) ? vcnt - 9'd260 : vcnt + 9'd2;
always_ff @(posedge clk) if (line_start) rv <= rv_next;
wire        rv_vis  = rv_next >= 9'd16 && rv_next <= 9'd239;
wire        eflip   = gflip ^ crt_flip;
wire  [7:0] ly      = eflip ? 8'd255 - rv[7:0] : rv[7:0];

typedef struct packed {
    logic        fill;      // opaque, palette 511
    logic        rev;
    logic  [7:0] x;
    logic  [8:0] base;
    logic [31:0] pens;
} item_t;

item_t      nxt, cur;
logic       nxt_v = 1'b0, cur_v = 1'b0;
logic [2:0] wi;

wire [2:0] pidx  = cur.rev ? 3'd7 - wi : wi;
wire [3:0] pen   = cur.pens[{pidx, 2'b00} +: 4];
wire [7:0] wxl   = cur.x + {5'd0, wi};
wire       blank = !cur.fill && cur.pens == 32'hFFFFFFFF;     // all pens transparent: nothing to write

always_comb begin
    lb_wa = {rv[0], eflip ? ~wxl : wxl};
    lb_wd = cur.fill ? 9'h1FF : cur.base | {5'd0, pen};
    lb_we = cur_v && (cur.fill || pen != 4'd15);
end

wire take = !cur_v || wi == 3'd7 || blank;

always_ff @(posedge clk) begin
    if (line_start) begin cur_v <= 1'b0; wi <= 3'd0; end
    else if (take) begin cur_v <= nxt_v; cur <= nxt; wi <= 3'd0; end
    else wi <= wi + 3'd1;
end

typedef enum logic [4:0] {
    P_IDLE, P_FILL, P_L_SETUP, P_L_S0, P_L_S1, P_L_S2, P_T_SCR, P_T_SCR2, P_T_BASE, P_T_HI, P_T_LO, P_T_ISSUE,
    P_S_B0, P_S_B0W, P_S_TEST, P_S_B2, P_S_B3, P_S_B4, P_S_ISSUE, P_FLUSH, P_DONE, P_DRAIN,
    P_D_E0, P_D_E1, P_D_E2, P_D_E3, P_D_E4
} pstate_t;

pstate_t     ps = P_IDLE, drain_to = P_IDLE;
logic  [1:0] layer;            // 0 / 1 / 2 tile layers, 3 = sprites
logic  [4:0] col;
logic  [7:0] sr0, sr3, tlo;
logic  [7:0] yy;
logic  [7:0] sk;
logic  [7:0] sy0, sattr, scode;
logic  [7:0] dk_k, dk_sx;      // daikaiju: list entry, its x
logic        shalf;            // sprite cell: 0 = left (x), 1 = right (x + 8)
logic  [7:0] k_iss, k_cmp;
logic  [6:0] slot_busy;
logic  [1:0] slot_got [0:6];
logic [63:0] slot_w [0:6][0:1];
logic  [7:0] slot_x [0:6];
logic        slot_rev [0:6];
logic  [8:0] slot_base [0:6];
logic  [2:0] slot_boff [0:6];
logic  [2:0] islot = 3'd0, cslot = 3'd0;
logic        nxt_push;
item_t       nxt_new;

wire  [7:0] nspr   = dkj ? 8'hFF : 8'h7F;       // last sprite index (256 / 128 sprites)
wire  [7:0] t_attr = pr_o[4].b_q;
wire  [9:0] s_dy   = {2'b00, ly} + {2'b00, sy0} - 10'd240;
wire  [3:0] s_r    = sattr[7] ? 4'd15 - s_dy[3:0] : s_dy[3:0];
wire  [9:0] s_code = {sattr[5:4], scode};
wire        s_src  = shalf ^ sattr[6];          // flipped sprite: its right half comes first
wire [24:0] s_rowa = SPR_BASE + {9'd0, s_code, s_r[3], s_src, s_r[2:0], 1'b0};
wire [24:0] t_rowa = TILE_BASE + {8'd0, t_attr[3:0], tlo, yy[2:0], 1'b0};

function automatic logic [3:0] pen_at(input logic [7:0] lo, input logic [7:0] hi, input logic [1:0] s);
    pen_at = ~{hi[{1'b1, s}], hi[{1'b0, s}], lo[{1'b1, s}], lo[{1'b0, s}]};
endfunction

function automatic logic [31:0] row8(input logic [63:0] lo, input logic [63:0] hi, input logic [2:0] boff);
    logic [7:0] l0, l1, h0, h1;
    l0 = lo[{boff, 3'b000} +: 8];
    l1 = lo[{boff + 3'd1, 3'b000} +: 8];
    h0 = hi[{boff, 3'b000} +: 8];
    h1 = hi[{boff + 3'd1, 3'b000} +: 8];
    row8 = {pen_at(l1, h1, 2'd3), pen_at(l1, h1, 2'd2), pen_at(l1, h1, 2'd1), pen_at(l1, h1, 2'd0),
            pen_at(l0, h0, 2'd3), pen_at(l0, h0, 2'd2), pen_at(l0, h0, 2'd1), pen_at(l0, h0, 2'd0)};
endfunction

wire done_iss = k_iss == k_cmp;
wire dk_last  = {1'b0, dk_k} + 9'd1 == dk_cnt;

always_ff @(posedge clk) begin
    nxt_push = 1'b0;
    nxt_new  = nxt;
    if (take) nxt_v <= 1'b0;

    // completion, in issue order
    if (slot_busy[cslot] && slot_got[cslot] == 2'b11 && (!nxt_v || take) && ps != P_FILL) begin
        nxt_new.fill = 1'b0;
        nxt_new.rev  = slot_rev[cslot];
        nxt_new.x    = slot_x[cslot];
        nxt_new.base = slot_base[cslot];
        nxt_new.pens = row8(slot_w[cslot][0], slot_w[cslot][1], slot_boff[cslot]);
        nxt_push = 1'b1;
        slot_busy[cslot] <= 1'b0;
        k_cmp <= k_cmp + 8'd1;
        cslot <= (cslot == 3'd6) ? 3'd0 : cslot + 3'd1;
    end
    for (int s = 0; s < 7; s++)
        for (int q = 0; q < 2; q++)
            if (rom_rdy[2 + 2 * s + q] && ps != P_DRAIN) begin
                slot_w[s][q] <= rom_q;
                slot_got[s][q] <= 1'b1;
                vreq[2 + 2 * s + q] <= 1'b0;
            end

    case (ps)
        P_IDLE: ;
        P_FILL: if (!nxt_v || take) begin
            nxt_new.fill = 1'b1;
            nxt_new.rev  = 1'b0;
            nxt_new.x    = {col, 3'b000};
            nxt_new.base = 9'h1FF;
            nxt_new.pens = 32'd0;
            nxt_push = 1'b1;
            col <= col + 5'd1;
            if (col == 5'd31) begin layer <= 2'd0; ps <= P_L_SETUP; end
        end
        // layer scroll: y = scroll RAM byte 0, x = byte 3 of the layer's first column
        P_L_SETUP: if (dkj) begin
            // daikaiju: layer 0 = list pass under the sprites, layer 2 = list pass over them
            dk_k <= 8'd0;
            if (dk_cnt != 9'd0) ps <= P_D_E0;
            else if (layer == 2'd2) ps <= P_FLUSH;
            else begin layer <= 2'd3; sk <= nspr; ps <= P_S_B0; end
        end
        else begin vr5_a <= {1'b0, layer, 5'd0, 2'd0}; col <= 5'd0; ps <= P_L_S0; end
        // daikaiju list entry: y scroll, column base, x (then the tile as below)
        P_D_E0: begin vr7_a <= {dk_k, 2'd0}; ps <= P_D_E1; end
        P_D_E1: begin vr7_a <= {dk_k, 2'd1}; ps <= P_D_E2; end
        P_D_E2: begin vr7_a <= {dk_k, 2'd2}; yy <= ly + pr_o[7].b_q; ps <= P_D_E3; end
        P_D_E3: begin vr4_a <= {pr_o[7].b_q[6:0], yy[7:3], 1'b0}; ps <= P_D_E4; end
        P_D_E4: begin dk_sx <= pr_o[7].b_q; vr4_a <= {vr4_a[12:1], 1'b1}; ps <= P_T_LO; end
        P_L_S0: begin vr5_a <= {1'b0, layer, 5'd0, 2'd3}; ps <= P_L_S1; end
        P_L_S1: begin sr0 <= pr_o[5].b_q; ps <= P_L_S2; end
        P_L_S2: begin sr3 <= pr_o[5].b_q; yy <= ly + sr0; ps <= P_T_SCR; end
        // column: tile column base (byte 1), then its code / attribute in screen RAM
        P_T_SCR: begin vr5_a <= {1'b0, layer, col, 2'd1}; ps <= P_T_SCR2; end
        P_T_SCR2: ps <= P_T_BASE;
        P_T_BASE: begin vr4_a <= {pr_o[5].b_q[6:0], yy[7:3], 1'b0}; ps <= P_T_HI; end
        P_T_HI: begin vr4_a <= {vr4_a[12:1], 1'b1}; ps <= P_T_LO; end
        P_T_LO: begin tlo <= pr_o[4].b_q; ps <= P_T_ISSUE; end
        P_T_ISSUE: if (dkj && !dk_pass_ok(t_attr[7:4], layer[1])) begin
            // daikaiju: this tile belongs to the other pass
            dk_k <= dk_k + 8'd1;
            if (!dk_last) ps <= P_D_E0;
            else if (layer == 2'd2) ps <= P_FLUSH;
            else begin layer <= 2'd3; sk <= nspr; ps <= P_S_B0; end
        end
        else if (!slot_busy[islot]) begin
            // attribute on the RAM output now
            va[2 + 2 * islot] <= t_rowa;
            va[3 + 2 * islot] <= t_rowa + HALF;
            vreq[2 + 2 * islot] <= 1'b1;
            vreq[3 + 2 * islot] <= 1'b1;
            slot_busy[islot] <= 1'b1;
            slot_got[islot]  <= 2'd0;
            slot_x[islot]    <= dkj ? dk_sx : {col, 3'b000} + sr3;
            slot_rev[islot]  <= 1'b0;
            slot_base[islot] <= {1'b0, t_attr[7:4], 4'd0};
            slot_boff[islot] <= {yy[1:0], 1'b0};
            k_iss <= k_iss + 8'd1;
            islot <= (islot == 3'd6) ? 3'd0 : islot + 3'd1;
            col   <= col + 5'd1;
            dk_k  <= dk_k + 8'd1;
            if (dkj) begin
                if (!dk_last) ps <= P_D_E0;
                else if (layer == 2'd2) ps <= P_FLUSH;
                else begin layer <= 2'd3; sk <= nspr; ps <= P_S_B0; end
            end
            else if (col == 5'd31) begin
                if (layer == 2'd2) ps <= P_FLUSH;
                else if (layer == 2'd1) begin layer <= 2'd3; sk <= nspr; ps <= P_S_B0; end
                else begin layer <= layer + 2'd1; ps <= P_L_SETUP; end
            end
            else ps <= P_T_SCR;
        end

        // sprites, last to first: byte 0 = y (240 - y = top line), 1 = attribute, 2 = code, 3 = x
        P_S_B0: begin vr6_a <= {dkj ? sk[7] : 1'b0, sk[6:0], 2'd0}; ps <= P_S_B0W; end
        P_S_B0W: begin vr6_a <= {vr6_a[9:2], 2'd1}; ps <= P_S_TEST; end
        P_S_TEST: begin
            sy0 <= pr_o[6].b_q;
            vr6_a <= {vr6_a[9:2], 2'd2};
            ps <= P_S_B2;
        end
        P_S_B2: begin
            sattr <= pr_o[6].b_q;
            vr6_a <= {vr6_a[9:2], 2'd3};
            if (s_dy[9:4] != 6'd0) begin
                if (sk == 8'd0) begin layer <= 2'd2; ps <= P_L_SETUP; end
                else begin sk <= sk - 8'd1; ps <= P_S_B0; end
            end
            else ps <= P_S_B3;
        end
        P_S_B3: begin scode <= pr_o[6].b_q; ps <= P_S_B4; end
        P_S_B4: begin shalf <= 1'b0; ps <= P_S_ISSUE; end
        P_S_ISSUE: if (!slot_busy[islot]) begin
            // x (byte 3) on the RAM output since P_S_B4
            va[2 + 2 * islot] <= s_rowa;
            va[3 + 2 * islot] <= s_rowa + HALF;
            vreq[2 + 2 * islot] <= 1'b1;
            vreq[3 + 2 * islot] <= 1'b1;
            slot_busy[islot] <= 1'b1;
            slot_got[islot]  <= 2'd0;
            slot_x[islot]    <= pr_o[6].b_q + {4'd0, shalf, 3'b000};
            slot_rev[islot]  <= sattr[6];
            slot_base[islot] <= {1'b1, sattr[3:0], 4'd0};
            slot_boff[islot] <= {s_r[1:0], 1'b0};
            k_iss <= k_iss + 8'd1;
            islot <= (islot == 3'd6) ? 3'd0 : islot + 3'd1;
            shalf <= 1'b1;
            if (shalf) begin
                if (sk == 8'd0) begin layer <= 2'd2; ps <= P_L_SETUP; end
                else begin sk <= sk - 8'd1; ps <= P_S_B0; end
            end
        end
        P_FLUSH: if (done_iss) ps <= P_DONE;
        P_DONE: ;
        P_DRAIN: begin
            if (vreq == 14'd0 || vreq == (rom_rdy[15:2] & vreq)) ps <= drain_to;
            vreq <= vreq & ~rom_rdy[15:2];
        end
        default: ps <= P_IDLE;
    endcase

    if (nxt_push) begin nxt <= nxt_new; nxt_v <= 1'b1; end

    if (run_rst) begin
        nxt_v <= 1'b0; vreq <= 14'd0; ps <= P_IDLE; slot_busy <= 7'd0; k_iss <= 8'd0; k_cmp <= 8'd0;
        islot <= 3'd0; cslot <= 3'd0; col <= 5'd0;
    end
    else if (line_start) begin
        nxt_v     <= 1'b0;
        slot_busy <= 7'd0;
        k_iss     <= 8'd0;
        k_cmp     <= 8'd0;
        islot     <= 3'd0;
        cslot     <= 3'd0;
        col       <= 5'd0;
        drain_to  <= rv_vis ? P_FILL : P_IDLE;
        ps        <= (vreq != 14'd0) ? P_DRAIN : rv_vis ? P_FILL : P_IDLE;
    end
end

/////////////////////////////  Display  /////////////////////////////
// pixel = 8 clocks: line buffer at ph 0, colour PROMs through the LUT store at ph 1 / 2 / 3 (red, green, blue:
// 4 bits each through resistor weights 0x0E / 0x1F / 0x43 / 0x8F)

function automatic logic [7:0] dac4(input logic [3:0] n);
    dac4 = (n[0] ? 8'h0E : 8'h00) + (n[1] ? 8'h1F : 8'h00) + (n[2] ? 8'h43 : 8'h00) + (n[3] ? 8'h8F : 8'h00);
endfunction

wire [8:0] lb_q = {pr_o[3].a_q[0], pr_o[2].a_q};
logic [3:0] cr, cg, cb;

always_comb lut_a = {3'b000, ph == 3'd1 ? 2'd0 : ph == 3'd2 ? 2'd1 : 2'd2, lb_q};

always_ff @(posedge clk) begin
    if (ph == 3'd2) cr <= lut_d[3:0];
    if (ph == 3'd3) cg <= lut_d[3:0];
    if (ph == 3'd4) cb <= lut_d[3:0];
    if (ce_pix) begin
        video_hblank <= hb_now;
        video_vblank <= vb_now;
        video_hs     <= hs_now;
        video_vs     <= vs_now;
        if (hb_now || vb_now || !built) begin
            video_r <= 8'd0; video_g <= 8'd0; video_b <= 8'd0;
        end
        else begin
            video_r <= dac4(cr); video_g <= dac4(cg); video_b <= dac4(cb);
        end
    end
end

endmodule
