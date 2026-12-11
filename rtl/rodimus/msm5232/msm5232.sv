// OKI MSM5232 8-voice tone generator: two groups of 4 voices, each voice a pitch ROM -> programmable counter -> 8-bit
// binary counter with 2' / 4' / 8' / 16' outputs (box-filtered per sample, as MAME integrates them), a noise mode, and
// an envelope from the charge / discharge of an external capacitor through three on-chip resistors; group outputs
// 2' / 4' / 8' / 16', the solo 8' / 16' outputs of voice 7, the noise output and the GATE pin.
// Based on MAME msm5232.cpp (Jarek Burczynski, Hiromitsu Shioya; GPL-2.0+): behaviour, quirks and arithmetic are
// MAME's, checked in lockstep against MAME's own code (verify/). This file is therefore offered under GPL-2.0+.
//
// One sample per 16 chip clocks (ce). MAME's envelope runs in double precision; its two divisions are done exactly:
//   (int)(D / rate) = floor(D * K / 2^(FSH + 5))   per board constants KTAB / FSH from verify/gen_tables.py, proven
//                                                   for every D 0..32768 and every rate the board can select
//   n = floor(x / SR) + 1                           restoring division, NB bits
// Per-board parameters (clock and the 8 capacitors): print them with
//   python3 -B -I verify/gen_tables.py params <clock Hz> <cap1> ... <cap8>
// The defaults are the Taito boards' (2 MHz, 1 uF on every voice: flstory, 40love, lkage, msisaac, buggychl, nycaptor,
// wyvernf0, bigevglf; ladyfrog too).
//
// Datapath: one voice at a time (voice state in an 8-entry MLAB), one envelope multiplier (16 x KW+5 bits), one
// output multiplier (18 x 12 bits), no other multiplier. Bus writes, soft resets and sample ticks pass through one
// event queue (QLOG2) so a sample is always computed with the state at its tick. Timing contract: README.md.

module msm5232 #(
    // BEGIN GENERATED PARAMS by verify/gen_tables.py
// gen_tables 2000000 Hz, caps 1e-06 1e-06 1e-06 1e-06 1e-06 1e-06 1e-06 1e-06 (MAME rates checked: every D 0..32768 x every duty shift x 3 resistors x 8 voices)
    parameter int SR    = 125000,
    parameter int US    = 4096,
    parameter int NSTEP = 8192,
    parameter int NB    = 9,
    parameter int KW    = 40,
    parameter int FSH   = 29,
    parameter logic [24*KW-1:0] KTAB = {
        40'h12B08817A, 40'h6C7C47FB7, 40'h879B59FA4C,    // voice 7: R53, R52, R51
        40'h12B08817A, 40'h6C7C47FB7, 40'h879B59FA4C,    // voice 6: R53, R52, R51
        40'h12B08817A, 40'h6C7C47FB7, 40'h879B59FA4C,    // voice 5: R53, R52, R51
        40'h12B08817A, 40'h6C7C47FB7, 40'h879B59FA4C,    // voice 4: R53, R52, R51
        40'h12B08817A, 40'h6C7C47FB7, 40'h879B59FA4C,    // voice 3: R53, R52, R51
        40'h12B08817A, 40'h6C7C47FB7, 40'h879B59FA4C,    // voice 2: R53, R52, R51
        40'h12B08817A, 40'h6C7C47FB7, 40'h879B59FA4C,    // voice 1: R53, R52, R51
        40'h12B08817A, 40'h6C7C47FB7, 40'h879B59FA4C   // voice 0: R53, R52, R51
    },
    // END GENERATED PARAMS
    parameter int QLOG2 = 3                 // event queue depth 2^QLOG2
) (
    input  logic        clk,
    input  logic        rst,                // power-on: MAME constructor + device_start + device_reset
    input  logic        ce,                 // chip clock enable (one clk per chip clock)
    input  logic        sreset,             // rising edge = MAME device_reset() (machine reset) without device_start
    input  logic        cs_n,               // write strobe = cs_n and wr_n both low; the write happens when it ends,
    input  logic        wr_n,               //   with a / din of the strobe's last clk
    input  logic  [3:0] a,
    input  logic  [7:0] din,
    output logic signed [13:0] g1_2,        // group 1 (voices 0-3) 2' / 4' / 8' / 16' outputs (MAME outputs 0-3)
    output logic signed [13:0] g1_4,
    output logic signed [13:0] g1_8,
    output logic signed [13:0] g1_16,
    output logic signed [13:0] g2_2,        // group 2 (voices 4-7) (MAME outputs 4-7)
    output logic signed [13:0] g2_4,
    output logic signed [13:0] g2_8,
    output logic signed [13:0] g2_16,
    output logic signed [13:0] solo8,       // voice 7 solo 8' / 16' (MAME outputs 8 / 9)
    output logic signed [13:0] solo16,
    output logic        noise,              // noise output (MAME output 10: 1.0 / 0.0)
    output logic        sample_ce,          // one clk when the outputs change (one sample per 16 ce)
    output logic        gate,               // GATE pin: control2 bit 5 ? voice 7 key bit : 0 (changes at the write)
    output logic        ovf                 // sticky: an event was dropped (queue full; contract violated)
);

localparam int CW  = $clog2(SR + 1);        // envelope counter width (0..SR)
localparam int XW  = NB + CW;               // division dividend width (x < 2^NB * SR)
localparam int PW  = 16 + KW + 5;           // envelope product width
localparam int VW  = 7 + 1 + 2 + 1 + 8 + 20 + 16 + CW;
localparam int QD  = 1 << QLOG2;
localparam logic [31:0]    SR32    = SR;
localparam logic [31:0]    SRSH32  = SR * (2 ** (NB - 1));    // SR << (NB - 1): first restoring-division step (XW <= 31)
localparam logic [31:0]    NSTEP32 = NSTEP;
localparam logic [31:0]    NBM132  = NB - 1;

// voice state RAM: {pitch, mode, sect, gf, tg_cnt, tg_count, eg, counter}
// sect: 0 attack, 1 decay, 2 release, 3 idle (MAME eg_sect -1)
localparam int B_CNT = 0;
localparam int B_EG  = CW;
localparam int B_TGT = CW + 16;
localparam int B_TGC = CW + 36;
localparam int B_GF  = CW + 44;
localparam int B_SEC = CW + 45;
localparam int B_MOD = CW + 47;
localparam int B_PIT = CW + 48;

// FSM states
localparam logic [3:0] S_INIT = 4'd0,  S_IDLE = 4'd1,  S_EV   = 4'd2,  S_SRES = 4'd3,
                       S_WCTL = 4'd4,  S_V0   = 4'd5,  S_V1   = 4'd6,  S_V2   = 4'd7,
                       S_DIV  = 4'd8,  S_VE   = 4'd9,  S_T0   = 4'd10, S_TL   = 4'd11,
                       S_TF   = 4'd12, S_TM   = 4'd13, S_END  = 4'd14;

// ---------------------------------------------------------------------------------------------------------------
// declarations
// ---------------------------------------------------------------------------------------------------------------
(* ramstyle = "MLAB, no_rw_check" *) logic [VW-1:0] vram [0:7];
(* ramstyle = "MLAB, no_rw_check" *) logic [14:0]   evq  [0:QD-1];
logic [VW-1:0]      vr;                     // voice entry read (asynchronous, address vaddr)
logic  [2:0]        vaddr;                  // read address
logic  [2:0]        vwa;                    // write address (registered with vwe / vwd)
logic               vwe;
logic [VW-1:0]      vwd;

logic [QLOG2:0]     q_wp, q_rp;
logic               q_full, q_empty;
logic [14:0]        q_out;
logic               strobe, strobe_d;
logic  [3:0]        a_l;
logic  [7:0]        d_l;
logic               sres_d;
logic               ev_w, ev_s;
logic  [3:0]        tick_cnt;
logic               tick;
logic               bus_ctl5, bus_gf7;

logic  [3:0]        st;
logic  [2:0]        v;                      // current voice
logic               e_sres, e_wr, e_tick;
logic  [3:0]        e_a;
logic  [7:0]        e_d;
logic  [1:0]        wc_i;                   // control write: voice in group
logic               wc_one;                 // S_WCTL: single pitch / key write (else: ARM loop over a group)

logic  [2:0]        ar_idx [0:1];
logic  [3:0]        dr_idx [0:1];
logic  [7:0]        ctl    [0:1];
logic               arm    [0:1];
logic [15:0]        noise_cnt;
logic [16:0]        noise_rng;
logic  [3:0]        noise_clk;              // MAME m_noise_clocks & 15 (only bits 3..0 are ever read)

// working copy of the current voice
logic  [6:0]        w_pit;
logic               w_mod;
logic  [1:0]        w_sec;
logic               w_gf;
logic  [7:0]        w_tgc;
logic signed [21:0] w_tgt;                  // TG_count (signed while the sample is worked out)
logic [15:0]        w_eg;
logic [CW-1:0]      w_cnt;
logic               w_act;                  // the envelope moves this sample (attack: eg < 32768; decay / release: eg > 0)
logic [15:0]        m_d;                    // envelope multiplier operands / product
logic [KW+4:0]      m_k;
/* verilator lint_off UNUSED */
logic [PW-1:0]      m_p;                    // only bits FSH+5 .. FSH+5+XW-1 are used (the rest is 0 / fraction)
/* verilator lint_on UNUSED */
logic [XW-1:0]      dv_rem;
logic [XW-1:0]      dv_sh;
logic [NB-1:0]      dv_q;
logic  [4:0]        dv_i;
logic               dv_on;                  // division taken this sample (counter went <= 0)

logic [15:0]        eg_n;                   // envelope after this sample
logic [CW-1:0]      cnt_n;
logic  [1:0]        sec_n;
logic [11:0]        egvol;
logic  [8:0]        rom_pc;
logic  [2:0]        rom_n;
logic [19:0]        tg_p;                   // TG_count_period
logic  [2:0]        n16, n8, n4, n2;
logic signed [21:0] acc16, acc8, acc4, acc2;
logic  [2:0]        tm_i;
logic signed [17:0] om_a;                   // output multiplier operands / product
logic [11:0]        om_b;
logic signed [30:0] om_p;
logic signed [13:0] s16 [0:1];
logic signed [13:0] s8  [0:1];
logic signed [13:0] s4  [0:1];
logic signed [13:0] s2  [0:1];
logic signed [13:0] so8, so16;
logic  [1:0]        tb1, tb2;               // output tag of the operands / of the product in om_p
logic               tv1, tv2;
logic [16:0]        eg_att;                 // attack: eg after this sample

logic [KW-1:0]      k_base;
logic  [2:0]        k_sh;
logic  [1:0]        k_res;
logic [PW-1:0]      p_full;
logic [XW-1:0]      q_val;
logic [XW:0]        q_minus_cnt;
logic [XW:0]        dv_sub;
logic [16:0]        eg_up;
logic [16:0]        eg_dn;
logic [17:0]        noise_sum;
logic [16:0]        rng_n;
logic signed [30:0] om_full;
logic signed [21:0] tl_t;
logic  [4:0]        kidx;
/* verilator lint_off UNUSED */
logic [31:0]        tg_pm;                  // pitch counter data x US; TG_count_period = tg_pm >> 1
logic signed [30:0] om_sh;                  // product >> 16 (only the low 14 bits are kept: |value| <= 1024)
logic signed [21:0] sh16, sh8;              // (out - 32768) >> 5 for the solo outputs
logic signed [21:0] d2, d4, d8, d16;        // out - 32768 (|value| <= 32768: 18 bits used)
/* verilator lint_on UNUSED */
logic  [7:0]        tgc1;                   // TG_cnt + 1

// ---------------------------------------------------------------------------------------------------------------
// pitch ROM (MAME MSM5232_ROM; verify/gen_tables.py writes and checks it)
// ---------------------------------------------------------------------------------------------------------------
always_comb begin
    rom_pc = 9'd0;
    rom_n  = 3'd0;
    case (w_pit)
    // BEGIN GENERATED ROM by verify/gen_tables.py
        7'h00: begin rom_pc = 9'd506; rom_n = 3'd7; end
        7'h01: begin rom_pc = 9'd478; rom_n = 3'd7; end
        7'h02: begin rom_pc = 9'd451; rom_n = 3'd7; end
        7'h03: begin rom_pc = 9'd426; rom_n = 3'd7; end
        7'h04: begin rom_pc = 9'd402; rom_n = 3'd7; end
        7'h05: begin rom_pc = 9'd379; rom_n = 3'd7; end
        7'h06: begin rom_pc = 9'd358; rom_n = 3'd7; end
        7'h07: begin rom_pc = 9'd338; rom_n = 3'd7; end
        7'h08: begin rom_pc = 9'd319; rom_n = 3'd7; end
        7'h09: begin rom_pc = 9'd301; rom_n = 3'd7; end
        7'h0A: begin rom_pc = 9'd284; rom_n = 3'd7; end
        7'h0B: begin rom_pc = 9'd268; rom_n = 3'd7; end
        7'h0C: begin rom_pc = 9'd253; rom_n = 3'd7; end
        7'h0D: begin rom_pc = 9'd478; rom_n = 3'd6; end
        7'h0E: begin rom_pc = 9'd451; rom_n = 3'd6; end
        7'h0F: begin rom_pc = 9'd426; rom_n = 3'd6; end
        7'h10: begin rom_pc = 9'd402; rom_n = 3'd6; end
        7'h11: begin rom_pc = 9'd379; rom_n = 3'd6; end
        7'h12: begin rom_pc = 9'd358; rom_n = 3'd6; end
        7'h13: begin rom_pc = 9'd338; rom_n = 3'd6; end
        7'h14: begin rom_pc = 9'd319; rom_n = 3'd6; end
        7'h15: begin rom_pc = 9'd301; rom_n = 3'd6; end
        7'h16: begin rom_pc = 9'd284; rom_n = 3'd6; end
        7'h17: begin rom_pc = 9'd268; rom_n = 3'd6; end
        7'h18: begin rom_pc = 9'd253; rom_n = 3'd6; end
        7'h19: begin rom_pc = 9'd478; rom_n = 3'd5; end
        7'h1A: begin rom_pc = 9'd451; rom_n = 3'd5; end
        7'h1B: begin rom_pc = 9'd426; rom_n = 3'd5; end
        7'h1C: begin rom_pc = 9'd402; rom_n = 3'd5; end
        7'h1D: begin rom_pc = 9'd379; rom_n = 3'd5; end
        7'h1E: begin rom_pc = 9'd358; rom_n = 3'd5; end
        7'h1F: begin rom_pc = 9'd338; rom_n = 3'd5; end
        7'h20: begin rom_pc = 9'd319; rom_n = 3'd5; end
        7'h21: begin rom_pc = 9'd301; rom_n = 3'd5; end
        7'h22: begin rom_pc = 9'd284; rom_n = 3'd5; end
        7'h23: begin rom_pc = 9'd268; rom_n = 3'd5; end
        7'h24: begin rom_pc = 9'd253; rom_n = 3'd5; end
        7'h25: begin rom_pc = 9'd478; rom_n = 3'd4; end
        7'h26: begin rom_pc = 9'd451; rom_n = 3'd4; end
        7'h27: begin rom_pc = 9'd426; rom_n = 3'd4; end
        7'h28: begin rom_pc = 9'd402; rom_n = 3'd4; end
        7'h29: begin rom_pc = 9'd379; rom_n = 3'd4; end
        7'h2A: begin rom_pc = 9'd358; rom_n = 3'd4; end
        7'h2B: begin rom_pc = 9'd338; rom_n = 3'd4; end
        7'h2C: begin rom_pc = 9'd319; rom_n = 3'd4; end
        7'h2D: begin rom_pc = 9'd301; rom_n = 3'd4; end
        7'h2E: begin rom_pc = 9'd284; rom_n = 3'd4; end
        7'h2F: begin rom_pc = 9'd268; rom_n = 3'd4; end
        7'h30: begin rom_pc = 9'd253; rom_n = 3'd4; end
        7'h31: begin rom_pc = 9'd478; rom_n = 3'd3; end
        7'h32: begin rom_pc = 9'd451; rom_n = 3'd3; end
        7'h33: begin rom_pc = 9'd426; rom_n = 3'd3; end
        7'h34: begin rom_pc = 9'd402; rom_n = 3'd3; end
        7'h35: begin rom_pc = 9'd379; rom_n = 3'd3; end
        7'h36: begin rom_pc = 9'd358; rom_n = 3'd3; end
        7'h37: begin rom_pc = 9'd338; rom_n = 3'd3; end
        7'h38: begin rom_pc = 9'd319; rom_n = 3'd3; end
        7'h39: begin rom_pc = 9'd301; rom_n = 3'd3; end
        7'h3A: begin rom_pc = 9'd284; rom_n = 3'd3; end
        7'h3B: begin rom_pc = 9'd268; rom_n = 3'd3; end
        7'h3C: begin rom_pc = 9'd253; rom_n = 3'd3; end
        7'h3D: begin rom_pc = 9'd478; rom_n = 3'd2; end
        7'h3E: begin rom_pc = 9'd451; rom_n = 3'd2; end
        7'h3F: begin rom_pc = 9'd426; rom_n = 3'd2; end
        7'h40: begin rom_pc = 9'd402; rom_n = 3'd2; end
        7'h41: begin rom_pc = 9'd379; rom_n = 3'd2; end
        7'h42: begin rom_pc = 9'd358; rom_n = 3'd2; end
        7'h43: begin rom_pc = 9'd338; rom_n = 3'd2; end
        7'h44: begin rom_pc = 9'd319; rom_n = 3'd2; end
        7'h45: begin rom_pc = 9'd301; rom_n = 3'd2; end
        7'h46: begin rom_pc = 9'd284; rom_n = 3'd2; end
        7'h47: begin rom_pc = 9'd268; rom_n = 3'd2; end
        7'h48: begin rom_pc = 9'd253; rom_n = 3'd2; end
        7'h49: begin rom_pc = 9'd478; rom_n = 3'd1; end
        7'h4A: begin rom_pc = 9'd451; rom_n = 3'd1; end
        7'h4B: begin rom_pc = 9'd426; rom_n = 3'd1; end
        7'h4C: begin rom_pc = 9'd402; rom_n = 3'd1; end
        7'h4D: begin rom_pc = 9'd379; rom_n = 3'd1; end
        7'h4E: begin rom_pc = 9'd358; rom_n = 3'd1; end
        7'h4F: begin rom_pc = 9'd338; rom_n = 3'd1; end
        7'h50: begin rom_pc = 9'd319; rom_n = 3'd1; end
        7'h51: begin rom_pc = 9'd301; rom_n = 3'd1; end
        7'h52: begin rom_pc = 9'd284; rom_n = 3'd1; end
        7'h53: begin rom_pc = 9'd268; rom_n = 3'd1; end
        7'h54: begin rom_pc = 9'd253; rom_n = 3'd1; end
        7'h55: begin rom_pc = 9'd253; rom_n = 3'd1; end
        7'h56: begin rom_pc = 9'd253; rom_n = 3'd1; end
        7'h57: begin rom_pc = 9'd13; rom_n = 3'd7; end
    // END GENERATED ROM
        default: begin rom_pc = 9'd0; rom_n = 3'd0; end
    endcase
end

// ---------------------------------------------------------------------------------------------------------------
// bus side: strobe end -> event; GATE at the pins (MAME's gate_update runs at the write)
// ---------------------------------------------------------------------------------------------------------------
assign strobe = !cs_n && !wr_n;
assign ev_w   = strobe_d && !strobe;
assign ev_s   = sreset && !sres_d;
assign tick   = ce && (tick_cnt == 4'd15);
assign gate   = bus_ctl5 & bus_gf7;

assign q_full  = (q_wp[QLOG2] != q_rp[QLOG2]) && (q_wp[QLOG2-1:0] == q_rp[QLOG2-1:0]);
assign q_empty = (q_wp == q_rp);
assign q_out   = evq[q_rp[QLOG2-1:0]];

always_ff @(posedge clk) begin
    if (rst) begin
        strobe_d <= 1'b0;
        sres_d   <= 1'b0;
        a_l      <= 4'd0;
        d_l      <= 8'd0;
        tick_cnt <= 4'd0;
        q_wp     <= '0;
        ovf      <= 1'b0;
        bus_ctl5 <= 1'b0;
        bus_gf7  <= 1'b0;
    end else begin
        strobe_d <= strobe;
        sres_d   <= sreset;
        if (strobe) begin
            a_l <= a;
            d_l <= din;
        end
        if (ce) tick_cnt <= tick_cnt + 4'd1;
        if (ev_s) begin
            bus_ctl5 <= 1'b0;
            bus_gf7  <= 1'b0;
        end
        if (ev_w && a_l == 4'd7)  bus_gf7  <= d_l[7];
        if (ev_w && a_l == 4'd13) bus_ctl5 <= d_l[5];
        if (ev_w || ev_s || tick) begin
            if (q_full) ovf <= 1'b1;
            else begin
                evq[q_wp[QLOG2-1:0]] <= {ev_s, ev_w, tick, a_l, d_l};
                q_wp <= q_wp + 1'b1;
            end
        end
    end
end

// ---------------------------------------------------------------------------------------------------------------
// voice RAM
// ---------------------------------------------------------------------------------------------------------------
assign vr = vram[vaddr];

always_ff @(posedge clk) begin
    if (vwe) vram[vwa] <= vwd;
end

// ---------------------------------------------------------------------------------------------------------------
// envelope arithmetic
// ---------------------------------------------------------------------------------------------------------------
assign kidx = {1'b0, v, 1'b0} + {2'b00, v} + {3'b000, k_res};    // v * 3 + resistor

always_comb begin
    // rate selection: (resistor, duty shift) from the section and the group's rate index
    k_res = 2'd0;
    k_sh  = 3'd0;
    case (w_sec)
        2'd0: begin
            k_res = 2'd0;
            k_sh  = ar_idx[v[2]][2] ? {ar_idx[v[2]][2], 1'b0, ar_idx[v[2]][0]} : ar_idx[v[2]];
        end
        2'd1: begin
            k_res = dr_idx[v[2]][3] ? 2'd2 : 2'd1;
            k_sh  = dr_idx[v[2]][2] ? {dr_idx[v[2]][2], 1'b0, dr_idx[v[2]][0]} : dr_idx[v[2]][2:0];
        end
        default: begin
            k_res = 2'd1;
            k_sh  = 3'd0;
        end
    endcase
    k_base = KTAB[kidx * KW +: KW];
end

assign p_full      = m_d * m_k;
assign q_val       = m_p[FSH+5 +: XW];
assign q_minus_cnt = {1'b0, q_val} - {{(XW+1-CW){1'b0}}, w_cnt};
assign dv_sub      = {1'b0, dv_rem} - {1'b0, dv_sh};
assign eg_up       = {1'b0, w_eg} + {{(17-NB){1'b0}}, dv_q} + 17'd1;
assign eg_dn       = {1'b0, w_eg} - {{(17-NB){1'b0}}, dv_q} - 17'd1;
assign egvol       = eg_n[15:4];

// ---------------------------------------------------------------------------------------------------------------
// tone generator arithmetic
// ---------------------------------------------------------------------------------------------------------------
always_comb begin
    tg_p = tg_pm[20:1];
    n16  = rom_n;
    n8   = (n16 != 3'd0) ? n16 - 3'd1 : 3'd0;
    n4   = (n8  != 3'd0) ? n8  - 3'd1 : 3'd0;
    n2   = (n4  != 3'd0) ? n4  - 3'd1 : 3'd0;
end

assign tg_pm    = rom_pc * US;
assign tl_t     = w_tgt + $signed({2'b00, tg_p});
assign tgc1     = w_tgc + 8'd1;
assign om_full  = om_a * $signed({1'b0, om_b});
assign noise_sum = {2'b00, noise_cnt} + NSTEP32[17:0];
assign rng_n    = (noise_rng >> 1) ^ (noise_rng[0] ? 17'h12000 : 17'h00000);   // MAME: if (rng & 1) rng ^= 0x24000; rng >>= 1
assign eg_att   = dv_on ? ((eg_up > 17'd32768) ? 17'd32768 : eg_up) : {1'b0, w_eg};
assign d2       = acc2  - 22'sd32768;
assign d4       = acc4  - 22'sd32768;
assign d8       = acc8  - 22'sd32768;
assign d16      = acc16 - 22'sd32768;
assign sh16     = d16 >>> 5;
assign sh8      = d8 >>> 5;
assign om_sh    = om_p >>> 16;

// ---------------------------------------------------------------------------------------------------------------
// engine
// ---------------------------------------------------------------------------------------------------------------
always_ff @(posedge clk) begin
    vwe <= 1'b0;
    sample_ce <= 1'b0;
    if (rst) begin
        st        <= S_INIT;
        v         <= 3'd0;
        vaddr     <= 3'd0;
        q_rp      <= '0;
        e_sres    <= 1'b0;
        e_wr      <= 1'b0;
        e_tick    <= 1'b0;
        e_a       <= 4'd0;
        e_d       <= 8'd0;
        ar_idx[0] <= 3'd0;
        ar_idx[1] <= 3'd0;
        dr_idx[0] <= 4'd0;
        dr_idx[1] <= 4'd0;
        ctl[0]    <= 8'd0;
        ctl[1]    <= 8'd0;
        arm[0]    <= 1'b0;
        arm[1]    <= 1'b0;
        noise_cnt <= 16'd0;
        noise_rng <= 17'd1;
        noise_clk <= 4'd0;
        g1_2 <= '0; g1_4 <= '0; g1_8 <= '0; g1_16 <= '0;
        g2_2 <= '0; g2_4 <= '0; g2_8 <= '0; g2_16 <= '0;
        solo8 <= '0; solo16 <= '0; noise <= 1'b0;
    end else begin
        case (st)
        S_INIT: begin
            // power-on voice state after device_start + device_reset: pitch 0, tone, release (the first sample
            // finds eg = 0 and goes idle), GF 0, counters 0
            vwa   <= v;
            vwe   <= 1'b1;
            vwd   <= {7'd0, 1'b0, 2'd2, 1'b0, 8'd0, 20'd0, 16'd0, {CW{1'b0}}};
            v     <= v + 3'd1;
            if (v == 3'd7) st <= S_IDLE;
        end

        S_IDLE: begin
            if (!q_empty) begin
                {e_sres, e_wr, e_tick, e_a, e_d} <= q_out;
                q_rp <= q_rp + 1'b1;
                st   <= S_EV;
                v    <= 3'd0;
                vaddr <= 3'd0;
            end
        end

        S_EV: begin
            if (e_sres) begin
                // device_reset: write(i, 0x80), write(i, 0x00) for every voice, noise and controls cleared
                e_sres    <= 1'b0;
                noise_cnt <= 16'd0;
                noise_rng <= 17'd1;
                noise_clk <= 4'd0;
                ctl[0]    <= 8'd0;
                ctl[1]    <= 8'd0;
                v         <= 3'd0;
                vaddr     <= 3'd0;
                st        <= S_SRES;
            end else if (e_wr) begin
                e_wr <= 1'b0;
                if (e_a[3] == 1'b0) begin
                    // pitch / key: read-modify-write of voice e_a (asynchronous read at vaddr)
                    vaddr  <= e_a[2:0];
                    v      <= e_a[2:0];
                    wc_one <= 1'b1;
                    st     <= S_WCTL;
                end else begin
                    case (e_a[2:0])
                        3'd0: ar_idx[0] <= e_d[2:0];
                        3'd1: ar_idx[1] <= e_d[2:0];
                        3'd2: dr_idx[0] <= e_d[3:0];
                        3'd3: dr_idx[1] <= e_d[3:0];
                        3'd4, 3'd5: begin
                            ctl[e_a[0]] <= e_d;
                            arm[e_a[0]] <= e_d[4];
                            // ARM set: voices of the group in decay go back to attack (4 read-modify-writes)
                            v      <= {e_a[0], 2'd0};
                            vaddr  <= {e_a[0], 2'd0};
                            wc_i   <= 2'd0;
                            wc_one <= 1'b0;
                            if (e_d[4]) st <= S_WCTL;
                        end
                        default: ;          // 0x0E / 0x0F: MAME ignores them
                    endcase
                end
            end else if (e_tick) begin
                e_tick <= 1'b0;
                v      <= 3'd0;
                vaddr  <= 3'd0;
                s16[0] <= '0; s8[0] <= '0; s4[0] <= '0; s2[0] <= '0;
                s16[1] <= '0; s8[1] <= '0; s4[1] <= '0; s2[1] <= '0;
                so8    <= '0; so16 <= '0;
                st     <= S_V0;
            end else begin
                st <= S_IDLE;
            end
        end

        S_SRES: begin
            vwa <= vaddr;
            vwe <= 1'b1;
            vwd <= vr;
            vwd[B_PIT +: 7] <= 7'd0;
            vwd[B_MOD]      <= 1'b0;
            vwd[B_GF]       <= 1'b0;
            vwd[B_SEC +: 2] <= arm[v[2]] ? 2'd1 : 2'd2;
            v     <= v + 3'd1;
            if (v == 3'd7) st <= S_EV;
            else vaddr <= v + 3'd1;
        end

        S_WCTL: begin
            vwa <= vaddr;
            vwe <= 1'b1;
            vwd <= vr;
            if (wc_one) begin
                // pitch register write (MAME write(0..7))
                vwd[B_GF] <= e_d[7];
                if (e_d[7]) begin
                    vwd[B_SEC +: 2] <= 2'd0;                // key on
                    if (e_d >= 8'hD8) vwd[B_MOD] <= 1'b1;    // noise mode, pitch kept
                    else begin
                        vwd[B_MOD]      <= 1'b0;
                        vwd[B_PIT +: 7] <= e_d[6:0];
                    end
                end else begin
                    vwd[B_SEC +: 2] <= arm[v[2]] ? 2'd1 : 2'd2;   // key off: decay (ARM) or release
                end
                st <= S_EV;
            end else begin
                // control write with ARM set: decay -> attack for the 4 voices of the group
                if (vr[B_SEC +: 2] == 2'd1) vwd[B_SEC +: 2] <= 2'd0;
                wc_i  <= wc_i + 2'd1;
                v     <= v + 3'd1;
                vaddr <= v + 3'd1;
                if (wc_i == 2'd3) st <= S_EV;
            end
        end

        // ---- one voice: envelope ----
        S_V0: begin
            w_pit <= vr[B_PIT +: 7];
            w_mod <= vr[B_MOD];
            w_sec <= vr[B_SEC +: 2];
            w_gf  <= vr[B_GF];
            w_tgc <= vr[B_TGC +: 8];
            w_tgt <= $signed({2'b00, vr[B_TGT +: 20]});
            w_eg  <= vr[B_EG +: 16];
            w_cnt <= vr[B_CNT +: CW];
            st    <= S_V1;
        end

        S_V1: begin
            w_act <= (w_sec == 2'd0) ? (w_eg != 16'd32768) : (w_sec != 2'd3) && (w_eg != 16'd0);
            m_d   <= (w_sec == 2'd0) ? 16'd32768 - w_eg : w_eg;
            m_k   <= {k_base, 5'd0} >> k_sh;
            st    <= S_V2;
        end

        S_V2: begin
            m_p <= p_full;
            st  <= S_DIV;
            dv_on <= 1'b0;
            dv_i  <= 5'd31;                 // marks "product not consumed yet"
        end

        S_DIV: begin
            if (dv_i == 5'd31) begin
                // counter -= Q; counter <= 0 -> n = floor(-counter / SR) + 1
                if (w_act && !q_minus_cnt[XW]) begin
                    dv_on  <= 1'b1;
                    dv_rem <= q_minus_cnt[XW-1:0];
                    dv_sh  <= SRSH32[XW-1:0];
                    dv_q   <= '0;
                    dv_i   <= NBM132[4:0];
                end else begin
                    if (w_act) w_cnt <= w_cnt - q_val[CW-1:0];
                    st <= S_VE;
                end
            end else begin
                if (!dv_sub[XW]) dv_rem <= dv_sub[XW-1:0];
                dv_q  <= {dv_q[NB-2:0], !dv_sub[XW]};
                dv_sh <= dv_sh >> 1;
                if (dv_i == 5'd0) st <= S_VE;
                else dv_i <= dv_i - 5'd1;
            end
        end

        S_VE: begin
            // eg_n / cnt_n / sec_n (MAME EG_voices_advance for this voice)
            eg_n  <= w_eg;
            cnt_n <= w_cnt;
            sec_n <= w_sec;
            if (dv_on) cnt_n <= SR32[CW-1:0] - dv_rem[CW-1:0];
            case (w_sec)
                2'd0: begin
                    eg_n <= eg_att[15:0];
                    if (!arm[v[2]] && eg_att >= 17'd26214) sec_n <= 2'd1;   // ARM 0: decay from 80 % (VT)
                end
                2'd1, 2'd2: begin
                    if (!w_act) sec_n <= 2'd3;
                    else if (dv_on) eg_n <= eg_dn[16] ? 16'd0 : eg_dn[15:0];
                end
                default: ;
            endcase
            st <= S_T0;
        end

        // ---- one voice: tone generator ----
        S_T0: begin
            if (w_mod) begin
                acc16 <= noise_clk[3] ? 22'sd65536 : 22'sd0;
                acc8  <= noise_clk[2] ? 22'sd65536 : 22'sd0;
                acc4  <= noise_clk[1] ? 22'sd65536 : 22'sd0;
                acc2  <= noise_clk[0] ? 22'sd65536 : 22'sd0;
                st    <= S_TF;
            end else begin
                acc16 <= w_tgc[n16] ? w_tgt : 22'sd0;
                acc8  <= w_tgc[n8]  ? w_tgt : 22'sd0;
                acc4  <= w_tgc[n4]  ? w_tgt : 22'sd0;
                acc2  <= w_tgc[n2]  ? w_tgt : 22'sd0;
                w_tgt <= w_tgt - 22'sd65536;
                st    <= S_TL;
            end
        end

        S_TL: begin
            if (w_tgt <= 22'sd0) begin
                w_tgt <= tl_t;
                w_tgc <= w_tgc + 8'd1;
                if (tgc1[n16]) acc16 <= acc16 + $signed({2'b00, tg_p});
                if (tgc1[n8])  acc8  <= acc8  + $signed({2'b00, tg_p});
                if (tgc1[n4])  acc4  <= acc4  + $signed({2'b00, tg_p});
                if (tgc1[n2])  acc2  <= acc2  + $signed({2'b00, tg_p});
            end else begin
                if (w_tgc[n16]) acc16 <= acc16 - w_tgt;
                if (w_tgc[n8])  acc8  <= acc8  - w_tgt;
                if (w_tgc[n4])  acc4  <= acc4  - w_tgt;
                if (w_tgc[n2])  acc2  <= acc2  - w_tgt;
                st <= S_TF;
            end
        end

        S_TF: begin
            // write the voice back
            vwa   <= v;
            vwe   <= 1'b1;
            vwd   <= {w_pit, w_mod, sec_n, w_gf, w_tgc, w_tgt[19:0], eg_n, cnt_n};
            tm_i  <= 3'd0;
            tv1   <= 1'b0;
            tv2   <= 1'b0;
            st    <= S_TM;
        end

        S_TM: begin
            // (out - 32768) * egvol >> 16 for 2', 4', 8', 16': operands (tm_i 0-3), product, accumulate
            tm_i <= tm_i + 3'd1;
            tv1  <= (tm_i < 3'd4);
            tb1  <= tm_i[1:0];
            tv2  <= tv1;
            tb2  <= tb1;
            case (tm_i[1:0])
                2'd0: om_a <= d2[17:0];
                2'd1: om_a <= d4[17:0];
                2'd2: om_a <= d8[17:0];
                default: om_a <= d16[17:0];
            endcase
            om_b <= egvol;
            om_p <= om_full;
            if (tv2) begin
                case (tb2)
                    2'd0: s2[v[2]]  <= s2[v[2]]  + om_sh[13:0];
                    2'd1: s4[v[2]]  <= s4[v[2]]  + om_sh[13:0];
                    2'd2: s8[v[2]]  <= s8[v[2]]  + om_sh[13:0];
                    default: s16[v[2]] <= s16[v[2]] + om_sh[13:0];
                endcase
            end
            if (tm_i == 3'd5) begin
                if (v == 3'd7) begin
                    // solo outputs of voice 7: ((out - 32768) << 11) >> 16
                    so16 <= sh16[13:0];
                    so8  <= sh8[13:0];
                    st   <= S_END;
                end else begin
                    v     <= v + 3'd1;
                    vaddr <= v + 3'd1;
                    st    <= S_V0;
                end
            end
        end

        S_END: begin
            g1_2  <= ctl[0][3] ? s2[0]  : 14'sd0;
            g1_4  <= ctl[0][2] ? s4[0]  : 14'sd0;
            g1_8  <= ctl[0][1] ? s8[0]  : 14'sd0;
            g1_16 <= ctl[0][0] ? s16[0] : 14'sd0;
            g2_2  <= ctl[1][3] ? s2[1]  : 14'sd0;
            g2_4  <= ctl[1][2] ? s4[1]  : 14'sd0;
            g2_8  <= ctl[1][1] ? s8[1]  : 14'sd0;
            g2_16 <= ctl[1][0] ? s16[1] : 14'sd0;
            solo8  <= so8;
            solo16 <= so16;
            // noise generator (at most one LFSR step per sample: NSTEP < 65536)
            noise_cnt <= noise_sum[15:0];
            if (noise_sum[17:16] != 2'd0) begin
                noise_rng <= rng_n;
                if (rng_n[16] != noise_rng[16]) noise_clk <= noise_clk + 4'd1;
                noise <= rng_n[16];
            end else begin
                noise <= noise_rng[16];
            end
            sample_ce <= 1'b1;
            st <= S_EV;
        end

        default: st <= S_IDLE;
        endcase
    end
end

endmodule
