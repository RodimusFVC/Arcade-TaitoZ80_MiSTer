//============================================================================
//  fls_board - Taito FairyLand Story board (flstory, flstoryo, onna34ro, onna34roa, victnine, rumba)
//  Copyright (C) 2026 Rodimus
//  Based on MAME flstory.cpp (Nicola Salmoria, GPL-2.0+)
//
//  game_flags2: 0 flstory (MCU), 1 onna34ro with MCU, 2 onna34ro bootleg (no MCU), 3 victnine, 4 rumba.
//  5-8 (nycaptor, cyclshtg, bronx, colt: third Z80, light gun, sprite / tile priority) are not built here: the board
//  holds its CPUs in reset and shows black for them.
//  Clock 48 MHz: main Z80 5.3665 MHz (10733 / 96000; victnine, rumba 4 MHz), sound Z80 4 MHz, YM2149 2 MHz,
//  68705 3.072 MHz, pixel 8 MHz (/6), raster 510 x 262, visible 256 x 224 (lines 16-239).
//  Pools: z80_0 main, z80_1 sound, mc68705p3_0, ay8910_0. RAM blocks: 0 work RAM 2K (port B hiscore), 1 sound RAM,
//  2 / 3 line buffer (two lines x 256: palette index bits 7-0 / {sprite mark, tile layer, front, index bit 8}),
//  4 tile RAM 2K, 5 palette RAM 2 x 512, 6 sprite / scroll / spare RAM 256.
//  Program store (dispatcher block RAM, prog_a / prog_q): main 0000-bfff, sound 0000-bfff, no wait states.
//  ROM channels: 0 main CPU (unused: all main code is in the program store), 1 sound CPU (e000 socket), 2 / 3 tile row planes 1-0 / 3-2, 4-7 sprite row (planes 1-0 left, right,
//  planes 3-2 left, right). Index 0: maincpu 0x00000, audiocpu 0x50000, tiles 0x78000 (stored inverted).
//  Sound chip slots (chip_pool_pkg): msm5232_0, ta7630_0.
//  TA7630 channel 0 = MSM5232 group 1, 1 = group 2, 2 = YM2149 (each gain 1.0 until the game first sets it).
//============================================================================

module fls_board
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
localparam logic [24:0] GFX_BASE  = 25'h78000;

wire built   = game_flags2 <= 8'd4;
wire has_mcu = game_flags2 != 8'd2;
wire vic     = game_flags2 == 8'd3;
wire rmb     = game_flags2 == 8'd4;
wire v_ctl   = vic || rmb;
wire run_rst = reset || !built;
wire rot180  = game_flags2 == 8'd0;           // flstory family is mounted upside down (ROT180)
wire cflip   = crt_flip ^ rot180;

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

wire [7:0] swa   = in_ports[ 7: 0];
wire [7:0] swb   = in_ports[15: 8];
wire [7:0] swc   = in_ports[23:16];
wire [7:0] sys_p = in_ports[31:24];
wire [7:0] p1    = in_ports[39:32];
wire [7:0] p2    = in_ports[47:40];
wire [7:0] ex1   = in_ports[55:48];
wire [7:0] ex2   = in_ports[63:56];

/////////////////////////////  Clock enables  /////////////////////////////

logic  [3:0] div12 = 4'd0;
logic  [4:0] div24 = 5'd0;
logic  [2:0] ph    = 3'd0;
logic  [6:0] mcu_acc = 7'd0;
logic [16:0] main_acc = 17'd0;
logic        ce_mcu = 1'b0, ce_m53 = 1'b0;

always_ff @(posedge clk) begin
    div12 <= (div12 == 4'd11) ? 4'd0 : div12 + 4'd1;
    div24 <= (div24 == 5'd23) ? 5'd0 : div24 + 5'd1;
    ph    <= (ph == 3'd5) ? 3'd0 : ph + 3'd1;
    ce_mcu <= 1'b0;
    if (mcu_acc >= 7'd117) begin mcu_acc <= mcu_acc - 7'd117; ce_mcu <= !pause; end
    else mcu_acc <= mcu_acc + 7'd8;
    ce_m53 <= 1'b0;
    if (main_acc >= 17'd85267) begin main_acc <= main_acc - 17'd85267; ce_m53 <= !pause; end
    else main_acc <= main_acc + 17'd10733;
end

wire ce4    = div12 == 4'd0 && !pause;
wire ce2    = div24 == 5'd0 && !pause;
wire ce_main = v_ctl ? ce4 : ce_m53;
assign ce_pix = ph == 3'd5;

/////////////////////////////  Raster  /////////////////////////////

logic [8:0] hcnt = 9'd0;
logic [8:0] vcnt = 9'd0;

always_ff @(posedge clk) begin
    if (ce_pix) begin
        if (hcnt == 9'd509) begin
            hcnt <= 9'd0;
            vcnt <= (vcnt == 9'd261) ? 9'd0 : vcnt + 9'd1;
        end
        else hcnt <= hcnt + 9'd1;
    end
end

wire [8:0] hs_start = 9'd320 + {{5{h_adj[3]}}, h_adj};
wire [8:0] vs_start = 9'd250 + {{5{v_adj[3]}}, v_adj};
wire       hb_now   = hcnt[8];
wire       vb_now   = vcnt < 9'd16 || vcnt > 9'd239;
wire       hs_now   = hcnt >= hs_start && hcnt < hs_start + 9'd40;
wire       vs_now   = vcnt >= vs_start && vcnt < vs_start + 9'd4;
wire       line_start = ce_pix && hcnt == 9'd509;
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

wire sel_rom  = ma[15:14] != 2'b11;
wire m_fix    = sel_rom;                      // program store (block RAM), no wait
wire sel_vram = ma[15:12] == 4'hC;
wire sel_io   = ma[15:12] == 4'hD;
wire sel_ram  = ma[15:13] == 3'b111;
wire sel_spr  = ma[15:8] == 8'hDC && (!v_ctl || ma[7:6] != 2'b11);
wire sel_pal  = ma[15:8] == 8'hDD || ma[15:8] == 8'hDE;
wire sel_gfx  = v_ctl ? ma == 16'hDCE0 : ma == 16'hDF03;

logic [7:0] gfxctrl = 8'd0;
logic       char_bank = 1'b1, pal_bank = 1'b0, flip = 1'b0;
logic       snd_reset = 1'b0;
logic [7:0] latch1 = 8'd0, latch2 = 8'd0;
logic       pend1 = 1'b0, pend2 = 1'b0;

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
    .host_wr(m_wr_stb && ma == 16'hD000 && has_mcu), .host_rd(m_rd_stb && ma == 16'hD000 && has_mcu),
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

wire [7:0] snd_flag = {6'd0, pend2, !pend1};

logic [7:0] io_q;
always_comb begin
    io_q = 8'h00;
    case (ma)
        16'hD000: io_q = has_mcu ? mcu_latch : 8'h00;
        16'hD400: io_q = latch2;
        16'hD401: io_q = snd_flag;
        16'hD800: io_q = swa;
        16'hD801: io_q = swb;
        16'hD802: io_q = swc;
        16'hD803: io_q = sys_p;
        16'hD804: io_q = p1;
        16'hD805: io_q = !has_mcu ? 8'h00 : vic ? {ex1[7:2], mcu_status[1:0]} : mcu_status;
        16'hD806: io_q = p2;
        16'hD807: io_q = v_ctl ? ex2 : 8'h00;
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
    else if (sel_rom)   m_di = m_fix ? prog_q[0] : m_rom_q;
    else if (sel_vram)  m_di = pr_o[4].a_q;
    else if (sel_ram)   m_di = pr_o[0].a_q;
    else if (sel_gfx && v_ctl) m_di = gfxctrl;
    else if (sel_spr)   m_di = pr_o[6].a_q;
    else if (sel_pal)   m_di = pr_o[5].a_q;
    else if (sel_io)    m_di = io_q;
end

assign z80_0_i.reset_n = !run_rst;
assign z80_0_i.ce      = ce_main;
assign z80_0_i.wait_n  = m_wait_n;
assign z80_0_i.int_n   = !m_irq;
assign z80_0_i.nmi_n   = 1'b1;
assign z80_0_i.di      = m_di;

always_ff @(posedge clk) begin
    if (run_rst) begin
        gfxctrl <= 8'd0; char_bank <= 1'b1; pal_bank <= 1'b0; flip <= 1'b0; snd_reset <= 1'b0;
    end
    else if (m_wr_stb) begin
        if (sel_gfx) begin
            gfxctrl  <= z80_0_o.dout;
            pal_bank <= z80_0_o.dout[5];
            if (v_ctl) begin
                if (z80_0_o.dout[2]) flip <= z80_0_o.dout[0];
            end
            else begin
                flip      <= !z80_0_o.dout[0];
                char_bank <= z80_0_o.dout[4];
            end
        end
        if (ma == 16'hD403) snd_reset <= z80_0_o.dout[0];
    end
end

/////////////////////////////  Sound CPU  /////////////////////////////

wire        s_rst  = run_rst || snd_reset;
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

logic [7:0] s_rom_q;
logic       s_wait_n;

taitoz80_romline snd_rom
(
    .clk(clk), .reset(s_rst), .rd(s_rd && s_sel_rom && !s_fix), .addr(SND_BASE + {9'd0, sa}), .q(s_rom_q),
    .wait_n(s_wait_n), .req(sreq), .req_addr(saddr), .rdy(rom_rdy[1]), .rdq(rom_q)
);

logic [18:0] tmr = 19'd0;
logic        s_irq = 1'b0, nmi_en = 1'b1;
logic  [7:0] snd_ctrl0 = 8'd0, snd_ctrl1 = 8'd0, dac = 8'h80;

always_ff @(posedge clk) begin
    if (run_rst) tmr <= 19'd0;
    else if (!pause) tmr <= (tmr == 19'd393215) ? 19'd0 : tmr + 19'd1;
    if (s_rst) begin
        s_irq <= 1'b0; nmi_en <= 1'b1;
        snd_ctrl0 <= 8'd0; snd_ctrl1 <= 8'd0; dac <= 8'h80;
    end
    else begin
        if (!pause && tmr == 19'd393215) s_irq <= 1'b1;
        else if (s_ack) s_irq <= 1'b0;
        if (s_wr_stb) begin
            if (sa == 16'hDA00) nmi_en <= 1'b1;
            if (sa == 16'hDC00) nmi_en <= 1'b0;
            if (sa == 16'hCC00) snd_ctrl0 <= z80_1_o.dout;
            if (sa == 16'hCE00) snd_ctrl1 <= z80_1_o.dout;
            if (sa == 16'hDE00) dac <= z80_1_o.dout;
        end
    end
end

always_ff @(posedge clk) begin
    if (run_rst) begin
        latch1 <= 8'd0; latch2 <= 8'd0; pend1 <= 1'b0; pend2 <= 1'b0;
    end
    else begin
        if (m_wr_stb && ma == 16'hD400) begin latch1 <= z80_0_o.dout; pend1 <= 1'b1; end
        if (m_rd_stb && ma == 16'hD400) pend2 <= 1'b0;
        if (s_wr_stb && sa == 16'hD800) begin latch2 <= z80_1_o.dout; pend2 <= 1'b1; end
        if (s_rd_stb && sa == 16'hD800) pend1 <= 1'b0;
    end
end

logic [7:0] s_di;
always_comb begin
    s_di = 8'h00;
    if (s_ack)               s_di = 8'hFF;
    else if (s_sel_rom)      s_di = s_fix ? prog_q[1] : s_rom_q;
    else if (s_sel_ram)      s_di = pr_o[1].a_q;
    else if (sa == 16'hD800) s_di = latch1;
    else if (sa == 16'hDA00) s_di = snd_flag;
end

assign z80_1_i.reset_n = !s_rst;
assign z80_1_i.ce      = ce4;
assign z80_1_i.wait_n  = s_wait_n;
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

// TA7630 volumes: 15 (gain 1.0) until the first write, as the volume device starts
logic [3:0] vol0 = 4'd15, vol1 = 4'd15, vol_ay = 4'd15;
always_ff @(posedge clk) begin
    if (run_rst) begin vol0 <= 4'd15; vol1 <= 4'd15; vol_ay <= 4'd15; end
    else begin
        if (s_wr_stb && sa == 16'hCC00) vol0 <= z80_1_o.dout[7:4];
        if (s_wr_stb && sa == 16'hCE00) vol1 <= z80_1_o.dout[7:4];
        if (ay8910_0_o.ioa_wr)          vol_ay <= ay8910_0_o.ioa_out[7:4];
    end
end

wire signed [17:0] msm_g1 = $signed(msm5232_0_o.g1_2) + $signed(msm5232_0_o.g1_4) + $signed(msm5232_0_o.g1_8)
                          + $signed(msm5232_0_o.g1_16);
wire signed [17:0] msm_g2 = $signed(msm5232_0_o.g2_2) + $signed(msm5232_0_o.g2_4) + $signed(msm5232_0_o.g2_8)
                          + $signed(msm5232_0_o.g2_16);

assign ta7630_0_i.rst    = run_rst;
assign ta7630_0_i.vol    = {4'd15, vol_ay, vol1, vol0};
assign ta7630_0_i.snd_in = {18'd0, ay8910_0_o.mix, msm_g2, msm_g1};

// MSM5232 x 1.0, YM2149 x 0.1 (victnine x 0.5), DAC x 0.1 (1.0 = 32768)
logic signed [17:0] t_g1, t_g2, t_ay;
logic signed [23:0] ay_prod;
logic signed [17:0] ay_part, dac_part;
logic signed [19:0] mix_sum;
always_comb begin
    t_g1     = ta7630_0_o.snd_out[17:0];
    t_g2     = ta7630_0_o.snd_out[35:18];
    t_ay     = ta7630_0_o.snd_out[53:36];
    ay_prod  = t_ay * (vic ? 24'sd64 : 24'sd13);
    ay_part  = $signed(ay_prod[23:7]);
    dac_part = $signed({1'b0, dac}) * 18'sd26 - 18'sd3328;
    mix_sum  = t_g1 + t_g2 + ay_part + dac_part;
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
wire  [8:0] lb_ra = {vcnt[0], cflip ? ~hcnt[7:0] : hcnt[7:0]};

logic [10:0] vr4_a;
logic  [7:0] vr6_a;
logic  [9:0] pal_ra;

always_comb begin
    pr_i = '0;
    pr_i[0].a_addr = {5'd0, ma[10:0]};
    pr_i[0].a_d    = z80_0_o.dout;
    pr_i[0].a_we   = m_wr && sel_ram;
    pr_i[0].b_addr = {5'd0, hs_address[10:0]};
    pr_i[0].b_d    = hs_data_in;
    pr_i[0].b_we   = hs_write && hs_address[15:13] == 3'b111;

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
        pr_i[4].a_addr = {5'd0, hs_address[10:0]};
        pr_i[4].a_d    = hs_data_in;
        pr_i[4].a_we   = hs_write && hs_address[15:12] == 4'hC;
    end
    else begin
        pr_i[4].a_addr = {5'd0, ma[10:0]};
        pr_i[4].a_d    = z80_0_o.dout;
        pr_i[4].a_we   = m_wr && sel_vram;
    end
    pr_i[4].b_addr = {5'd0, vr4_a};

    pr_i[5].a_addr = {6'd0, !ma[8], pal_bank, ma[7:0]};       // dd00 low byte, de00 high byte
    pr_i[5].a_d    = z80_0_o.dout;
    pr_i[5].a_we   = m_wr && sel_pal;
    pr_i[5].b_addr = {6'd0, pal_ra};

    pr_i[6].a_addr = {8'd0, ma[7:0]};
    pr_i[6].a_d    = z80_0_o.dout;
    pr_i[6].a_we   = m_wr && sel_spr;
    pr_i[6].b_addr = {8'd0, vr6_a};
end

assign hs_data_out = hs_address[15:12] == 4'hC ? pr_o[4].a_q : pr_o[0].b_q;

/////////////////////////////  Line renderer  /////////////////////////////
// During line V the renderer builds line V + 1 (mirrored for CRT flip) in the other half of the line buffer:
// tile layer first (every pixel, with its layer: back / front, category), then the sprites. flstory / onna34ro:
// sprites in order-list order 0x80 -> 0x9F, the first sprite on a pixel claims it (later ones are not drawn there),
// shown unless the tile's front layer covers it (order byte bit 7: only category-1 front covers). victnine: list
// 0x9F -> 0x80, last drawn wins, no tile priority. rumba: as victnine, category-1 front covers sprites.

logic [8:0] rv = 9'd0;
wire  [8:0] rv_next = (vcnt >= 9'd260) ? vcnt - 9'd260 : vcnt + 9'd2;
always_ff @(posedge clk) if (line_start) rv <= rv_next;
wire  [7:0] ry      = cflip ? 8'd255 - rv[7:0] : rv[7:0];
wire        rv_vis  = rv_next >= 9'd16 && rv_next <= 9'd239;

typedef struct packed {
    logic        spr;       // sprite item (pen 15 transparent, priority test against the line buffer)
    logic        rev;       // pens run right to left
    logic        wide;      // 16 pixels (else 8)
    logic        cat;       // tile category
    logic        split;     // tile front / back split by pen
    logic        sbit;      // sprite order byte bit 7
    logic  [7:0] x;         // screen x of the first pixel (wraps at 256)
    logic  [8:0] base;      // palette base
    logic [63:0] pens;
} item_t;

item_t      nxt, cur;
logic       nxt_v = 1'b0, cur_v = 1'b0;
logic [3:0] wi;
logic       wph = 1'b0;          // sprite pixel: 0 = read the line buffer, 1 = write

wire [3:0] wlen = cur.wide ? 4'd15 : 4'd7;
wire [3:0] pidx = cur.rev ? wlen - wi : wi;
wire [3:0] pen  = cur.pens[{pidx, 2'b00} +: 4];
wire [7:0] wx   = cur.x + {4'd0, wi};
wire       front = cur.split && (cur.cat ? pen != 4'd15 : pen >= 4'd14);

// line buffer high byte: [3] sprite mark, [2] category, [1] front, [0] palette index bit 8
wire [7:0] old3     = pr_o[3].b_q;
wire       covered  = rmb ? (old3[1] && old3[2]) : vic ? 1'b0 : old3[1] && (cur.sbit ? old3[2] : 1'b1);
wire       claimed  = !v_ctl && old3[3];
wire       spr_pix  = cur_v && cur.spr && pen != 4'd15;

always_comb begin
    lb_wa  = {rv[0], wx};
    lb_we2 = 1'b0;
    lb_we3 = 1'b0;
    lb_wd2 = cur.base[7:0] | {4'd0, pen};
    lb_wd3 = {4'd0, 1'b0, cur.cat, front, cur.base[8]};
    if (cur_v && !cur.spr) begin
        lb_we2 = 1'b1;
        lb_we3 = 1'b1;
    end
    else if (spr_pix && wph && !claimed) begin
        lb_we3 = 1'b1;
        lb_wd3 = {4'd0, 1'b1, old3[2:1], covered ? old3[0] : 1'b1};
        lb_we2 = !covered;
    end
end

wire step = !cur_v || !cur.spr || pen == 4'd15 || wph;
wire take = !cur_v || (wi == wlen && step);

always_ff @(posedge clk) begin
    if (line_start) begin
        cur_v <= 1'b0;
        wi    <= 4'd0;
        wph   <= 1'b0;
    end
    else if (take) begin
        cur_v <= nxt_v;
        cur   <= nxt;
        wi    <= 4'd0;
        wph   <= 1'b0;
    end
    else if (step) begin
        wi  <= wi + 4'd1;
        wph <= 1'b0;
    end
    else wph <= 1'b1;
end

// producer
typedef enum logic [4:0] {
    P_IDLE, P_T_SCR, P_T_SCR2, P_T_CODE, P_T_CODE2, P_T_ATTR, P_T_WAIT,
    P_S_PR, P_S_PR2, P_S_B0, P_S_B1, P_S_B2, P_S_B3, P_S_TEST, P_S_REQ, P_S_WAIT, P_DONE, P_DRAIN
} pstate_t;

pstate_t     ps = P_IDLE, drain_to = P_IDLE;
logic  [4:0] tc;
logic  [7:0] tscr, tcode;
logic  [7:0] ty;
logic  [5:0] sk;
logic  [7:0] spr_pr, sb0, sb1, sb2;
logic  [3:0] srow;
logic        sfx;
logic  [7:0] sxs;
logic  [3:0] got;
logic [63:0] w_lo, w_hi, w_lo2, w_hi2;
logic        nxt_push;
item_t       nxt_new;

// tile column / row for this line
wire [4:0] t_col  = tc;
wire [7:0] ty_c   = flip ? 8'd255 - (ry - tscr) : ry + tscr;
wire [7:0] tattr  = pr_o[4].b_q;
wire       t_fx   = vic ? tattr[6] : rmb ? 1'b0 : tattr[3];
wire       t_fy   = vic ? tattr[7] : rmb ? 1'b0 : tattr[4];
// the tile ROM holds 4096 / 2048 / 1024 tiles (flstory, onna34ro / victnine / rumba): numbers wrap at that count,
// and planes 3-2 sit half the region above planes 1-0
wire [11:0] tnum_f = vic ? {1'b0, tattr[5:3], tcode} : {char_bank, 1'b1, tattr[7:6], tcode};
wire [11:0] tnum   = tnum_f & (vic ? 12'h7FF : rmb ? 12'h3FF : 12'hFFF);
wire [24:0] half   = vic ? 25'h08000 : rmb ? 25'h04000 : 25'h10000;
wire [2:0] trow   = t_fy ? ~ty[2:0] : ty[2:0];

// sprite fields
wire [7:0] s_offs  = {1'b0, spr_pr[4:0], 2'b00};
wire [8:0] sy_raw  = v_ctl ? (flip ? {1'b0, sb0} + 9'd1 : 9'd241 - {1'b0, sb0})
                           : (flip ? {1'b0, sb0} - 9'd1 : 9'd239 - {1'b0, sb0});
wire [8:0] sdy     = {1'b0, ry} - sy_raw;
wire [9:0] scode   = vic ? {1'b0, sb1[5], sb2} : rmb ? {2'b00, sb2} : {sb1[5:4], sb2};
wire [24:0] s_rowa = GFX_BASE + {9'd0, scode, srow[3], 1'b0, srow[2:0], 1'b0};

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

logic [7:0] attr_r;

always_ff @(posedge clk) begin
    nxt_push = 1'b0;
    nxt_new  = nxt;
    if (take) nxt_v <= 1'b0;

    case (ps)
        P_IDLE: ;
        // column scroll of this column
        P_T_SCR: begin vr6_a <= {3'b101, t_col}; ps <= P_T_SCR2; end
        P_T_SCR2: ps <= P_T_CODE;
        P_T_CODE: begin
            tscr <= pr_o[6].b_q;
            ps   <= P_T_CODE2;
        end
        P_T_CODE2: begin
            ty    <= ty_c;
            vr4_a <= {ty_c[7:3], t_col, 1'b0};
            ps    <= P_T_ATTR;
            got   <= 4'd0;
        end
        P_T_ATTR: begin
            // code address presented last clock; attribute next
            if (got == 4'd0) begin vr4_a <= {ty[7:3], t_col, 1'b1}; got <= 4'd1; end
            else if (got == 4'd1) begin tcode <= pr_o[4].b_q; got <= 4'd2; end
            else begin
                attr_r <= tattr;
                vreq[2] <= 1'b1;
                vreq[3] <= 1'b1;
                vaddr2 <= GFX_BASE + {9'd0, tnum, trow, 1'b0};
                vaddr3 <= GFX_BASE + half + {9'd0, tnum, trow, 1'b0};
                got <= 4'd0;
                ps  <= P_T_WAIT;
            end
        end
        P_T_WAIT: begin
            if (rom_rdy[2]) begin w_lo <= rom_q; vreq[2] <= 1'b0; got[0] <= 1'b1; end
            if (rom_rdy[3]) begin w_hi <= rom_q; vreq[3] <= 1'b0; got[1] <= 1'b1; end
            if (got[1:0] == 2'b11 && (!nxt_v || take)) begin
                nxt_new.spr   = 1'b0;
                nxt_new.rev   = flip ^ (vic ? attr_r[6] : rmb ? 1'b0 : attr_r[3]);
                nxt_new.wide  = 1'b0;
                nxt_new.cat   = attr_r[5];
                nxt_new.split = !vic;
                nxt_new.sbit  = 1'b0;
                nxt_new.x     = flip ? {~tc, 3'b000} : {tc, 3'b000};
                nxt_new.base  = {1'b0, vic ? {1'b0, attr_r[2:0]} : attr_r[3:0], 4'd0};
                nxt_new.pens  = {32'd0, row8(w_lo, w_hi, {ty[1:0] ^ {2{vic ? attr_r[7] : rmb ? 1'b0 : attr_r[4]}}, 1'b0})};
                nxt_push = 1'b1;
                got <= 4'd0;
                tc  <= tc + 5'd1;
                if (tc == 5'd31) begin sk <= 6'd0; ps <= P_S_PR; end
                else ps <= P_T_SCR;
            end
        end

        // sprites: order byte, then its four bytes
        P_S_PR:  begin vr6_a <= v_ctl ? 8'h9F - {2'b0, sk} : 8'h80 + {2'b0, sk}; ps <= P_S_PR2; end
        P_S_PR2: ps <= P_S_B0;
        P_S_B0:  begin spr_pr <= pr_o[6].b_q; vr6_a <= {1'b0, pr_o[6].b_q[4:0], 2'b00}; ps <= P_S_B1; end
        P_S_B1:  begin vr6_a <= s_offs + 8'd1; ps <= P_S_B2; end
        P_S_B2:  begin vr6_a <= s_offs + 8'd2; sb0 <= pr_o[6].b_q; ps <= P_S_B3; end
        P_S_B3:  begin vr6_a <= s_offs + 8'd3; sb1 <= pr_o[6].b_q; ps <= P_S_TEST; end
        P_S_TEST: begin
            sb2 <= pr_o[6].b_q;
            if (sdy[8:4] == 5'd0) begin
                srow <= (sb1[7] ^ flip) ? 4'd15 - sdy[3:0] : sdy[3:0];
                sfx  <= sb1[6] ^ flip;
                ps   <= P_S_REQ;
            end
            else if (sk == 6'd31) ps <= P_DONE;
            else begin sk <= sk + 6'd1; ps <= P_S_PR; end
        end
        P_S_REQ: begin
            sxs <= !flip ? pr_o[6].b_q : v_ctl ? 8'd241 - pr_o[6].b_q : 8'd240 - pr_o[6].b_q;
            vreq[7:4] <= 4'b1111;
            vaddr4 <= s_rowa;
            vaddr5 <= s_rowa + 25'd16;
            vaddr6 <= s_rowa + half;
            vaddr7 <= s_rowa + half + 25'd16;
            got <= 4'd0;
            ps  <= P_S_WAIT;
        end
        P_S_WAIT: begin
            if (rom_rdy[4]) begin w_lo  <= rom_q; vreq[4] <= 1'b0; got[0] <= 1'b1; end
            if (rom_rdy[5]) begin w_lo2 <= rom_q; vreq[5] <= 1'b0; got[1] <= 1'b1; end
            if (rom_rdy[6]) begin w_hi  <= rom_q; vreq[6] <= 1'b0; got[2] <= 1'b1; end
            if (rom_rdy[7]) begin w_hi2 <= rom_q; vreq[7] <= 1'b0; got[3] <= 1'b1; end
            if (got == 4'b1111 && (!nxt_v || take)) begin
                nxt_new.spr   = 1'b1;
                nxt_new.rev   = sfx;
                nxt_new.wide  = 1'b1;
                nxt_new.cat   = 1'b0;
                nxt_new.split = 1'b0;
                nxt_new.sbit  = spr_pr[7];
                nxt_new.x     = sxs;
                nxt_new.base  = {1'b1, sb1[3:0], 4'd0};
                nxt_new.pens  = {row8(w_lo2, w_hi2, {srow[1:0], 1'b0}), row8(w_lo, w_hi, {srow[1:0], 1'b0})};
                nxt_push = 1'b1;
                if (sk == 6'd31) ps <= P_DONE;
                else begin sk <= sk + 6'd1; ps <= P_S_PR; end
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

    if (run_rst) begin
        nxt_v <= 1'b0;
        vreq  <= 6'd0;
        ps    <= P_IDLE;
    end
    else if (line_start) begin
        nxt_v    <= 1'b0;
        tc       <= 5'd0;
        drain_to <= rv_vis ? P_T_SCR : P_IDLE;
        ps       <= (vreq != 6'd0) ? P_DRAIN : rv_vis ? P_T_SCR : P_IDLE;
    end
end

/////////////////////////////  Display  /////////////////////////////
// pixel period = 6 clocks: line buffer at ph 0, palette RAM low byte at ph 1, high byte at ph 2

wire [8:0] lb_q = {pr_o[3].a_q[0], pr_o[2].a_q};
logic [7:0] pal_lo;
logic [3:0] cr, cg, cb;

always_comb pal_ra = (ph == 3'd1) ? {1'b0, lb_q} : {1'b1, lb_q};

always_ff @(posedge clk) begin
    if (ph == 3'd2) pal_lo <= pr_o[5].b_q;
    if (ph == 3'd3) begin cr <= pal_lo[3:0]; cg <= pal_lo[7:4]; cb <= pr_o[5].b_q[3:0]; end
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
