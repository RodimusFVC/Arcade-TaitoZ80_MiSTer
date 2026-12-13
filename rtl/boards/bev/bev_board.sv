//============================================================================
//  bev_board - Taito Big Event Golf board (bigevglf, bigevglfj)
//  Copyright (C) 2026 Rodimus
//  Based on MAME bigevglf.cpp (Jaroslaw Burczynski, Tomasz Slanina, BSD-3-Clause)
//
//  Clock 48 MHz: main / sub Z80 5 MHz (10 / 2: 5 / 48 fractional), sound Z80 4 MHz (8 / 2), YM2149 / MSM5232 2 MHz,
//  68705 2 MHz (10 / 5), pixel 6 MHz, raster 384 x 262, visible 256 x 224 (lines 16-239). No divider is verified;
//  pixel clock / raster unknown #unverified.
//  Pools: z80_0 main, z80_1 sound, z80_2 sub, mc68705p3_0, ay8910_0. RAM blocks: 0 main RAM 4K (c000), 1 sound RAM
//  2K, 2 / 3 line buffer (palette index bits 7-0 / 9-8), 4 palette RAM 2K (e000: low bytes 0x000, high 0x400),
//  5 sprite templates 2K (e800), 6 sub RAM 2K (4000), 7 main / sub shared RAM 1K (main d800, sub 8000), 8 sprite
//  RAM 192 (f840).
//  Frame buffer: 4 planes x 64K in DDR3 (dispatcher fb_* port -> ddr_rom RAM_WR at index-0 0x100000 + plane x
//  0x10000); the main CPU reads it through ROM channel 1 (row cache dropped on every frame buffer write), the
//  renderer reads the visible plane's line as 32 rows.
//  Program store (dispatcher block RAM, prog_a / prog_q): main 0000-bfff, sound 0000-bfff, sub 0000-3fff.
//  ROM channels: 0 main bank window d000-d7ff (ROM 0x10000 + bank x 0x800, DDR3), 1 frame buffer CPU reads, 2-9 eight
//  frame buffer row slots, 10-13 / 14-17 two sprite tile slots (the four plane quarters of one 8-pixel row).
//  Index 0: maincpu 0x00000, audiocpu 0x50000, sub 0x60000, gfx 0x78000.
//  Sound chip slot (chip_pool_pkg): msm5232_0 (no TA7630 on this board).
//  Trackball (sub ports 02 / 03 = X / Y of the player sub port 08 bit 2 selects) from the top level's controllers on
//  `trackball` = {P2 Y, P2 X, P1 Y, P1 X}.
//  GAPS (see the core note): sub port 04 bit 5 "must toggle"
//  (source unknown): here = vertical blank #unverified. Main port 06 bits 6-7 (said to be 10 MHz / 2): 0.
//  Sound IRQ 120 Hz (rate unknown) #unverified.
//============================================================================

module bev_board
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    input  logic  [7:0] game_flags2,
    output logic        ce_pix,

    input  logic [63:0] in_ports,
    input  logic [31:0] trackball,      // {P2 Y, P2 X, P1 Y, P1 X}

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

    output ram_pool_pkg::pram_i_t [9:0] pr_i,
    input  ram_pool_pkg::pram_o_t [9:0] pr_o,

    output logic [23:0]       rom_req,
    output logic [23:0][24:0] rom_addr,
    input  logic [23:0]       rom_rdy,
    input  logic [63:0]       rom_q,

    output logic [2:0][15:0]  prog_a,
    input  logic [2:0][7:0]   prog_q,

    output logic        fb_we,
    output logic [17:0] fb_addr,
    output logic  [7:0] fb_din,
    input  logic        fb_busy,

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
localparam logic [24:0] GFX_BASE  = 25'h78000;
localparam logic [24:0] FB_BASE   = 25'h100000;

wire built   = game_flags2 == 8'd0;
wire run_rst = reset || !built;

logic        mreq, freq;
logic [24:0] maddr, faddr;
logic [17:2] vreq = 16'd0;
logic [24:0] va [2:17];
always_comb begin
    rom_req = {6'd0, vreq, freq, mreq};
    rom_addr = '0;
    rom_addr[0] = maddr;
    rom_addr[1] = faddr;
    for (int k = 2; k <= 17; k++) rom_addr[k] = va[k];
end

/////////////////////////////  Clock enables  /////////////////////////////

logic [3:0] div12 = 4'd0;
logic [4:0] div24 = 5'd0;
logic [2:0] ph    = 3'd0;
logic [5:0] acc5  = 6'd0;
logic       ce5   = 1'b0;

always_ff @(posedge clk) begin
    div12 <= (div12 == 4'd11) ? 4'd0 : div12 + 4'd1;
    div24 <= (div24 == 5'd23) ? 5'd0 : div24 + 5'd1;
    ph    <= ph + 3'd1;
    ce5   <= 1'b0;
    if (acc5 >= 6'd43) begin acc5 <= acc5 - 6'd43; ce5 <= !pause; end     // 5 / 48 of the clocks
    else acc5 <= acc5 + 6'd5;
end

wire ce4    = div12 == 4'd0 && !pause;
wire ce2    = div24 == 5'd0 && !pause;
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
wire        m_iowr = !z80_0_o.iorq_n && !z80_0_o.wr_n && z80_0_o.m1_n;
wire        m_ack  = !z80_0_o.m1_n && !z80_0_o.iorq_n;

logic m_wr_q = 1'b0, m_iowr_q = 1'b0;
always_ff @(posedge clk) begin m_wr_q <= m_wr; m_iowr_q <= m_iowr; end
wire m_wr_stb   = m_wr && !m_wr_q;
wire m_iowr_stb = m_iowr && !m_iowr_q;

wire sel_rom  = ma[15:14] != 2'b11;
wire sel_ram  = ma[15:12] == 4'hC;
wire sel_bank = ma[15:11] == 5'b11010;               // d000-d7ff
wire sel_shr  = ma[15:10] == 6'b110110;              // d800-dbff
wire sel_pal  = ma[15:11] == 5'b11100;               // e000-e7ff
wire sel_tpl  = ma[15:11] == 5'b11101;               // e800-efff
wire sel_vid  = ma[15:8] == 8'hF0;                   // f000-f0ff
wire sel_spr  = ma >= 16'hF840 && ma <= 16'hF8FF;

logic [7:0] bank = 8'd0, vbank = 8'd0;
logic [1:0] plane_sel = 2'd0, plane_vis = 2'd0;
logic [1:0] ls74 = 2'd0;

wire [17:0] vid_a = {plane_sel, vbank, ma[7:0]};

// frame buffer writes are posted through a 4-entry queue (the CPU waits only when it is full); a CPU read waits until
// the queue is empty (DDR3 keeps write -> read order), then reads through channel 1, whose row is dropped on each write
logic [25:0] fq [0:3];
logic  [1:0] fq_wp = 2'd0, fq_rp = 2'd0;
logic  [2:0] fq_n = 3'd0;
logic        fq_done = 1'b0;                            // this write cycle's byte is queued
wire         fq_push = m_wr && sel_vid && !fq_done && fq_n != 3'd4;
wire         fb_pend = fq_n != 3'd0;
assign fb_we   = fb_pend && !fb_busy;
assign fb_addr = fq[fq_rp][25:8];
assign fb_din  = fq[fq_rp][7:0];

logic [7:0] m_rom_q, m_fb_q;
logic       m_wait_n, m_fb_wait_n;

taitoz80_romline main_rom
(
    .clk(clk), .reset(run_rst), .rd(m_rd && sel_bank), .addr(MAIN_BASE + 25'h10000 + {6'd0, bank, ma[10:0]}),
    .q(m_rom_q), .wait_n(m_wait_n), .req(mreq), .req_addr(maddr), .rdy(rom_rdy[0]), .rdq(rom_q)
);

taitoz80_romline fb_rd
(
    .clk(clk), .reset(run_rst || fq_push), .rd(m_rd && sel_vid && !fb_pend), .addr(FB_BASE + {7'd0, vid_a}),
    .q(m_fb_q), .wait_n(m_fb_wait_n), .req(freq), .req_addr(faddr), .rdy(rom_rdy[1]), .rdq(rom_q)
);

logic m_irq = 1'b0;
always_ff @(posedge clk) begin
    if (run_rst) m_irq <= 1'b0;
    else if (vblank_irq) m_irq <= 1'b1;
    else if (m_ack) m_irq <= 1'b0;
end

logic [7:0] m_di;
always_comb begin
    m_di = 8'h00;
    if (m_ack)                                           m_di = 8'hFF;
    else if (!z80_0_o.iorq_n)                            m_di = ma[7:0] == 8'h06 ? {6'd0, ls74} : 8'h00;
    else if (sel_rom)                                    m_di = prog_q[0];
    else if (sel_ram)                                    m_di = pr_o[0].a_q;
    else if (sel_bank)                                   m_di = m_rom_q;
    else if (sel_shr)                                    m_di = pr_o[7].a_q;
    else if (sel_vid)                                    m_di = m_fb_q;
    else if (sel_spr)                                    m_di = pr_o[8].a_q;
end

assign z80_0_i.reset_n = !run_rst;
assign z80_0_i.ce      = ce5;
assign z80_0_i.wait_n  = m_wait_n && m_fb_wait_n && !(m_wr && sel_vid && !fq_done && fq_n == 3'd4)
                      && !(m_rd && sel_vid && fb_pend);
assign z80_0_i.int_n   = !m_irq;
assign z80_0_i.nmi_n   = 1'b1;
assign z80_0_i.di      = m_di;

/////////////////////////////  Sub CPU  /////////////////////////////

wire [15:0] xa     = z80_2_o.a;
wire        x_mreq = !z80_2_o.mreq_n && z80_2_o.rfsh_n;
wire        x_rd   = x_mreq && !z80_2_o.rd_n;
wire        x_wr   = x_mreq && !z80_2_o.wr_n;
wire        x_iord = !z80_2_o.iorq_n && !z80_2_o.rd_n && z80_2_o.m1_n;
wire        x_iowr = !z80_2_o.iorq_n && !z80_2_o.wr_n && z80_2_o.m1_n;
wire        x_ack  = !z80_2_o.m1_n && !z80_2_o.iorq_n;

logic x_iord_q = 1'b0, x_iowr_q = 1'b0;
always_ff @(posedge clk) begin x_iord_q <= x_iord; x_iowr_q <= x_iowr; end
wire x_iord_stb = x_iord && !x_iord_q;
wire x_iowr_stb = x_iowr && !x_iowr_q;
wire [7:0] xp = xa[7:0];

wire x_sel_ram = xa[15:11] == 5'b01000;              // 4000-47ff
wire x_sel_shr = xa[15:10] == 6'b100000;             // 8000-83ff

logic [7:0] mcu_latch, mcu_status, mcu_pa_in;
logic [3:0] mcu_pc_in;
logic       mcu_irq_n;

taitoz80_mcuhost mcuhost
(
    .clk(clk), .reset(run_rst),
    .host_wr(x_iowr_stb && xp == 8'h0C), .host_rd(x_iord_stb && xp == 8'h0B),
    .host_d(z80_2_o.dout), .mcu_latch(mcu_latch), .status(mcu_status),
    .pa_out(mc68705p3_0_o.pa_out), .pb_out(mc68705p3_0_o.pb_out), .pa_in(mcu_pa_in), .pc_in(mcu_pc_in),
    .irq_n(mcu_irq_n)
);

assign mc68705p3_0_i.reset    = run_rst;
assign mc68705p3_0_i.ce_4m    = ce2;
assign mc68705p3_0_i.irq_n    = mcu_irq_n;
assign mc68705p3_0_i.pa_in    = mcu_pa_in;
assign mc68705p3_0_i.pb_in    = 8'hFF;
assign mc68705p3_0_i.pc_in    = {4'hF, mcu_pc_in};     // P3: port C is bits 3:0
assign mc68705p3_0_i.rom_wr   = 1'b0;
assign mc68705p3_0_i.rom_addr = 12'd0;
assign mc68705p3_0_i.rom_data = 8'd0;
assign mc68705p3_0_i.pd_in    = 8'hFF;              // R3-only fields of the pool type: tied (P3)
assign mc68705p3_0_i.an_in    = 32'hFFFFFFFF;

// sound latches: 1 sub -> sound (sub port 20 write, d800 read), 2 sound -> sub (d800 write, sub port 20 read)
logic [7:0] latch1 = 8'd0, latch2 = 8'd0;
logic       pend1 = 1'b0, pend2 = 1'b0;
wire  [7:0] snd_state = {6'd0, pend2, !pend1};

logic x_irq = 1'b0;
always_ff @(posedge clk) begin
    if (run_rst) x_irq <= 1'b0;
    else if (vblank_irq) x_irq <= 1'b1;
    else if (x_ack) x_irq <= 1'b0;
end

// sub port 08 bit 2: trackball player select (other bits unknown)
logic psel = 1'b0;
always_ff @(posedge clk) begin
    if (run_rst) psel <= 1'b0;
    else if (x_iowr_stb && xp == 8'h08) psel <= z80_2_o.dout[2];
end

logic [7:0] x_io;
always_comb begin
    x_io = 8'h00;
    case (xp)
        8'h00: x_io = in_ports[31:24];                                  // PORT00
        8'h02: x_io = psel ? trackball[23:16] : trackball[ 7: 0];       // trackball X
        8'h03: x_io = psel ? trackball[31:24] : trackball[15: 8];       // trackball Y
        8'h04: x_io = {2'b00, vb_now, mcu_status[1], mcu_status[0], 1'b0, in_ports[33:32]};
        8'h05: x_io = in_ports[ 7: 0];                                  // DSW1
        8'h06: x_io = in_ports[15: 8];                                  // DSW2
        8'h0B: x_io = mcu_latch;
        8'h20: x_io = latch2;
        8'h21: x_io = snd_state;
        default: ;
    endcase
end

logic [7:0] x_di;
always_comb begin
    x_di = 8'h00;
    if (x_ack)             x_di = 8'hFF;
    else if (x_iord)       x_di = x_io;
    else if (!xa[15] && !xa[14]) x_di = prog_q[2];
    else if (x_sel_ram)    x_di = pr_o[6].a_q;
    else if (x_sel_shr)    x_di = pr_o[7].b_q;
end

assign z80_2_i.reset_n = !run_rst;
assign z80_2_i.ce      = ce5;
assign z80_2_i.wait_n  = 1'b1;
assign z80_2_i.int_n   = !x_irq;
assign z80_2_i.nmi_n   = 1'b1;
assign z80_2_i.di      = x_di;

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

// 0000-bfff ROM, c000-c7ff RAM, c800 YM2149, ca00 MSM5232, d800 latch, da00 status / NMI on, dc00 NMI off, de00 DAC
wire s_sel_rom = sa[15:14] != 2'b11;
wire s_sel_ram = sa[15:11] == 5'b11000;
wire s_sel_ay  = sa[15:1] == 15'h6400;
wire s_sel_msm = sa[15:4] == 12'hCA0 && sa[3:0] <= 4'hD;
wire s_sel_lat = sa == 16'hD800;

assign prog_a = {xa, sa, ma};

logic [18:0] tmr = 19'd0;
logic        s_irq = 1'b0, nmi_en = 1'b0;
logic  [7:0] dac = 8'h80;

always_ff @(posedge clk) begin
    if (run_rst) begin
        tmr <= 19'd0; s_irq <= 1'b0; nmi_en <= 1'b0; dac <= 8'h80;
        latch1 <= 8'd0; latch2 <= 8'd0; pend1 <= 1'b0; pend2 <= 1'b0;
        bank <= 8'd0; vbank <= 8'd0; plane_sel <= 2'd0; plane_vis <= 2'd0; ls74 <= 2'd0;
        fq_wp <= 2'd0; fq_rp <= 2'd0; fq_n <= 3'd0; fq_done <= 1'b0;
    end
    else begin
        // sound timer IRQ 120 Hz (400000 clocks)
        if (!pause) tmr <= (tmr == 19'd399999) ? 19'd0 : tmr + 19'd1;
        if (!pause && tmr == 19'd399999) s_irq <= 1'b1;
        else if (s_ack) s_irq <= 1'b0;
        if (x_iowr_stb && xp == 8'h20) begin latch1 <= z80_2_o.dout; pend1 <= 1'b1; end
        if (s_rd_stb && s_sel_lat) pend1 <= 1'b0;
        if (s_wr_stb && s_sel_lat) begin latch2 <= z80_1_o.dout; pend2 <= 1'b1; end
        if (x_iord_stb && xp == 8'h20) pend2 <= 1'b0;
        if (s_wr_stb && sa == 16'hDA00) nmi_en <= 1'b1;
        if (s_wr_stb && sa == 16'hDC00) nmi_en <= 1'b0;
        if (s_wr_stb && sa == 16'hDE00) dac <= z80_1_o.dout;
        // main CPU ports
        if (m_iowr_stb) begin
            case (ma[7:0])
                8'h01: begin plane_sel <= {z80_0_o.dout[2], z80_0_o.dout[0]}; plane_vis <= {z80_0_o.dout[3], z80_0_o.dout[1]}; end
                8'h02: bank <= z80_0_o.dout;
                8'h03: ls74[0] <= 1'b1;
                8'h04: ls74[1] <= 1'b0;
                8'h05: vbank <= z80_0_o.dout;
                default: ;
            endcase
        end
        if (x_iowr_stb && xp[7:3] == 5'b00010) ls74[0] <= 1'b0;      // sub 10-17
        if (x_iowr_stb && xp[7:3] == 5'b00011) ls74[1] <= 1'b1;      // sub 18-1f
        // frame buffer write
        if (fq_push) begin fq[fq_wp] <= {vid_a, z80_0_o.dout}; fq_wp <= fq_wp + 2'd1; fq_done <= 1'b1; end
        if (!m_wr) fq_done <= 1'b0;
        if (fb_we) fq_rp <= fq_rp + 2'd1;
        fq_n <= fq_n + {2'd0, fq_push} - {2'd0, fb_we};
    end
end

logic [7:0] s_di;
always_comb begin
    s_di = 8'h00;
    if (s_ack)               s_di = 8'hFF;
    else if (s_sel_rom)      s_di = prog_q[1];
    else if (s_sel_ram)      s_di = pr_o[1].a_q;
    else if (s_sel_lat)      s_di = latch1;
    else if (sa == 16'hDA00) s_di = snd_state;
end

assign z80_1_i.reset_n = !run_rst;
assign z80_1_i.ce      = ce4;
assign z80_1_i.wait_n  = 1'b1;
assign z80_1_i.int_n   = !s_irq;
assign z80_1_i.nmi_n   = !(pend1 && nmi_en);
assign z80_1_i.di      = s_di;

wire ay_wr = s_wr_stb && s_sel_ay;
assign ay8910_0_i.rst    = run_rst;
assign ay8910_0_i.ce     = ce2;
assign ay8910_0_i.sel    = 1'b1;
assign ay8910_0_i.bdir   = ay_wr;
assign ay8910_0_i.bc2    = 1'b1;
assign ay8910_0_i.bc1    = ay_wr && !sa[0];
assign ay8910_0_i.din    = z80_1_o.dout;
assign ay8910_0_i.ioa_in = 8'hFF;
assign ay8910_0_i.iob_in = 8'hFF;
assign ay8910_0_i.ym     = 1'b1;

wire msm_bus = s_wr && s_sel_msm;
assign msm5232_0_i.rst    = run_rst;
assign msm5232_0_i.ce     = ce2;
assign msm5232_0_i.sreset = 1'b0;
assign msm5232_0_i.cs_n   = !msm_bus;
assign msm5232_0_i.wr_n   = !msm_bus;
assign msm5232_0_i.a      = sa[3:0];
assign msm5232_0_i.din    = z80_1_o.dout;

// YM2149 x 0.15, MSM5232 x 1.0 each output, DAC x 0.5 (1.0 = 32768)
logic signed [23:0] p_ay;
logic signed [19:0] mix_sum;
always_comb begin
    p_ay    = $signed(ay8910_0_o.mix) * 24'sd19;
    mix_sum = $signed(p_ay[23:7]) + $signed(msm5232_0_o.g1_2) + $signed(msm5232_0_o.g1_4) + $signed(msm5232_0_o.g1_8)
            + $signed(msm5232_0_o.g1_16) + $signed(msm5232_0_o.g2_2) + $signed(msm5232_0_o.g2_4)
            + $signed(msm5232_0_o.g2_8) + $signed(msm5232_0_o.g2_16) + ($signed({1'b0, dac}) * 20'sd128 - 20'sd16384);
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
logic [9:0] lb_wd;
wire  [8:0] lb_ra = {vcnt[0], crt_flip ? ~hcnt[7:0] : hcnt[7:0]};

logic [10:0] vr5_a;
logic  [7:0] vr8_a;
logic [10:0] pal_ra;
wire   [7:0] spr_off = ma[7:0] - 8'h40;

always_comb begin
    pr_i = '0;
    pr_i[0].a_addr = {4'd0, ma[11:0]};
    pr_i[0].a_d    = z80_0_o.dout;
    pr_i[0].a_we   = m_wr && sel_ram;
    pr_i[0].b_addr = {4'd0, hs_address[11:0]};
    pr_i[0].b_d    = hs_data_in;
    pr_i[0].b_we   = hs_write && hs_address[15:12] == 4'hC;

    pr_i[1].a_addr = {5'd0, sa[10:0]};
    pr_i[1].a_d    = z80_1_o.dout;
    pr_i[1].a_we   = s_wr && s_sel_ram;

    pr_i[2].a_addr = {7'd0, lb_ra};
    pr_i[2].b_addr = {7'd0, lb_wa};
    pr_i[2].b_d    = lb_wd[7:0];
    pr_i[2].b_we   = lb_we;
    pr_i[3].a_addr = {7'd0, lb_ra};
    pr_i[3].b_addr = {7'd0, lb_wa};
    pr_i[3].b_d    = {6'd0, lb_wd[9:8]};
    pr_i[3].b_we   = lb_we;

    pr_i[4].a_addr = {5'd0, ma[10:0]};
    pr_i[4].a_d    = z80_0_o.dout;
    pr_i[4].a_we   = m_wr && sel_pal;
    pr_i[4].b_addr = {5'd0, pal_ra};

    pr_i[5].a_addr = {5'd0, ma[10:0]};
    pr_i[5].a_d    = z80_0_o.dout;
    pr_i[5].a_we   = m_wr && sel_tpl;
    pr_i[5].b_addr = {5'd0, vr5_a};

    pr_i[6].a_addr = {5'd0, xa[10:0]};
    pr_i[6].a_d    = z80_2_o.dout;
    pr_i[6].a_we   = x_wr && x_sel_ram;

    pr_i[7].a_addr = {6'd0, ma[9:0]};
    pr_i[7].a_d    = z80_0_o.dout;
    pr_i[7].a_we   = m_wr && sel_shr;
    pr_i[7].b_addr = {6'd0, xa[9:0]};
    pr_i[7].b_d    = z80_2_o.dout;
    pr_i[7].b_we   = x_wr && x_sel_shr;

    pr_i[8].a_addr = {8'd0, spr_off};
    pr_i[8].a_d    = z80_0_o.dout;
    pr_i[8].a_we   = m_wr && sel_spr;
    pr_i[8].b_addr = {8'd0, vr8_a};
end

assign hs_data_out = pr_o[0].b_q;

/////////////////////////////  Line renderer  /////////////////////////////
// During line V the renderer builds line V + 1 in the other half of the line buffer: the visible plane's line
// (32 rows of 8 pixels, palette index = the byte, opaque), then sprites 47..0 (sprite 0 on top): 2 x 8 tiles of 8 x 8
// from the template RAM (code x 16 + tile: low byte, + 0x400: high nibble), palette 0x200 + colour x 16, pen 0
// transparent, clipped at x 256.

logic [8:0] rv = 9'd0;
wire  [8:0] rv_next = (vcnt >= 9'd260) ? vcnt - 9'd260 : vcnt + 9'd2;
always_ff @(posedge clk) if (line_start) rv <= rv_next;
wire        rv_vis  = rv_next >= 9'd16 && rv_next <= 9'd239;

typedef struct packed {
    logic        fb;        // frame buffer row: 8 x 8-bit palette indices, opaque
    logic  [8:0] x;
    logic  [9:0] base;
    logic [63:0] data;      // fb: index of pixel i at [8i +: 8]; sprite: pen of pixel i at [4i +: 4]
} item_t;

item_t      nxt, cur;
logic       nxt_v = 1'b0, cur_v = 1'b0;
logic [2:0] wi;

wire [7:0] fbpix = cur.data[{wi, 3'b000} +: 8];
wire [3:0] pen   = cur.data[{1'b0, wi, 2'b00} +: 4];
wire [8:0] wx    = cur.x + {6'd0, wi};
wire       blank = !cur.fb && cur.data[31:0] == 32'd0;

always_comb begin
    lb_wa = {rv[0], wx[7:0]};
    lb_wd = cur.fb ? {2'b00, fbpix} : cur.base | {6'd0, pen};
    lb_we = cur_v && !wx[8] && (cur.fb || pen != 4'd0);
end

wire take = !cur_v || wi == 3'd7 || blank;

always_ff @(posedge clk) begin
    if (line_start) begin cur_v <= 1'b0; wi <= 3'd0; end
    else if (take) begin cur_v <= nxt_v; cur <= nxt; wi <= 3'd0; end
    else wi <= wi + 3'd1;
end

typedef enum logic [3:0] {
    P_IDLE, P_FB, P_S_B0, P_S_B1, P_S_B2, P_S_B3, P_S_TEST, P_S_T0, P_S_T1, P_S_T2, P_S_ISSUE, P_FLUSH, P_DONE, P_DRAIN
} pstate_t;

pstate_t     ps = P_IDLE, drain_to = P_IDLE;
logic  [5:0] fk;               // frame buffer rows issued
logic  [2:0] fs_i = 3'd0, fs_c = 3'd0;
logic  [7:0] fs_busy;
logic [63:0] fs_w [0:7];
logic  [7:0] fs_got;
logic  [7:0] fs_x [0:7];
logic  [5:0] sk;
logic  [7:0] sy, scode, scol;
logic        st;               // tile 0 / 1 of the sprite row
logic  [7:0] tlo;
logic  [1:0] ss_busy;
logic  [3:0] ss_got [0:1];
logic  [7:0] ss_b [0:1][0:3];
logic  [2:0] ss_row [0:1];
logic  [8:0] ss_x [0:1];
logic  [3:0] ss_col [0:1];
logic        ss_i = 1'b0, ss_c = 1'b0;
logic  [7:0] k_iss, k_cmp;
logic        nxt_push;
item_t       nxt_new;

wire [9:0] s_dy  = {2'b00, rv[7:0]} + {2'b00, sy} - 10'd200;
wire [9:0] j_off = {scode[5:0], s_dy[5:3], st};                 // template entry (code x 16 + tile, codes 0-63)

function automatic logic [31:0] tile8(input logic [7:0] q0, input logic [7:0] q1, input logic [7:0] q2,
                                      input logic [7:0] q3);
    // plane 0 (pen msb) = quarter 0; pixel 0 = bit 7
    for (int i = 0; i < 8; i++) tile8[4 * i +: 4] = {q0[7 - i], q1[7 - i], q2[7 - i], q3[7 - i]};
endfunction

wire done_iss = k_iss == k_cmp && fs_busy == 8'd0;

always_ff @(posedge clk) begin
    nxt_push = 1'b0;
    nxt_new  = nxt;
    if (take) nxt_v <= 1'b0;

    // completions in order: frame buffer rows first (they are issued first), then sprite tiles
    if (fs_busy[fs_c] && fs_got[fs_c] && (!nxt_v || take)) begin
        nxt_new.fb   = 1'b1;
        nxt_new.x    = {1'b0, fs_x[fs_c]};
        nxt_new.base = 10'd0;
        nxt_new.data = fs_w[fs_c];
        nxt_push = 1'b1;
        fs_busy[fs_c] <= 1'b0;
        fs_c <= fs_c + 3'd1;
    end
    else if (fs_busy == 8'd0 && ss_busy[ss_c] && ss_got[ss_c] == 4'b1111 && (!nxt_v || take)) begin
        nxt_new.fb   = 1'b0;
        nxt_new.x    = ss_x[ss_c];
        nxt_new.base = {2'b10, ss_col[ss_c], 4'd0};
        nxt_new.data = {32'd0, tile8(ss_b[ss_c][0], ss_b[ss_c][1], ss_b[ss_c][2], ss_b[ss_c][3])};
        nxt_push = 1'b1;
        ss_busy[ss_c] <= 1'b0;
        k_cmp <= k_cmp + 8'd1;
        ss_c <= !ss_c;
    end
    for (int s = 0; s < 8; s++)
        if (rom_rdy[2 + s] && ps != P_DRAIN) begin fs_w[s] <= rom_q; fs_got[s] <= 1'b1; vreq[2 + s] <= 1'b0; end
    for (int s = 0; s < 2; s++)
        for (int q = 0; q < 4; q++)
            if (rom_rdy[10 + 4 * s + q] && ps != P_DRAIN) begin
                ss_b[s][q] <= rom_q[{ss_row[s], 3'b000} +: 8];
                ss_got[s][q] <= 1'b1;
                vreq[10 + 4 * s + q] <= 1'b0;
            end

    case (ps)
        P_IDLE: ;
        // the visible plane's line, 32 rows through eight one-word slots
        P_FB: if (fk == 6'd32) begin sk <= 6'd47; ps <= P_S_B0; end
              else if (!fs_busy[fs_i]) begin
            va[2 + fs_i]   <= FB_BASE + {7'd0, plane_vis, rv[7:0], fk[4:0], 3'b000};
            vreq[2 + fs_i] <= 1'b1;
            fs_busy[fs_i]  <= 1'b1;
            fs_got[fs_i]   <= 1'b0;
            fs_x[fs_i]     <= {fk[4:0], 3'b000};
            fs_i <= fs_i + 3'd1;
            fk   <= fk + 6'd1;
        end
        // sprites 47..0: y, code, colour, x
        P_S_B0: begin vr8_a <= {sk, 2'd0}; ps <= P_S_B1; end
        P_S_B1: begin vr8_a <= {sk, 2'd1}; ps <= P_S_B2; end
        P_S_B2: begin vr8_a <= {sk, 2'd2}; sy <= pr_o[8].b_q; ps <= P_S_B3; end
        P_S_B3: begin vr8_a <= {sk, 2'd3}; scode <= pr_o[8].b_q; ps <= P_S_TEST; end
        P_S_TEST: begin
            scol <= pr_o[8].b_q;
            st   <= 1'b0;
            if (s_dy[9:6] == 4'd0) ps <= P_S_T0;
            else if (sk == 6'd0) ps <= P_FLUSH;
            else begin sk <= sk - 6'd1; ps <= P_S_B0; end
        end
        // template entry: low byte, then high nibble (+ 0x400); x on the sprite RAM output since P_S_TEST
        P_S_T0: begin vr5_a <= {1'b0, j_off}; ps <= P_S_T1; end
        P_S_T1: begin vr5_a <= {1'b1, j_off}; ps <= P_S_T2; end
        P_S_T2: begin tlo <= pr_o[5].b_q; ps <= P_S_ISSUE; end
        P_S_ISSUE: if (!ss_busy[ss_i]) begin
            for (int q = 0; q < 4; q++) begin
                va[10 + 4 * ss_i + q]   <= GFX_BASE + {q[1:0], 15'd0} + {10'd0, pr_o[5].b_q[3:0], tlo, s_dy[2:0]};
                vreq[10 + 4 * ss_i + q] <= 1'b1;
            end
            ss_busy[ss_i] <= 1'b1;
            ss_got[ss_i]  <= 4'd0;
            ss_row[ss_i]  <= s_dy[2:0];
            ss_x[ss_i]    <= {1'b0, pr_o[8].b_q} + {5'd0, st, 3'b000};
            ss_col[ss_i]  <= scol[3:0];
            ss_i  <= !ss_i;
            k_iss <= k_iss + 8'd1;
            st    <= 1'b1;
            if (st) begin
                if (sk == 6'd0) ps <= P_FLUSH;
                else begin sk <= sk - 6'd1; ps <= P_S_B0; end
            end
            else ps <= P_S_T0;
        end
        P_FLUSH: if (done_iss) ps <= P_DONE;
        P_DONE: ;
        P_DRAIN: begin
            if (vreq == 16'd0 || vreq == (rom_rdy[17:2] & vreq)) ps <= drain_to;
            vreq <= vreq & ~rom_rdy[17:2];
        end
        default: ps <= P_IDLE;
    endcase

    if (nxt_push) begin nxt <= nxt_new; nxt_v <= 1'b1; end

    if (run_rst) begin
        nxt_v <= 1'b0; vreq <= 16'd0; ps <= P_IDLE; fs_busy <= 8'd0; ss_busy <= 2'd0; k_iss <= 8'd0; k_cmp <= 8'd0;
        fs_i <= 3'd0; fs_c <= 3'd0; ss_i <= 1'b0; ss_c <= 1'b0; fk <= 6'd0;
    end
    else if (line_start) begin
        nxt_v    <= 1'b0;
        fs_busy  <= 8'd0;
        ss_busy  <= 2'd0;
        k_iss    <= 8'd0;
        k_cmp    <= 8'd0;
        fs_i     <= 3'd0;
        fs_c     <= 3'd0;
        ss_i     <= 1'b0;
        ss_c     <= 1'b0;
        fk       <= 6'd0;
        drain_to <= rv_vis ? P_FB : P_IDLE;
        ps       <= (vreq != 16'd0) ? P_DRAIN : rv_vis ? P_FB : P_IDLE;
    end
end

/////////////////////////////  Display  /////////////////////////////
// pixel = 8 clocks: line buffer at ph 0, palette RAM low byte (G / R) at ph 1, high byte (B) at ph 2

wire [9:0] lb_q = {pr_o[3].a_q[1:0], pr_o[2].a_q};
logic [7:0] pal_lo;
logic [3:0] cr, cg, cb;

always_comb pal_ra = (ph == 3'd1) ? {1'b0, lb_q} : {1'b1, lb_q};

always_ff @(posedge clk) begin
    if (ph == 3'd2) pal_lo <= pr_o[4].b_q;
    if (ph == 3'd3) begin cr <= pal_lo[7:4]; cg <= pal_lo[3:0]; cb <= pr_o[4].b_q[3:0]; end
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
