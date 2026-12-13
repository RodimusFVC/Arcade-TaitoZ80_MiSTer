//============================================================================
//  ftl_board - Taito Forty-Love / Field Day board (40love, 40lovej, 40lovebl, fieldday, undoukai)
//  Copyright (C) 2026 Rodimus
//  Based on MAME 40love.cpp (Jarek Burczynski, GPL-2.0+)
//
//  game_flags2: 0 = 40love map with MCU, 1 = 40love map without MCU (bootleg), 2 = undoukai map with MCU.
//  Clock 48 MHz: Z80s 4 MHz (/12), YM2149 2 MHz (/24), 68705 oscillator 3.072 MHz (8/125), pixel 6 MHz (/8),
//  raster 384 x 262, visible 256 x 224 (lines 16-239).
//  Pools: z80_0 main, z80_1 sound, mc68705p3_0, ay8910_0 (YM2149). RAM blocks: 0 main work RAM (port B hiscore),
//  1 sound RAM, 2 / 3 line buffer (two lines x 256, palette index bits 7-0 / 9-8), 4 pixel RAM 2 x 16K,
//  5 tile RAM 2K, 6 video control / sprites / tile row attributes (256 bytes).
//  Program store (dispatcher block RAM, prog_a / prog_q): main 0000-7fff, sound 0000-bfff, no wait states.
//  ROM channels: 0 main CPU (banked a000-bfff / 8000-9fff), 1 sound CPU (e000 socket), 2 / 3 tile row planes 1-0 / 3-2, 4-7 sprite row (planes 1-0 left,
//  right, planes 3-2 left, right). Index 0: maincpu 0x00000, audiocpu 0x50000, gfx1 (sprites) 0x78000,
//  gfx2 (tiles) 0x98000, colour PROMs in the LUT store at 0.
//  Chip slots (chip_pool_pkg): msm5232_0, ta7630_0, mb14241_0 (pixel-layer shifter).
//  TA7630 channel 0 = MSM5232 group 1, 1 = group 2, 2 = YM2149 (each gain 1.0 until the game first sets it).
//============================================================================

module ftl_board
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
    output logic [13:0] lut2_a,
    input  logic  [7:0] lut2_d,

    output ram_pool_pkg::pram_i_t [9:0] pr_i,
    input  ram_pool_pkg::pram_o_t [9:0] pr_o,

    output logic  [7:0]       rom_req,
    output logic  [7:0][24:0] rom_addr,
    input  logic  [7:0]       rom_rdy,
    input  logic [63:0]       rom_q,

    output logic [2:0][15:0]  prog_a,
    input  logic [2:0][7:0]   prog_q,

    output chip_pool_pkg::msm5232_i_t msm5232_0_i,
    input  chip_pool_pkg::msm5232_o_t msm5232_0_o,
    output chip_pool_pkg::ta7630_i_t  ta7630_0_i,
    input  chip_pool_pkg::ta7630_o_t  ta7630_0_o,
    output chip_pool_pkg::mb14241_i_t mb14241_0_i,
    input  chip_pool_pkg::mb14241_o_t mb14241_0_o,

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
localparam logic [24:0] SPR_BASE  = 25'h78000;
localparam logic [24:0] TILE_BASE = 25'h98000;

wire has_mcu = game_flags2 != 8'd1;

logic        mreq, sreq;
logic [24:0] maddr, saddr;
logic  [7:2] vreq = 6'd0;
logic [24:0] vaddr2, vaddr3, vaddr4, vaddr5, vaddr6, vaddr7;
assign rom_req = {vreq, sreq, mreq};
assign rom_addr[0] = maddr;
assign rom_addr[1] = saddr;
assign rom_addr[2] = vaddr2;
assign rom_addr[3] = vaddr3;
assign rom_addr[4] = vaddr4;
assign rom_addr[5] = vaddr5;
assign rom_addr[6] = vaddr6;
assign rom_addr[7] = vaddr7;
wire und     = game_flags2 == 8'd2;

wire [7:0] dsw1  = in_ports[ 7: 0];
wire [7:0] dsw2  = in_ports[15: 8];
wire [7:0] dsw3  = in_ports[23:16];
wire [7:0] sys_p = in_ports[31:24];
wire [7:0] p1    = in_ports[39:32];
wire [7:0] p2    = in_ports[47:40];

/////////////////////////////  Clock enables  /////////////////////////////

logic [3:0] div12 = 4'd0;
logic [4:0] div24 = 5'd0;
logic [2:0] ph    = 3'd0;
logic [6:0] mcu_acc = 7'd0;
logic       ce4, ce2, ce_mcu;

always_ff @(posedge clk) begin
    div12 <= (div12 == 4'd11) ? 4'd0 : div12 + 4'd1;
    div24 <= (div24 == 5'd23) ? 5'd0 : div24 + 5'd1;
    ph    <= ph + 3'd1;
    ce_mcu <= 1'b0;
    if (mcu_acc >= 7'd117) begin mcu_acc <= mcu_acc - 7'd117; ce_mcu <= !pause; end
    else mcu_acc <= mcu_acc + 7'd8;
end

assign ce4    = div12 == 4'd0 && !pause;
assign ce2    = div24 == 5'd0 && !pause;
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

wire sel_rom_fix = !ma[15];
wire m_fix       = sel_rom_fix;              // program store (block RAM), no wait; the bank stays in DDR3
wire sel_rom_bnk = und ? ma[15:13] == 3'b100 : ma[15:13] == 3'b101;
wire sel_ram     = und ? ma[15:11] == 5'b10100 : ma[15:11] == 5'b10000;
wire sel_io      = (und ? ma[15:8] == 8'hA8 : ma[15:8] == 8'h88) && ma[7:4] == 4'h0;
wire sel_vram    = und ? ma[15:11] == 5'b10110 : ma[15:11] == 5'b10010;
wire sel_vctl    = (und ? ma[15:8] == 8'hB8 : ma[15:8] == 8'h98) && !(und && ma[7:5] == 3'b110);
wire sel_pix     = ma[15:14] == 2'b11;

logic       bank = 1'b0;
logic [7:0] pix_sel_r = 8'd0;
wire        pix_bank   = pix_sel_r[2];
wire        flipscreen = pix_sel_r[0];
wire        color_bank = pix_sel_r[3];
wire        screen_off = pix_sel_r[5];

wire [24:0] m_rom_addr = sel_rom_fix ? MAIN_BASE + {10'd0, ma[14:0]}
                                     : MAIN_BASE + 25'h10000 + {11'd0, bank, ma[12:0]};
logic [7:0] m_rom_q;
logic       m_wait_n;

taitoz80_romline main_rom
(
    .clk(clk), .reset(reset), .rd(m_rd && sel_rom_bnk), .addr(m_rom_addr), .q(m_rom_q),
    .wait_n(m_wait_n), .req(mreq), .req_addr(maddr), .rdy(rom_rdy[0]), .rdq(rom_q)
);

// sound latches and the MCU host interface
logic [7:0] latch1 = 8'd0, latch2 = 8'd0;
logic       pend1 = 1'b0, pend2 = 1'b0;
logic [7:0] host_latch = 8'hFF, mcu_latch = 8'hFF, pb_prev = 8'hFF;
logic       host_flag = 1'b0, mcu_flag = 1'b0, latch_driven = 1'b0;

wire [7:0] mcu_status = {6'd0, mcu_flag, !host_flag};

logic [7:0] io_q;
always_comb begin
    io_q = 8'h00;
    case (ma[3:0])
        4'h0: io_q = has_mcu ? mcu_latch : 8'h00;
        4'h1: io_q = has_mcu ? mcu_status : 8'h00;
        4'h3: io_q = mb14241_0_o.dout;
        4'h4: io_q = latch2;
        4'h5: io_q = {6'b111111, pend2, 1'b1};
        4'h8: io_q = dsw3;
        4'h9: io_q = p1;
        4'hA: io_q = sys_p;
        4'hB: io_q = p2;
        4'hC: io_q = dsw1;
        4'hD: io_q = dsw2;
        default: ;
    endcase
end

logic m_irq = 1'b0;
always_ff @(posedge clk) begin
    if (reset) m_irq <= 1'b0;
    else if (vblank_irq) m_irq <= 1'b1;
    else if (m_ack) m_irq <= 1'b0;
end

logic [7:0] m_di;
always_comb begin
    m_di = 8'h00;
    if (m_ack)                          m_di = 8'hFF;
    else if (m_fix)       m_di = prog_q[0];
    else if (sel_rom_bnk) m_di = m_rom_q;
    else if (sel_ram)                   m_di = pr_o[0].a_q;
    else if (sel_io)                    m_di = io_q;
    else if (sel_vram)                  m_di = pr_o[5].a_q;
    else if (sel_vctl)                  m_di = pr_o[6].a_q;
    else if (sel_pix)                   m_di = pr_o[4].a_q;
end

assign z80_0_i.reset_n = !reset;
assign z80_0_i.ce      = ce4;
assign z80_0_i.wait_n  = m_wait_n;
assign z80_0_i.int_n   = !m_irq;
assign z80_0_i.nmi_n   = 1'b1;
assign z80_0_i.di      = m_di;

wire io_wr = m_wr_stb && sel_io;
wire io_rd = m_rd_stb && sel_io;

always_ff @(posedge clk) begin
    if (reset) begin
        bank <= 1'b0;
        pix_sel_r <= 8'd0;
    end
    else if (io_wr) begin
        if (ma[3:0] == 4'h2) bank <= z80_0_o.dout[0];
        if (ma[3:0] == 4'hC) pix_sel_r <= z80_0_o.dout;
    end
end

assign mb14241_0_i.rst     = reset;
assign mb14241_0_i.cnt_wr  = io_wr && ma[3:0] == 4'h1;
assign mb14241_0_i.data_wr = io_wr && ma[3:0] == 4'h3;
assign mb14241_0_i.din     = z80_0_o.dout;

/////////////////////////////  MCU (Taito 68705 host interface)  /////////////////////////////

wire [7:0] pb_now  = mc68705p3_0_o.pb_out;
wire [7:0] pa_val  = mc68705p3_0_o.pa_out & (latch_driven ? host_latch : 8'hFF);
wire       pb_chg  = pb_now != pb_prev;

always_ff @(posedge clk) begin
    if (reset || !has_mcu) begin
        host_latch <= 8'hFF; mcu_latch <= 8'hFF; pb_prev <= 8'hFF;
        host_flag <= 1'b0; mcu_flag <= 1'b0; latch_driven <= 1'b0;
    end
    else begin
        if (io_wr && ma[3:0] == 4'h0) begin host_latch <= z80_0_o.dout; host_flag <= 1'b1; end
        if (io_rd && ma[3:0] == 4'h0) mcu_flag <= 1'b0;
        if (pb_chg) begin
            pb_prev <= pb_now;
            if (pb_now[1]) begin
                latch_driven <= 1'b0;
                if (!pb_prev[1]) host_flag <= 1'b0;
            end
            else latch_driven <= 1'b1;
            if (!pb_now[2]) begin
                mcu_flag <= 1'b1;
                if (pb_prev[2]) mcu_latch <= pa_val;
            end
        end
    end
end

assign mc68705p3_0_i.reset    = reset || !has_mcu;
assign mc68705p3_0_i.ce_4m    = ce_mcu;
assign mc68705p3_0_i.irq_n    = !host_flag;
assign mc68705p3_0_i.pa_in    = latch_driven ? host_latch : 8'hFF;
assign mc68705p3_0_i.pb_in    = 8'hFF;
assign mc68705p3_0_i.pc_in    = {6'b111111, !mcu_flag, host_flag};   // P3: port C is bits 3:0
assign mc68705p3_0_i.rom_wr   = 1'b0;
assign mc68705p3_0_i.rom_addr = 12'd0;
assign mc68705p3_0_i.rom_data = 8'd0;
assign mc68705p3_0_i.pd_in    = 8'hFF;              // R3-only fields of the pool type: tied (P3)
assign mc68705p3_0_i.an_in    = 32'hFFFFFFFF;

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

wire s_sel_rom = sa[15:14] != 2'b11 || sa[15:12] == 4'hE;
wire s_fix     = sa[15:14] != 2'b11;           // program store; e000 (empty socket) via DDR3
assign prog_a = {16'd0, sa, ma};
wire s_sel_ram = sa[15:11] == 5'b11000;
wire s_sel_ay  = sa[15:1] == 15'h6400;
wire s_sel_msm = sa[15:4] == 12'hCA0 && sa[3:0] <= 4'hD;
wire s_sel_c0  = sa == 16'hCC00;
wire s_sel_c1  = sa == 16'hCE00;
wire s_sel_lat = sa == 16'hD800;
wire s_sel_nme = sa == 16'hDA00;
wire s_sel_nmd = sa == 16'hDC00;
wire s_sel_dac = sa == 16'hDE00;

logic [7:0] s_rom_q;
logic       s_wait_n;

taitoz80_romline snd_rom
(
    .clk(clk), .reset(reset), .rd(s_rd && s_sel_rom && !s_fix), .addr(SND_BASE + {9'd0, sa}), .q(s_rom_q),
    .wait_n(s_wait_n), .req(sreq), .req_addr(saddr), .rdy(rom_rdy[1]), .rdq(rom_q)
);

logic [18:0] tmr = 19'd0;
logic        s_irq = 1'b0, nmi_en = 1'b1;
logic  [7:0] snd_ctrl0 = 8'd0, snd_ctrl1 = 8'd0, dac = 8'h80;

always_ff @(posedge clk) begin
    if (reset) begin
        tmr <= 19'd0; s_irq <= 1'b0; nmi_en <= 1'b1;
        snd_ctrl0 <= 8'd0; snd_ctrl1 <= 8'd0; dac <= 8'h80;
    end
    else begin
        if (!pause) tmr <= (tmr == 19'd399999) ? 19'd0 : tmr + 19'd1;
        if (!pause && tmr == 19'd399999) s_irq <= 1'b1;
        else if (s_ack) s_irq <= 1'b0;
        if (s_wr_stb) begin
            if (s_sel_nme) nmi_en <= 1'b1;
            if (s_sel_nmd) nmi_en <= 1'b0;
            if (s_sel_c0)  snd_ctrl0 <= z80_1_o.dout;
            if (s_sel_c1)  snd_ctrl1 <= z80_1_o.dout;
            if (s_sel_dac) dac <= z80_1_o.dout;
        end
    end
end

always_ff @(posedge clk) begin
    if (reset) begin
        latch1 <= 8'd0; latch2 <= 8'd0; pend1 <= 1'b0; pend2 <= 1'b0;
    end
    else begin
        if (io_wr && ma[3:0] == 4'h4) begin latch1 <= z80_0_o.dout; pend1 <= 1'b1; end
        if (io_rd && ma[3:0] == 4'h4) pend2 <= 1'b0;
        if (s_wr_stb && s_sel_lat) begin latch2 <= z80_1_o.dout; pend2 <= 1'b1; end
        if (s_rd_stb && s_sel_lat) pend1 <= 1'b0;
    end
end

logic [7:0] s_di;
always_comb begin
    s_di = 8'h00;
    if (s_ack)          s_di = 8'hFF;
    else if (s_sel_rom) s_di = s_fix ? prog_q[1] : s_rom_q;
    else if (s_sel_ram) s_di = pr_o[1].a_q;
    else if (s_sel_lat) s_di = latch1;
end

assign z80_1_i.reset_n = !reset;
assign z80_1_i.ce      = ce4;
assign z80_1_i.wait_n  = s_wait_n;
assign z80_1_i.int_n   = !s_irq;
assign z80_1_i.nmi_n   = !(pend1 && nmi_en);
assign z80_1_i.di      = s_di;

wire ay_wr = s_wr_stb && s_sel_ay;

assign ay8910_0_i.rst    = reset;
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

assign msm5232_0_i.rst    = reset;
assign msm5232_0_i.ce     = ce2;
assign msm5232_0_i.sreset = 1'b0;
assign msm5232_0_i.cs_n   = !msm_bus;
assign msm5232_0_i.wr_n   = !msm_bus;
assign msm5232_0_i.a      = sa[3:0];
assign msm5232_0_i.din    = z80_1_o.dout;

// TA7630 volumes: 15 (gain 1.0) until the first write, as the volume device starts
logic [3:0] vol0 = 4'd15, vol1 = 4'd15, vol_ay = 4'd15;
always_ff @(posedge clk) begin
    if (reset) begin vol0 <= 4'd15; vol1 <= 4'd15; vol_ay <= 4'd15; end
    else begin
        if (s_wr_stb && s_sel_c0) vol0 <= z80_1_o.dout[7:4];
        if (s_wr_stb && s_sel_c1) vol1 <= z80_1_o.dout[7:4];
        if (ay8910_0_o.ioa_wr)    vol_ay <= ay8910_0_o.ioa_out[7:4];
    end
end

wire signed [17:0] msm_g1 = $signed(msm5232_0_o.g1_2) + $signed(msm5232_0_o.g1_4) + $signed(msm5232_0_o.g1_8)
                          + $signed(msm5232_0_o.g1_16);
wire signed [17:0] msm_g2 = $signed(msm5232_0_o.g2_2) + $signed(msm5232_0_o.g2_4) + $signed(msm5232_0_o.g2_8)
                          + $signed(msm5232_0_o.g2_16);

assign ta7630_0_i.rst    = reset;
assign ta7630_0_i.vol    = {4'd15, vol_ay, vol1, vol0};
assign ta7630_0_i.snd_in = {18'd0, ay8910_0_o.mix, msm_g2, msm_g1};

// MSM5232 x 1.0, YM2149 x 0.1, DAC x 0.2 (1.0 = 32768)
logic signed [17:0] t_g1, t_g2, t_ay;
logic signed [23:0] ay_prod;
logic signed [17:0] ay_part;
logic signed [17:0] dac_part;
logic signed [19:0] mix_sum;
always_comb begin
    t_g1     = ta7630_0_o.snd_out[17:0];
    t_g2     = ta7630_0_o.snd_out[35:18];
    t_ay     = ta7630_0_o.snd_out[53:36];
    ay_prod  = t_ay * 24'sd13;
    ay_part  = $signed(ay_prod[23:7]);
    dac_part = $signed({1'b0, dac}) * 18'sd51 - 18'sd6528;
    mix_sum  = t_g1 + t_g2 + ay_part + dac_part;
end

always_ff @(posedge clk) begin
    if (mix_sum > 20'sd32767)       audio_l <= 16'sd32767;
    else if (mix_sum < -20'sd32768) audio_l <= -16'sd32768;
    else                            audio_l <= mix_sum[15:0];
end
assign audio_r = audio_l;

/////////////////////////////  RAM pool  /////////////////////////////

wire hs_ram = und ? hs_address[15:11] == 5'b10100 : hs_address[15:11] == 5'b10000;
wire hs_pix = hs_address[15:14] == 2'b11;

// line buffer write port (renderer) and display read
logic       lb_we;
logic [8:0] lb_wa;
logic [9:0] lb_wd;
wire  [8:0] lb_ra = {vcnt[0], crt_flip ? ~hcnt[7:0] : hcnt[7:0]};

// video reads (renderer)
logic [14:0] vr4_a;
logic [10:0] vr5_a;
logic  [7:0] vr6_a;

always_comb begin
    pr_i = '0;
    pr_i[0].a_addr = {5'd0, ma[10:0]};
    pr_i[0].a_d    = z80_0_o.dout;
    pr_i[0].a_we   = m_wr && sel_ram;
    pr_i[0].b_addr = {5'd0, hs_address[10:0]};
    pr_i[0].b_d    = hs_data_in;
    pr_i[0].b_we   = hs_write && hs_ram;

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

    if (pause) begin
        pr_i[4].a_addr = {1'b0, pix_bank, hs_address[13:0]};
        pr_i[4].a_d    = hs_data_in;
        pr_i[4].a_we   = hs_write && hs_pix;
    end
    else begin
        pr_i[4].a_addr = {1'b0, pix_bank, ma[13:0]};
        pr_i[4].a_d    = z80_0_o.dout;
        pr_i[4].a_we   = m_wr && sel_pix;
    end
    pr_i[4].b_addr = {1'b0, vr4_a};

    pr_i[5].a_addr = {5'd0, ma[10:0]};
    pr_i[5].a_d    = z80_0_o.dout;
    pr_i[5].a_we   = m_wr && sel_vram;
    pr_i[5].b_addr = {5'd0, vr5_a};

    pr_i[6].a_addr = {8'd0, ma[7:0]};
    pr_i[6].a_d    = z80_0_o.dout;
    pr_i[6].a_we   = m_wr && sel_vctl;
    pr_i[6].b_addr = {8'd0, vr6_a};
end

assign hs_data_out = hs_pix ? pr_o[4].a_q : pr_o[0].b_q;

/////////////////////////////  Line renderer  /////////////////////////////
// During line V the renderer builds line V + 1 (bitmap line; mirrored for CRT flip) into the other half of the
// line buffer: pixel layer (opaque), tile layer (pen 0 transparent), sprites bank 1 then bank 2 (pen 0
// transparent; later sprites cover earlier ones). The producer fetches one item ahead of the writer.

logic [8:0] rv = 9'd0;
always_ff @(posedge clk) if (line_start) rv <= (vcnt >= 9'd260) ? vcnt - 9'd260 : vcnt + 9'd2;
wire [8:0] rv_next = (vcnt >= 9'd260) ? vcnt - 9'd260 : vcnt + 9'd2;
wire [7:0] ry      = crt_flip ? 8'd255 - rv[7:0] : rv[7:0];
wire       rv_vis  = rv_next >= 9'd16 && rv_next <= 9'd239;

// item handed from the producer to the writer
typedef struct packed {
    logic        pix;       // pixel-layer item: pens are 2 bits (index through the pixel colour table)
    logic        trans;     // pen 0 transparent
    logic        rev;       // pens run right to left
    logic        wide;      // 16 pixels (else 8)
    logic  [8:0] x;         // screen x of the first pixel (mod 512)
    logic  [9:0] base;      // palette base (colour code x 16, colour bank included)
    logic [63:0] pens;      // pen n in bits 4n+3..4n
} item_t;

item_t      nxt, cur;
logic       nxt_v = 1'b0, cur_v = 1'b0;
logic [3:0] wi;
logic       render_on = 1'b0;

wire [3:0] wlen = cur.wide ? 4'd15 : 4'd7;
wire [3:0] pidx = cur.rev ? wlen - wi : wi;
wire [3:0] pen  = cur.pens[{pidx, 2'b00} +: 4];
wire [8:0] wx   = cur.x + {5'd0, wi};

function automatic logic [9:0] pix_colour(input logic [1:0] c, input logic bank2);
    case (c)
        2'd0: pix_colour = {bank2, 9'h000};
        2'd1: pix_colour = {bank2, 9'h1E3};
        2'd2: pix_colour = {bank2, 9'h16C};
        default: pix_colour = {bank2, 9'h1EC};
    endcase
endfunction

always_comb begin
    lb_we = 1'b0;
    lb_wa = {rv[0], wx[7:0]};
    lb_wd = cur.pix ? pix_colour(pen[1:0], color_bank) : cur.base | {6'd0, pen};
    if (cur_v && !wx[8] && !(cur.trans && pen == 4'd0)) lb_we = 1'b1;
end

wire take = !cur_v || wi == wlen;

always_ff @(posedge clk) begin
    if (line_start) begin
        cur_v <= 1'b0;
        wi    <= 4'd0;
    end
    else if (take) begin
        cur_v <= nxt_v;
        cur   <= nxt;
        wi    <= 4'd0;
    end
    else wi <= wi + 4'd1;
end

// producer
typedef enum logic [4:0] {
    P_IDLE, P_PIX_A, P_PIX_B, P_PIX_C, P_PIX_D,
    P_T_VC, P_T_ATTR, P_T_SCR, P_T_SETUP, P_T_CODE, P_T_CODE2, P_T_REQ, P_T_WAIT,
    P_S_B0, P_S_B1, P_S_B2, P_S_B3, P_S_TEST, P_S_REQ, P_S_WAIT, P_DONE, P_DRAIN
} pstate_t;

pstate_t     ps = P_IDLE, drain_to = P_IDLE;
logic  [4:0] gx;
logic  [7:0] d1;
logic  [7:0] tattr, tscr;
logic  [7:0] ty;
logic  [5:0] tcol;
logic  [5:0] tk;
logic  [8:0] tx0;
logic  [9:0] tcode;
logic  [5:0] sn;
logic  [7:0] sb0, sb1, sb2;
logic  [3:0] srow;
logic        sfx;
logic  [8:0] sxs;
logic  [3:0] got;
logic [63:0] w_lo, w_hi, w_lo2, w_hi2;
logic        nxt_push;
item_t       nxt_new;

wire [7:0] py      = flipscreen ? ry : 8'd255 - ry;
wire [4:0] src_g   = flipscreen ? gx : 5'd31 - gx;
wire [8:0] raw9    = {tattr[7], tscr};
wire [8:0] scr_s   = flipscreen ? raw9 + 9'h051 : raw9 + 9'h030;
wire [8:0] tx_first = flipscreen ? scr_s + 9'd383 : scr_s;
wire [8:0] txk     = (tk == 6'd0) ? tx_first : flipscreen ? tx0 - {tk, 3'b000} : tx0 + {tk, 3'b000};
wire [5:0] nspr    = und ? 6'd24 : 6'd32;
wire [7:0] spr_off = sn[4] ? (und ? 8'hE0 : 8'hC0) + {2'b0, sn[3:0], 2'b00} : 8'h40 + {2'b0, sn[3:0], 2'b00};
wire [8:0] sy_nf   = 9'd241 - {1'b0, sb0};
wire [8:0] sy_f    = {1'b0, sb0} + 9'd1;
wire [8:0] sy      = flipscreen ? sy_f : sy_nf;
wire [8:0] sdy     = {1'b0, ry} - sy;
wire [7:0] scode   = {sb2[4:3], sb1[5:0]};

// tile code with the row attribute's banking
wire [7:0] traw    = pr_o[5].b_q;
wire [9:0] tcode_c = {tattr[6], (tattr[5] && traw >= 8'hC0) ? {1'b1, tattr[4:3], traw[5:0]} : {1'b0, traw}};

// tile row: planes 1-0 at (tile x 16 + row x 2), planes 3-2 0x4000 above
wire [24:0] s_rowa  = SPR_BASE + {11'd0, scode, srow[3], 1'b0, srow[2:0], 1'b0};

function automatic logic [3:0] pen_at(input logic [7:0] lo, input logic [7:0] hi, input logic [1:0] s);
    pen_at = {hi[{1'b1, s}], hi[{1'b0, s}], lo[{1'b1, s}], lo[{1'b0, s}]};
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

logic [31:0] pixpens;
always_comb begin
    for (int i = 0; i < 8; i++) pixpens[4 * i +: 4] = {2'b00, d1[i], pr_o[4].b_q[i]};
end

always_ff @(posedge clk) begin
    nxt_push = 1'b0;
    nxt_new  = nxt;
    if (take) nxt_v <= 1'b0;

    case (ps)
        P_IDLE: ;
        P_PIX_A: begin
            vr4_a <= {!pix_bank, 1'b0, py, src_g};
            ps <= P_PIX_B;
        end
        P_PIX_B: begin
            vr4_a <= {!pix_bank, 1'b1, py, src_g};
            ps <= P_PIX_C;
        end
        P_PIX_C: begin
            d1 <= pr_o[4].b_q;
            ps <= P_PIX_D;
        end
        P_PIX_D: if (!nxt_v || take) begin
            nxt_new.pix   = 1'b1;
            nxt_new.trans = 1'b0;
            nxt_new.rev   = !flipscreen;
            nxt_new.wide  = 1'b0;
            nxt_new.x     = {1'b0, gx, 3'b000};
            nxt_new.base  = 10'd0;
            nxt_new.pens  = {32'd0, pixpens};
            nxt_push = 1'b1;
            gx <= gx + 5'd1;
            if (gx == 5'd31) begin
                vr6_a <= 8'h01;
                ps <= P_T_VC;
            end
            else ps <= P_PIX_A;
        end

        P_T_VC: ps <= P_T_ATTR;
        P_T_ATTR: begin
            ty  <= flipscreen ? 8'd255 - (ry - pr_o[6].b_q - 8'd1) : ry + pr_o[6].b_q - 8'd1;
            ps  <= P_T_SCR;
        end
        P_T_SCR: begin
            vr6_a <= {2'b10, ty[7:3], 1'b0};
            ps <= P_T_SETUP;
        end
        P_T_SETUP: begin
            vr6_a <= {2'b10, ty[7:3], 1'b1};
            ps <= P_T_CODE;
            tk <= 6'd0;
        end
        P_T_CODE: begin
            tattr <= pr_o[6].b_q;
            ps <= P_T_CODE2;
        end
        P_T_CODE2: begin
            tscr <= pr_o[6].b_q;
            ps <= P_T_REQ;
            got <= 4'd0;
        end
        P_T_REQ: begin
            // first pass: work out the column, read the tile code
            if (got == 4'd0) begin
                if (tk == 6'd0) tx0 <= tx_first;
                tcol  <= txk[8:3];
                vr5_a <= {ty[7:3], txk[8:3]};
                got   <= 4'd1;
            end
            else if (got == 4'd1) got <= 4'd2;
            else begin
                tcode <= tcode_c;
                got   <= 4'd0;
                ps    <= P_T_WAIT;
                vreq[2] <= 1'b1;
                vreq[3] <= 1'b1;
                vaddr2 <= TILE_BASE + {11'd0, tcode_c, ty[2:0], 1'b0};
                vaddr3 <= TILE_BASE + 25'h4000 + {11'd0, tcode_c, ty[2:0], 1'b0};
            end
        end
        P_T_WAIT: begin
            if (rom_rdy[2]) begin w_lo <= rom_q; vreq[2] <= 1'b0; got[0] <= 1'b1; end
            if (rom_rdy[3]) begin w_hi <= rom_q; vreq[3] <= 1'b0; got[1] <= 1'b1; end
            if (got[1:0] == 2'b11 && (!nxt_v || take)) begin
                nxt_new.pix   = 1'b0;
                nxt_new.trans = 1'b1;
                nxt_new.rev   = flipscreen;
                nxt_new.wide  = 1'b0;
                nxt_new.x     = flipscreen ? scr_s + 9'd383 - {tcol, 3'b111} : {tcol, 3'b000} - scr_s;
                nxt_new.base  = {color_bank, 2'b00, tattr[2:0], 4'd0};
                nxt_new.pens  = {32'd0, row8(w_lo, w_hi, {ty[1:0], 1'b0})};
                nxt_push = 1'b1;
                got <= 4'd0;
                tk  <= tk + 6'd1;
                if (tk == 6'd32) begin
                    sn <= 6'd0;
                    ps <= P_S_B0;
                end
                else ps <= P_T_REQ;
            end
        end

        P_S_B0: begin vr6_a <= spr_off; ps <= P_S_B1; end
        P_S_B1: begin vr6_a <= spr_off + 8'd1; ps <= P_S_B2; end
        P_S_B2: begin vr6_a <= spr_off + 8'd2; sb0 <= pr_o[6].b_q; ps <= P_S_B3; end
        P_S_B3: begin vr6_a <= spr_off + 8'd3; sb1 <= pr_o[6].b_q; ps <= P_S_TEST; end
        P_S_TEST: begin
            sb2 <= pr_o[6].b_q;
            if (sdy[8:4] == 5'd0) begin
                srow <= (sb1[7] ^ flipscreen) ? 4'd15 - sdy[3:0] : sdy[3:0];
                sfx  <= sb1[6] ^ flipscreen;
                ps   <= P_S_REQ;
            end
            else if (sn == nspr - 6'd1) ps <= P_DONE;
            else begin sn <= sn + 6'd1; ps <= P_S_B0; end
        end
        P_S_REQ: begin
            sxs <= flipscreen ? 9'd240 - {1'b0, pr_o[6].b_q} : {1'b0, pr_o[6].b_q};
            vreq[7:4] <= 4'b1111;
            vaddr4 <= s_rowa;
            vaddr5 <= s_rowa + 25'd16;
            vaddr6 <= s_rowa + 25'h4000;
            vaddr7 <= s_rowa + 25'h4010;
            got <= 4'd0;
            ps  <= P_S_WAIT;
        end
        P_S_WAIT: begin
            if (rom_rdy[4]) begin w_lo  <= rom_q; vreq[4] <= 1'b0; got[0] <= 1'b1; end
            if (rom_rdy[5]) begin w_lo2 <= rom_q; vreq[5] <= 1'b0; got[1] <= 1'b1; end
            if (rom_rdy[6]) begin w_hi  <= rom_q; vreq[6] <= 1'b0; got[2] <= 1'b1; end
            if (rom_rdy[7]) begin w_hi2 <= rom_q; vreq[7] <= 1'b0; got[3] <= 1'b1; end
            if (got == 4'b1111 && (!nxt_v || take)) begin
                nxt_new.pix   = 1'b0;
                nxt_new.trans = 1'b1;
                nxt_new.rev   = sfx;
                nxt_new.wide  = 1'b1;
                nxt_new.x     = sxs;
                nxt_new.base  = {3'b001, sb2[2:0], 4'd0};
                nxt_new.pens  = {row8(w_lo2, w_hi2, {srow[1:0], 1'b0}), row8(w_lo, w_hi, {srow[1:0], 1'b0})};
                nxt_push = 1'b1;
                if (sn == nspr - 6'd1) ps <= P_DONE;
                else begin sn <= sn + 6'd1; ps <= P_S_B0; end
            end
        end
        P_DONE: ;
        P_DRAIN: begin
            if (vreq == 6'd0 || vreq == (rom_rdy[7:2] & vreq)) ps <= drain_to;
            vreq <= vreq & ~rom_rdy[7:2];
        end
        default: ps <= P_IDLE;
    endcase

    if (nxt_push) begin nxt <= nxt_new; nxt_v <= 1'b1; end

    if (reset) begin
        nxt_v <= 1'b0;
        vreq  <= 6'd0;
        ps    <= P_IDLE;
    end
    else if (line_start) begin
        // a request still out finishes first (its answer must not land in the next line's fetch)
        nxt_v    <= 1'b0;
        gx       <= 5'd0;
        drain_to <= rv_vis ? P_PIX_A : P_IDLE;
        ps       <= (vreq != 6'd0) ? P_DRAIN : rv_vis ? P_PIX_A : P_IDLE;
    end
end

/////////////////////////////  Display  /////////////////////////////

wire [9:0] lb_q = {pr_o[3].a_q[1:0], pr_o[2].a_q};

always_comb begin
    case (ph)
        3'd1:    lut_a = {4'd0, lb_q};
        3'd2:    lut_a = {4'd1, lb_q};
        default: lut_a = {4'd2, lb_q};
    endcase
end
assign lut2_a = 14'd0;

logic [3:0] cr, cg, cb;

// colour PROM nibble -> 8 bits: resistor weights 0x0E / 0x1F / 0x43 / 0x8F (bit 0..3)
function automatic logic [7:0] dac4(input logic [3:0] n);
    dac4 = (n[0] ? 8'h0E : 8'h00) + (n[1] ? 8'h1F : 8'h00) + (n[2] ? 8'h43 : 8'h00) + (n[3] ? 8'h8F : 8'h00);
endfunction

always_ff @(posedge clk) begin
    if (ph == 3'd2) cr <= lut_d[3:0];
    if (ph == 3'd3) cg <= lut_d[3:0];
    if (ph == 3'd4) cb <= lut_d[3:0];
    if (ce_pix) begin
        video_hblank <= hb_now;
        video_vblank <= vb_now;
        video_hs     <= hs_now;
        video_vs     <= vs_now;
        if (hb_now || vb_now || screen_off) begin
            video_r <= 8'd0; video_g <= 8'd0; video_b <= 8'd0;
        end
        else begin
            video_r <= dac4(cr); video_g <= dac4(cg); video_b <= dac4(cb);
        end
    end
end

endmodule
