//============================================================================
//  nyc_board - Taito N.Y. Captor board (nycaptor, cyclshtg, bronx, colt)
//  Copyright (C) 2026 Rodimus
//  Based on MAME nycaptor.cpp (Tomasz Slanina, BSD-3-Clause)
//
//  game_flags2: 0 nycaptor (68705), 1 cyclshtg (MCU not dumped), 2 bronx (bootleg, no MCU), 3 colt (bootleg, no MCU).
//  Clock 48 MHz: main, sub and sound Z80 4 MHz (the sub CPU on the other half of the 12-clock period), AY-3-8910 x 2
//  and MSM5232 2 MHz, 68705 2 MHz, pixel 8 MHz (/6), raster 492 x 271 = 60.00 Hz (the reference's 60 Hz: the game's
//  random behaviour follows the CPU cycles per frame; 509 x 262 = 59.99 Hz diverged after 260 frames of play; the real
//  board's raster is not known), visible 256 x 224 (lines 16-239).
//  Pools: z80_0 main, z80_1 sound, z80_2 sub, mc68705p3_0 (nycaptor), ay8910_0 / ay8910_1, msm5232_0.
//  RAM blocks: 0 shared RAM 8K e000-ffff (port A main / sub, port B hiscore), 1 sound RAM 2K, 2 / 3 line buffer (two
//  lines x 256: palette index bits 7-0 / {rank, index bit 8}), 4 video RAM 2K / 4K, 5 palette RAM 2 x 512, 6 sprite +
//  scroll RAM 256. Blocks 0 / 4 / 5 / 6 port A: the main CPU on even clocks, the sub CPU on odd clocks, each CPU reads
//  through its own data latch; port B = renderer (4 / 5 / 6).
//  Program store: main 0000-7fff, sound 0000-bfff, sub 0000-7fff. Main 8000-bfff = 16K bank of maincpu + 0x10000
//  (DDR3, ROM channel 0). bronx / colt main CPU ROM bits are stored reversed (bit 0 <-> 7): reversed on read.
//  ROM channels: 0 main bank window, 1 sub CPU I/O reads (region user1, cyclshtg / bronx / colt), 2 / 3 tile row planes
//  1-0 / 3-2, 4-7 sprite row. Index 0: maincpu 0x00000, user1 0x68000, gfx 0x78000 (stored inverted).
//  Light gun (sub CPU df00 / df01): gun = player cursor {y, x} from the top level's ctl_gun_cursor (horizontal sets
//  x 0-255 / y 0-223, cyclshtg / bronx turned: x 0-223 / y 0-255); the board turns it into picture coordinates and
//  draws the crosshair there.
//============================================================================

module nyc_board
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    input  logic  [7:0] game_flags2,
    output logic        ce_pix,

    input  logic [63:0] in_ports,
    input  logic [15:0] gun,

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
localparam logic [24:0] USR_BASE  = 25'h68000;
localparam logic [24:0] GFX_BASE  = 25'h78000;
localparam logic [24:0] HALF      = 25'h10000;

wire built   = game_flags2 <= 8'd3;
wire nyc     = game_flags2 == 8'd0;
wire cyc     = game_flags2 == 8'd1;
wire boot    = game_flags2 == 8'd2 || game_flags2 == 8'd3;    // bronx / colt (bronx maps, bootleg bit order)
wire colt    = game_flags2 == 8'd3;
wire vram4k  = !nyc;
wire sub_io  = !nyc;
wire turned  = cyc || game_flags2 == 8'd2;                     // ROT90 sets: the gun cursor comes in turned
wire run_rst = reset || !built;
wire cflip   = crt_flip;

logic        mreq, ioreq;
logic [24:0] maddr, ioaddr;
logic  [7:2] vreq = 6'd0;
logic [24:0] vaddr2, vaddr3, vaddr4, vaddr5, vaddr6, vaddr7;
assign rom_req = {vreq, ioreq, mreq};
assign rom_addr[0] = maddr;
assign rom_addr[1] = ioaddr;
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

function automatic logic [7:0] rev8(input logic [7:0] d);
    rev8 = {d[0], d[1], d[2], d[3], d[4], d[5], d[6], d[7]};
endfunction

/////////////////////////////  Clock enables  /////////////////////////////

logic  [3:0] div12 = 4'd0;
logic  [4:0] div24 = 5'd0;
logic  [2:0] ph    = 3'd0;
logic        tq    = 1'b0;           // shared RAM port A owner: 0 main CPU, 1 sub CPU

always_ff @(posedge clk) begin
    div12 <= (div12 == 4'd11) ? 4'd0 : div12 + 4'd1;
    div24 <= (div24 == 5'd23) ? 5'd0 : div24 + 5'd1;
    ph    <= (ph == 3'd5) ? 3'd0 : ph + 3'd1;
    tq    <= !tq;
end

wire ce4   = div12 == 4'd0 && !pause;
wire ce4s  = div12 == 4'd6 && !pause;
wire ce2   = div24 == 5'd0 && !pause;
assign ce_pix = ph == 3'd5;

/////////////////////////////  Raster  /////////////////////////////

logic [8:0] hcnt = 9'd0;
logic [8:0] vcnt = 9'd0;

always_ff @(posedge clk) begin
    if (ce_pix) begin
        if (hcnt == 9'd491) begin
            hcnt <= 9'd0;
            vcnt <= (vcnt == 9'd270) ? 9'd0 : vcnt + 9'd1;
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
wire       line_start = ce_pix && hcnt == 9'd491;
wire       vblank_irq = line_start && vcnt == 9'd239;

/////////////////////////////  Random numbers  /////////////////////////////

// REF-APPROX-20261203 begin
// bronx / colt: main d401 and sub d805 read a random byte (the reference model returns its own random generator; the
// bootleg's real source for these reads is unknown). cyclshtg / bronx / colt: main d000 reads 7 and d805 / d807 read
// 0xff (cyclshtg's MCU is not dumped, the bootlegs have none: the reference model's stand-in replies).
logic [15:0] lfsr = 16'hACE1;
always_ff @(posedge clk) lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
wire [7:0] rnd_byte     = lfsr[7:0];
wire [7:0] stub_mcu_d   = 8'h07;
wire [7:0] stub_mcu_st  = 8'hFF;
// REF-APPROX-20261203 end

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

wire m_sel_fix  = !ma[15];
wire m_sel_bank = ma[15:14] == 2'b10;
wire m_sel_vram = vram4k ? ma[15:12] == 4'hC : ma[15:11] == 5'b11000;
wire m_sel_spr  = ma[15:8] == 8'hDC && ma[7:0] < 8'hC0;
wire m_sel_pal  = ma[15:8] == 8'hDD || ma[15:8] == 8'hDE;
wire m_sel_ram  = ma[15:13] == 3'b111;
wire m_sel_shr  = m_sel_vram || m_sel_spr || m_sel_pal || m_sel_ram;

logic [7:0] gfxctrl = 8'd0, genctl = 8'd0;
logic       snd_reset = 1'b0;
logic [7:0] latch1 = 8'd0, latch2 = 8'd0;
logic       pend1 = 1'b0, pend2 = 1'b0;
wire  [1:0] bank   = nyc ? {1'b0, genctl[3]} : genctl[3:2];
wire  [1:0] char_bank = gfxctrl[4:3];
wire        pal_bank  = gfxctrl[5];

logic [7:0] m_rom_q;
logic       m_wait_n;

taitoz80_romline main_rom
(
    .clk(clk), .reset(run_rst), .rd(m_rd && m_sel_bank), .addr(MAIN_BASE + HALF + {9'd0, bank, ma[13:0]}),
    .q(m_rom_q), .wait_n(m_wait_n), .req(mreq), .req_addr(maddr), .rdy(rom_rdy[0]), .rdq(rom_q)
);

logic [7:0] mcu_latch, mcu_status, mcu_pa_in;
logic [3:0] mcu_pc_in;
logic       mcu_irq_n;

taitoz80_mcuhost mcuhost
(
    .clk(clk), .reset(run_rst || !nyc),
    .host_wr(m_wr_stb && ma == 16'hD000 && nyc), .host_rd(m_rd_stb && ma == 16'hD000 && nyc),
    .host_d(z80_0_o.dout), .mcu_latch(mcu_latch), .status(mcu_status),
    .pa_out(mc68705p3_0_o.pa_out), .pb_out(mc68705p3_0_o.pb_out), .pa_in(mcu_pa_in), .pc_in(mcu_pc_in),
    .irq_n(mcu_irq_n)
);

assign mc68705p3_0_i.reset    = run_rst || !nyc;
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

wire [7:0] snd_flag = {6'd0, pend2, pend1};

logic [7:0] m_io_q;
always_comb begin
    m_io_q = 8'h00;
    case (ma)
        16'hD000: m_io_q = nyc ? mcu_latch : stub_mcu_d;
        16'hD002: m_io_q = genctl;
        16'hD400: m_io_q = latch2;
        16'hD401: m_io_q = boot ? rnd_byte : 8'h00;
        16'hD800: m_io_q = swa;
        16'hD801: m_io_q = swb;
        16'hD802: m_io_q = swc;
        16'hD803: m_io_q = sys_p;
        16'hD804: m_io_q = p1;
        16'hD805: m_io_q = nyc ? {6'd0, mcu_status[1], 1'b0} : stub_mcu_st;
        16'hD806: m_io_q = snd_flag;
        16'hD807: m_io_q = nyc ? {7'd0, mcu_status[0]} : stub_mcu_st;
        16'hDF03: m_io_q = gfxctrl;
        default: ;
    endcase
end

logic m_irq = 1'b0;
always_ff @(posedge clk) begin
    if (run_rst) m_irq <= 1'b0;
    else if (vblank_irq) m_irq <= 1'b1;
    else if (m_ack) m_irq <= 1'b0;
end

logic [7:0] m_lat = 8'd0, s_lat = 8'd0;

logic [7:0] m_di;
always_comb begin
    m_di = 8'h00;
    if (m_ack)           m_di = 8'hFF;
    else if (m_sel_fix)  m_di = boot ? rev8(prog_q[0]) : prog_q[0];
    else if (m_sel_bank) m_di = boot ? rev8(m_rom_q) : m_rom_q;
    else if (m_sel_shr)  m_di = m_lat;
    else                 m_di = m_io_q;
end

assign z80_0_i.reset_n = !run_rst;
assign z80_0_i.ce      = ce4;
assign z80_0_i.wait_n  = m_wait_n;
assign z80_0_i.int_n   = !m_irq;
assign z80_0_i.nmi_n   = 1'b1;
assign z80_0_i.di      = m_di;

/////////////////////////////  Sub CPU  /////////////////////////////

wire [15:0] xa     = z80_2_o.a;
wire        x_mreq = !z80_2_o.mreq_n && z80_2_o.rfsh_n;
wire        x_rd   = x_mreq && !z80_2_o.rd_n;
wire        x_wr   = x_mreq && !z80_2_o.wr_n;
wire        x_iord = !z80_2_o.iorq_n && z80_2_o.m1_n && !z80_2_o.rd_n;
wire        x_ack  = !z80_2_o.m1_n && !z80_2_o.iorq_n;

logic x_wr_q = 1'b0;
always_ff @(posedge clk) x_wr_q <= x_wr;
wire x_wr_stb = x_wr && !x_wr_q;

wire x_sel_fix  = !xa[15];
wire x_sel_vram = vram4k ? xa[15:12] == 4'hC : xa[15:11] == 5'b11000;
wire x_sel_spr  = xa[15:8] == 8'hDC && xa[7:0] < 8'hA0;
wire x_sel_scr  = xa[15:8] == 8'hDC && xa[7:5] == 3'b101;
wire x_sel_pal  = xa[15:8] == 8'hDD || xa[15:8] == 8'hDE;
wire x_sel_ram  = xa[15:13] == 3'b111;
wire x_sel_shr  = x_sel_vram || x_sel_spr || x_sel_pal || x_sel_ram;
wire x_wsel_shr = x_sel_shr || x_sel_scr;

// light gun: player cursor -> picture coordinates (x 0-255, visible row 0-223); turned sets: x = cursor y,
// row = 223 - cursor x. The beam-counter reads follow the reference's port scaling (row spread over 0-255).
wire  [7:0] gun_px  = gun[7:0];
wire  [7:0] gun_py  = gun[15:8];
wire  [7:0] gun_x   = turned ? gun_py : gun_px;
wire  [7:0] gun_row = turned ? 8'd223 - gun_px : gun_py;
wire [16:0] gun_sc  = {9'd0, gun_row} * 17'd293;
wire  [7:0] beam_x  = (gun_x + 8'h27) | 8'h01;
wire  [7:0] beam_y  = gun_sc[15:8] - 8'd8;

logic [7:0] x_io_q;
always_comb begin
    x_io_q = 8'h00;
    case (xa)
        16'hD800: x_io_q = swa;
        16'hD801: x_io_q = swb;
        16'hD802: x_io_q = swc;
        16'hD803: x_io_q = sys_p;
        16'hD804: x_io_q = p1;
        16'hD805: x_io_q = boot ? rnd_byte : 8'h00;
        16'hD807: x_io_q = boot ? stub_mcu_st : 8'h00;
        16'hDF00: x_io_q = beam_x;
        16'hDF01: x_io_q = beam_y;
        16'hDF02: x_io_q = 8'h01;
        16'hDF03: x_io_q = gfxctrl;
        default: ;
    endcase
end

logic [7:0] x_io_rom;
logic       x_wait_n;

taitoz80_romline sub_io_rom
(
    .clk(clk), .reset(run_rst), .rd(x_iord && sub_io && !xa[15]), .addr(USR_BASE + {10'd0, xa[14:0]}),
    .q(x_io_rom), .wait_n(x_wait_n), .req(ioreq), .req_addr(ioaddr), .rdy(rom_rdy[1]), .rdq(rom_q)
);

// sub CPU reset = d002 bit 1 low. The control latch clears at reset (the reference's register reset value), so the sub
// CPU stays in reset until the main CPU sets bit 1. Every set's main CPU writes d002 = 0 as its first act and tests the
// shared RAM (the sub CPU's stack and work area) with the sub CPU held; bronx / cyclshtg clear it again around their
// RAM test, then set bits 1-0 and wait in a delay loop while the sub CPU boots (di / ld sp / im 1 / ei).
// d001 is not a sub CPU control: it is written as `ld (d001),a` with whatever A holds (RAM test loop counters, a
// 768-step delay counter, a flag value, 0 in the idle loops) and from endless loops after an error message = an
// address-only strobe, a watchdog clear #unverified (no reset counter modelled: its period is not known).
wire sub_rst = !genctl[1];

// vblank interrupt latch: set at the start of vblank, cleared by the sub CPU's acknowledge (one handler per frame: the
// handler re-enables interrupts at its end, well inside vblank, so a vblank-long level would re-enter it). Cleared
// while the sub CPU is in reset #unverified (the sub CPU's reset path enables interrupts, so either way is harmless)
logic x_irq = 1'b0;
always_ff @(posedge clk) begin
    if (run_rst || sub_rst) x_irq <= 1'b0;
    else if (vblank_irq) x_irq <= 1'b1;
    else if (x_ack) x_irq <= 1'b0;
end

logic [7:0] x_di;
always_comb begin
    x_di = 8'h00;
    if (x_ack)                        x_di = 8'hFF;
    else if (!z80_2_o.iorq_n)         x_di = (sub_io && !xa[15]) ? x_io_rom : 8'h00;
    else if (x_sel_fix)               x_di = prog_q[2];
    else if (x_sel_shr)               x_di = s_lat;
    else                              x_di = x_io_q;
end

assign z80_2_i.reset_n = !(run_rst || sub_rst);
assign z80_2_i.ce      = ce4s;
assign z80_2_i.wait_n  = x_wait_n;
assign z80_2_i.int_n   = !x_irq;
assign z80_2_i.nmi_n   = 1'b1;
assign z80_2_i.di      = x_di;

// control registers (main CPU; bronx / colt's sub CPU also writes df03)
always_ff @(posedge clk) begin
    if (run_rst) begin
        gfxctrl <= 8'd0; genctl <= 8'd0; snd_reset <= 1'b0;
    end
    else begin
        if (m_wr_stb) begin
            if (ma == 16'hDF03) gfxctrl <= z80_0_o.dout;
            if (ma == 16'hD002) genctl <= z80_0_o.dout;
            if (ma == 16'hD403) snd_reset <= z80_0_o.dout[0];
        end
        if (x_wr_stb && boot && xa == 16'hDF03) gfxctrl <= z80_2_o.dout;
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

wire s_sel_rom = sa[15:14] != 2'b11;
wire s_sel_ram = sa[15:11] == 5'b11000;
wire s_sel_ay0 = sa[15:1] == 15'h6400;
wire s_sel_ay1 = sa[15:1] == 15'h6401;
wire s_sel_msm = sa[15:4] == 12'hC90 && sa[3:0] <= 4'hD;
assign prog_a = {xa, sa, ma};

logic [18:0] tmr = 19'd0;
logic        s_irq = 1'b0, nmi_en = 1'b1;
logic  [7:0] dac = 8'h80;

always_ff @(posedge clk) begin
    if (run_rst) tmr <= 19'd0;
    else if (!pause) tmr <= (tmr == 19'd393215) ? 19'd0 : tmr + 19'd1;
    if (s_rst) s_irq <= 1'b0;
    else if (!pause && tmr == 19'd393215) s_irq <= 1'b1;
    else if (s_ack) s_irq <= 1'b0;
    // the NMI gate and the DAC are not reset with the sound CPU (d403)
    if (run_rst) begin
        nmi_en <= 1'b1; dac <= 8'h80;
    end
    else begin
        if (s_wr_stb) begin
            if (sa == 16'hD200) nmi_en <= 1'b1;
            if (sa == 16'hD400) nmi_en <= 1'b0;
            if (sa == 16'hD600) dac <= z80_1_o.dout;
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
        if (s_wr_stb && sa == 16'hD000) begin latch2 <= z80_1_o.dout; pend2 <= 1'b1; end
        if (s_rd_stb && sa == 16'hD000) pend1 <= 1'b0;
    end
end

logic [7:0] s_di;
always_comb begin
    s_di = 8'h00;
    if (s_ack)               s_di = 8'hFF;
    else if (s_sel_rom)      s_di = prog_q[1];
    else if (s_sel_ram)      s_di = pr_o[1].a_q;
    else if (sa == 16'hD000) s_di = latch1;
end

assign z80_1_i.reset_n = !s_rst;
assign z80_1_i.ce      = ce4;
assign z80_1_i.wait_n  = 1'b1;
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
assign ay8910_0_i.ym     = 1'b0;

assign ay8910_1_i.rst    = run_rst;
assign ay8910_1_i.ce     = ce2;
assign ay8910_1_i.sel    = 1'b1;
assign ay8910_1_i.bdir   = ay1_wr;
assign ay8910_1_i.bc2    = 1'b1;
assign ay8910_1_i.bc1    = ay1_wr && !sa[0];
assign ay8910_1_i.din    = z80_1_o.dout;
assign ay8910_1_i.ioa_in = 8'hFF;
assign ay8910_1_i.iob_in = 8'hFF;
assign ay8910_1_i.ym     = 1'b0;

wire msm_bus = s_wr && s_sel_msm;

assign msm5232_0_i.rst    = run_rst;
assign msm5232_0_i.ce     = ce2;
assign msm5232_0_i.sreset = 1'b0;
assign msm5232_0_i.cs_n   = !msm_bus;
assign msm5232_0_i.wr_n   = !msm_bus;
assign msm5232_0_i.a      = sa[3:0];
assign msm5232_0_i.din    = z80_1_o.dout;

// AY-3-8910 x 0.15 each, MSM5232 x 1.0 each output, DAC x 0.25 (1.0 = 32768)
logic signed [23:0] p_ay;
logic signed [19:0] p_msm, mix_sum;
always_comb begin
    p_ay  = ($signed(ay8910_0_o.mix) + $signed(ay8910_1_o.mix)) * 24'sd19;
    p_msm = $signed(msm5232_0_o.g1_2) + $signed(msm5232_0_o.g1_4) + $signed(msm5232_0_o.g1_8) + $signed(msm5232_0_o.g1_16)
          + $signed(msm5232_0_o.g2_2) + $signed(msm5232_0_o.g2_4) + $signed(msm5232_0_o.g2_8) + $signed(msm5232_0_o.g2_16);
    mix_sum = $signed(p_ay[23:7]) + p_msm + ($signed({1'b0, dac}) * 20'sd64 - 20'sd8192);
end

always_ff @(posedge clk) begin
    if (mix_sum > 20'sd32767)       audio_l <= 16'sd32767;
    else if (mix_sum < -20'sd32768) audio_l <= -16'sd32768;
    else                            audio_l <= mix_sum[15:0];
end
assign audio_r = audio_l;

/////////////////////////////  Priority (tile groups, draw order)  /////////////////////////////

// REF-APPROX-20261203 begin
// The board's real tile / sprite priority logic is unknown. The reference model picks it from game RAM: "spot" =
// e298 when e299 (lives) is non-zero, nycaptor and colt only, else 0. The spot value chooses a tile group (pen split
// between the front and back layer: group 0 pens 0-10 front, 1 pens 0-8, 2 pens 0-1, 3 pens 0-3) and one of four
// fixed draw orders of {tile category x front / back, sprite priority 0-7}. Here the two bytes are snooped from the
// CPU writes and the draw order becomes a per-pixel rank (painter order of the reference = highest rank wins, equal
// rank = later sprite wins); rank 0 = not drawn in that order (shown black).
logic [7:0] spot_e298 = 8'd0, spot_e299 = 8'd0;
always_ff @(posedge clk) begin
    if (run_rst) begin spot_e298 <= 8'd0; spot_e299 <= 8'd0; end
    else begin
        if (m_wr && tq == 1'b0 && ma == 16'hE298) spot_e298 <= z80_0_o.dout;
        if (m_wr && tq == 1'b0 && ma == 16'hE299) spot_e299 <= z80_0_o.dout;
        if (x_wr && tq == 1'b1 && xa == 16'hE298) spot_e298 <= z80_2_o.dout;
        if (x_wr && tq == 1'b1 && xa == 16'hE299) spot_e299 <= z80_2_o.dout;
        if (hs_write && hs_address == 16'hE298) spot_e298 <= hs_data_in;
        if (hs_write && hs_address == 16'hE299) spot_e299 <= hs_data_in;
    end
end
wire [7:0] spot = ((nyc || colt) && spot_e299 != 8'd0) ? spot_e298 : 8'd0;

// front-layer pen limit of a tile (pens 0..limit are front)
function automatic logic [3:0] grp_limit(input logic [7:0] sp, input logic [3:0] pal, input logic [1:0] tcat);
    logic [1:0] g;
    g = 2'd0;
    if (sp == 8'd0 && pal == 4'd6) g = 2'd1;
    if ((sp == 8'd3 && pal == 4'd8) || (sp == 8'd1 && pal == 4'd12)) g = 2'd2;
    if (sp == 8'd1 && tcat == 2'd2) g = 2'd3;
    case (g)
        2'd0: grp_limit = 4'd10;
        2'd1: grp_limit = 4'd8;
        2'd2: grp_limit = 4'd1;
        default: grp_limit = 4'd3;
    endcase
endfunction

// rank of a tile pixel: category, front (layer 0) / back (layer 1)
function automatic logic [3:0] tile_rank(input logic [1:0] o, input logic [1:0] tcat, input logic tfront);
    logic [2:0] k;
    k = {tcat, tfront};
    tile_rank = 4'd0;
    case (o)
        2'd0: case (k) 3'd6: tile_rank = 4'd1; 3'd7: tile_rank = 4'd3; 3'd4: tile_rank = 4'd4; 3'd5: tile_rank = 4'd5;
                       3'd2: tile_rank = 4'd6; 3'd3: tile_rank = 4'd8; 3'd0: tile_rank = 4'd11; default: tile_rank = 4'd13; endcase
        2'd1: case (k) 3'd6: tile_rank = 4'd1; 3'd7: tile_rank = 4'd2; 3'd4: tile_rank = 4'd5; 3'd2: tile_rank = 4'd6;
                       3'd3: tile_rank = 4'd8; 3'd5: tile_rank = 4'd9; 3'd0: tile_rank = 4'd11; default: tile_rank = 4'd12; endcase
        2'd2: case (k) 3'd6: tile_rank = 4'd1; 3'd7: tile_rank = 4'd2; 3'd2: tile_rank = 4'd3; 3'd3: tile_rank = 4'd5;
                       3'd4: tile_rank = 4'd6; 3'd5: tile_rank = 4'd7; 3'd0: tile_rank = 4'd9; default: tile_rank = 4'd10; endcase
        default: case (k) 3'd2: tile_rank = 4'd1; 3'd3: tile_rank = 4'd3; 3'd0: tile_rank = 4'd5; 3'd1: tile_rank = 4'd6;
                       default: tile_rank = 4'd0; endcase
    endcase
endfunction

// rank of a sprite by its order-byte priority (0 = not drawn in this order)
function automatic logic [3:0] spr_rank(input logic [1:0] o, input logic [2:0] pri);
    spr_rank = 4'd0;
    case (o)
        2'd0: case (pri) 3'd6: spr_rank = 4'd2; 3'd3: spr_rank = 4'd7; 3'd0: spr_rank = 4'd9; 3'd2: spr_rank = 4'd10;
                         3'd1: spr_rank = 4'd12; default: spr_rank = 4'd0; endcase
        2'd1: case (pri) 3'd3: spr_rank = 4'd3; 3'd2: spr_rank = 4'd4; 3'd1: spr_rank = 4'd7; 3'd0: spr_rank = 4'd10;
                         default: spr_rank = 4'd0; endcase
        2'd2: case (pri) 3'd1: spr_rank = 4'd4; 3'd0: spr_rank = 4'd8; default: spr_rank = 4'd0; endcase
        default: case (pri) 3'd1: spr_rank = 4'd2; 3'd0: spr_rank = 4'd4; default: spr_rank = 4'd0; endcase
    endcase
endfunction
// REF-APPROX-20261203 end

/////////////////////////////  RAM pool  /////////////////////////////

logic       lb_we2, lb_we3;
logic [8:0] lb_wa;
logic [7:0] lb_wd2, lb_wd3;
wire  [8:0] lb_ra = {vcnt[0], cflip ? ~hcnt[7:0] : hcnt[7:0]};

logic [11:0] vr4_a;
logic  [7:0] vr6_a;
logic  [9:0] pal_ra;

// port A owner this clock: main CPU (tq 0) or sub CPU (tq 1)
wire [15:0] pa_a   = tq ? xa : ma;
wire  [7:0] pa_d   = tq ? z80_2_o.dout : z80_0_o.dout;
wire        pa_bnk = pal_bank;
wire        we_ram = tq ? (x_wr && x_sel_ram)  : (m_wr && m_sel_ram);
wire        we_vr  = tq ? (x_wr && x_sel_vram) : (m_wr && m_sel_vram);
wire        we_pal = tq ? (x_wr && x_sel_pal)  : (m_wr && m_sel_pal);
wire        we_spr = tq ? (x_wr && (x_sel_spr || x_sel_scr)) : (m_wr && m_sel_spr);

always_comb begin
    pr_i = '0;
    pr_i[0].a_addr = {3'd0, pa_a[12:0]};
    pr_i[0].a_d    = pa_d;
    pr_i[0].a_we   = we_ram;
    pr_i[0].b_addr = {3'd0, hs_address[12:0]};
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

    pr_i[4].a_addr = {4'd0, vram4k ? pa_a[11] : 1'b0, pa_a[10:0]};
    pr_i[4].a_d    = pa_d;
    pr_i[4].a_we   = we_vr;
    pr_i[4].b_addr = {4'd0, vr4_a};

    pr_i[5].a_addr = {6'd0, !pa_a[8], pa_bnk, pa_a[7:0]};      // dd00 low byte, de00 high byte
    pr_i[5].a_d    = pa_d;
    pr_i[5].a_we   = we_pal;
    pr_i[5].b_addr = {6'd0, pal_ra};

    pr_i[6].a_addr = {8'd0, pa_a[7:0]};
    pr_i[6].a_d    = pa_d;
    pr_i[6].a_we   = we_spr;
    pr_i[6].b_addr = {8'd0, vr6_a};
end

// each CPU's read latch takes port A's answer in the clock after its address was presented
always_ff @(posedge clk) begin
    if (tq) begin
        m_lat <= m_sel_ram ? pr_o[0].a_q : m_sel_vram ? pr_o[4].a_q : m_sel_pal ? pr_o[5].a_q : pr_o[6].a_q;
    end
    else begin
        s_lat <= x_sel_ram ? pr_o[0].a_q : x_sel_vram ? pr_o[4].a_q : x_sel_pal ? pr_o[5].a_q : pr_o[6].a_q;
    end
end

assign hs_data_out = pr_o[0].b_q;

/////////////////////////////  Line renderer  /////////////////////////////
// During line V the renderer builds line V + 1 (mirrored for CRT flip) in the other half of the line buffer: the tile
// layer first (every pixel, with its rank), then sprites in order-list order 0x9F -> 0x80, each opaque pixel written
// when its rank is at least the rank already there (read-modify-write, 2 clocks per opaque pixel).

logic [8:0] rv = 9'd0;
wire  [8:0] rv_next = (vcnt >= 9'd269) ? vcnt - 9'd269 : vcnt + 9'd2;
always_ff @(posedge clk) if (line_start) rv <= rv_next;
wire  [7:0] ry      = cflip ? 8'd255 - rv[7:0] : rv[7:0];
wire        rv_vis  = rv_next >= 9'd16 && rv_next <= 9'd239;

typedef struct packed {
    logic        spr;       // sprite item (pen 15 transparent, rank test against the line buffer)
    logic        rev;       // pens run right to left
    logic        wide;      // 16 pixels (else 8)
    logic  [1:0] cat;       // tile category
    logic  [3:0] lim;       // tile: front-layer pen limit
    logic  [3:0] srank;     // sprite rank
    logic  [7:0] x;         // screen x of the first pixel (wraps at 256)
    logic  [8:0] base;      // palette base
    logic [63:0] pens;
} item_t;

item_t      nxt, cur;
logic       nxt_v = 1'b0, cur_v = 1'b0;
logic [3:0] wi;
logic       wph = 1'b0;          // sprite pixel: 0 = read the line buffer, 1 = write
logic [1:0] ord = 2'd0;          // draw order of this line (spot & 3)

wire [3:0] wlen  = cur.wide ? 4'd15 : 4'd7;
wire [3:0] pidx  = cur.rev ? wlen - wi : wi;
wire [3:0] pen   = cur.pens[{pidx, 2'b00} +: 4];
wire [7:0] wx    = cur.x + {4'd0, wi};
wire       front = pen <= cur.lim;

// line buffer high byte: [7:4] rank, [0] palette index bit 8
wire [7:0] old3     = pr_o[3].b_q;
wire       spr_pix  = cur_v && cur.spr && pen != 4'd15;
wire       spr_wins = cur.srank >= old3[7:4];

always_comb begin
    lb_wa  = {rv[0], wx};
    lb_we2 = 1'b0;
    lb_we3 = 1'b0;
    lb_wd2 = cur.base[7:0] | {4'd0, pen};
    lb_wd3 = {tile_rank(ord, cur.cat, front), 3'd0, cur.base[8]};
    if (cur_v && !cur.spr) begin
        lb_we2 = 1'b1;
        lb_we3 = 1'b1;
    end
    else if (spr_pix && wph && spr_wins) begin
        lb_we2 = 1'b1;
        lb_we3 = 1'b1;
        lb_wd3 = {cur.srank, 3'd0, 1'b1};
    end
end

wire step = !cur_v || !cur.spr || pen == 4'd15 || wph;
wire take = !cur_v || (wi == wlen && step);

always_ff @(posedge clk) begin
    if (line_start) begin
        cur_v <= 1'b0;
        wi    <= 4'd0;
        wph   <= 1'b0;
        ord   <= spot[1:0];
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
logic  [7:0] attr_r;
logic  [7:0] spot_l;

wire [4:0]  t_col  = tc;
wire [7:0]  ty_c   = ry + tscr;
wire [7:0]  tattr  = pr_o[4].b_q;
wire [11:0] tnum   = {char_bank, tattr[7:6], tcode};

wire [3:0]  s_rank  = spr_rank(ord, spr_pr[7:5]);
wire [7:0]  s_offs  = {1'b0, spr_pr[4:0], 2'b00};
wire [8:0]  sy_raw  = 9'd240 - {1'b0, sb0};
wire [8:0]  sdy     = {1'b0, ry} - sy_raw;
wire [9:0]  scode   = {1'b0, sb1[4], sb2};
wire [24:0] s_rowa  = GFX_BASE + {9'd0, scode, srow[3], 1'b0, srow[2:0], 1'b0};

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
            vr4_a <= {1'b0, ty_c[7:3], t_col, 1'b0};
            ps    <= P_T_ATTR;
            got   <= 4'd0;
        end
        P_T_ATTR: begin
            if (got == 4'd0) begin vr4_a <= {1'b0, ty[7:3], t_col, 1'b1}; got <= 4'd1; end
            else if (got == 4'd1) begin tcode <= pr_o[4].b_q; got <= 4'd2; end
            else begin
                attr_r <= tattr;
                vreq[2] <= 1'b1;
                vreq[3] <= 1'b1;
                vaddr2 <= GFX_BASE + {9'd0, tnum, ty[2:0], 1'b0};
                vaddr3 <= GFX_BASE + HALF + {9'd0, tnum, ty[2:0], 1'b0};
                got <= 4'd0;
                ps  <= P_T_WAIT;
            end
        end
        P_T_WAIT: begin
            if (rom_rdy[2]) begin w_lo <= rom_q; vreq[2] <= 1'b0; got[0] <= 1'b1; end
            if (rom_rdy[3]) begin w_hi <= rom_q; vreq[3] <= 1'b0; got[1] <= 1'b1; end
            if (got[1:0] == 2'b11 && (!nxt_v || take)) begin
                nxt_new.spr   = 1'b0;
                nxt_new.rev   = 1'b0;
                nxt_new.wide  = 1'b0;
                nxt_new.cat   = attr_r[5:4];
                nxt_new.lim   = grp_limit(spot_l, attr_r[3:0], attr_r[5:4]);
                nxt_new.srank = 4'd0;
                nxt_new.x     = {tc, 3'b000};
                nxt_new.base  = {1'b0, attr_r[3:0], 4'd0};
                nxt_new.pens  = {32'd0, row8(w_lo, w_hi, {ty[1:0], 1'b0})};
                nxt_push = 1'b1;
                got <= 4'd0;
                tc  <= tc + 5'd1;
                if (tc == 5'd31) begin sk <= 6'd0; ps <= P_S_PR; end
                else ps <= P_T_SCR;
            end
        end

        // sprites: order byte (0x9F down to 0x80), then its four bytes
        P_S_PR:  begin vr6_a <= 8'h9F - {2'b0, sk}; ps <= P_S_PR2; end
        P_S_PR2: ps <= P_S_B0;
        P_S_B0:  begin spr_pr <= pr_o[6].b_q; vr6_a <= {1'b0, pr_o[6].b_q[4:0], 2'b00}; ps <= P_S_B1; end
        P_S_B1:  begin vr6_a <= s_offs + 8'd1; ps <= P_S_B2; end
        P_S_B2:  begin vr6_a <= s_offs + 8'd2; sb0 <= pr_o[6].b_q; ps <= P_S_B3; end
        P_S_B3:  begin vr6_a <= s_offs + 8'd3; sb1 <= pr_o[6].b_q; ps <= P_S_TEST; end
        P_S_TEST: begin
            sb2 <= pr_o[6].b_q;
            if (sdy[8:4] == 5'd0 && s_rank != 4'd0) begin
                srow <= sb1[7] ? 4'd15 - sdy[3:0] : sdy[3:0];
                sfx  <= sb1[6];
                ps   <= P_S_REQ;
            end
            else if (sk == 6'd31) ps <= P_DONE;
            else begin sk <= sk + 6'd1; ps <= P_S_PR; end
        end
        P_S_REQ: begin
            sxs <= pr_o[6].b_q;
            vreq[7:4] <= 4'b1111;
            vaddr4 <= s_rowa;
            vaddr5 <= s_rowa + 25'd16;
            vaddr6 <= s_rowa + HALF;
            vaddr7 <= s_rowa + HALF + 25'd16;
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
                nxt_new.cat   = 2'd0;
                nxt_new.lim   = 4'd0;
                nxt_new.srank = s_rank;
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
        spot_l   <= spot;
        drain_to <= rv_vis ? P_T_SCR : P_IDLE;
        ps       <= (vreq != 6'd0) ? P_DRAIN : rv_vis ? P_T_SCR : P_IDLE;
    end
end

/////////////////////////////  Display  /////////////////////////////
// pixel period = 6 clocks: line buffer at ph 0, palette RAM low byte at ph 1, high byte at ph 2. Crosshair: the gun
// position in picture coordinates (turned with the picture by CRT flip).

wire [8:0] lb_q   = {pr_o[3].a_q[0], pr_o[2].a_q};
wire       lb_off = pr_o[3].a_q[7:4] == 4'd0;
logic [7:0] pal_lo;
logic [3:0] cr, cg, cb;
logic       blank_px;

always_comb pal_ra = (ph == 3'd1) ? {1'b0, lb_q} : {1'b1, lb_q};

wire [7:0] nat_x  = cflip ? ~hcnt[7:0] : hcnt[7:0];
wire [7:0] nat_y  = cflip ? 8'd255 - vcnt[7:0] : vcnt[7:0];
wire [7:0] gdx    = nat_x - gun_x;
wire [7:0] gdy    = nat_y - (gun_row + 8'd16);
wire       x_near = gdx <= 8'd4 || gdx >= 8'd252;
wire       y_near = gdy <= 8'd4 || gdy >= 8'd252;
wire       xhair  = (gdx == 8'd0 && y_near) || (gdy == 8'd0 && x_near);

always_ff @(posedge clk) begin
    if (ph == 3'd1) blank_px <= lb_off;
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
        else if (xhair) begin
            video_r <= 8'hFF; video_g <= 8'hFF; video_b <= 8'hFF;
        end
        else if (blank_px) begin
            video_r <= 8'd0; video_g <= 8'd0; video_b <= 8'd0;
        end
        else begin
            video_r <= {cr, cr}; video_g <= {cg, cg}; video_b <= {cb, cb};
        end
    end
end

endmodule
