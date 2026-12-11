// Copyright (C) 2026 Rodimus
// ym2203sv: Yamaha YM2203 (OPN): 3 FM channels x 4 operators, 8 algorithms, SSG-EG, the channel 3 per-operator
// frequency mode, CSM, timers A / B with IRQ and status register, busy flag, prescaler (address writes 2D / 2E / 2F),
// and the SSG (3 tones, noise, envelope, I/O ports A / B) as ymfm models it, with MAME's output resampling.
// Based on MAME ymopn.cpp / .h, ymfm_mame.h, and ymfm (ymfm_opn.cpp / .h, ymfm_fm.ipp / .h, ymfm_ssg.cpp / .h,
// ymfm.h) (Aaron Giles, BSD-3-Clause). The bus side, event queue and FM sequencer follow ym2151sv (ours).
//
// MAME's ym2203_device runs ymfm at OPN_FIDELITY_MED (ymfm_mame.h SSG_FIDELITY): one output sample per 12 chip
// clocks (ce), four outputs: SSG A / B / C and FM. FM is computed on every 6th / 3rd / 2nd output sample (prescale
// 6 / 3 / 2) and held in between; the SSG is clocked 3 times per 4 / 3 per 2 / 3 per 1 output samples and averaged
// (ymfm ssg_resampler 4:3 / 2:3 / 1:3). Data writes, /IC, timer A expiries with CSM and output ticks go through one
// queue in arrival order; one sequencer computes the FM sample (12 operators, one shared datapath) and the SSG step
// of each tick. The bus side (address latch, prescaler, busy flag, timers, status, IRQ, SSG register read-back, I/O
// port pins) runs at the pins, in real time.

module ym2203sv #(
    parameter int QLOG2 = 4                     // event queue depth = 2 ** QLOG2
) (
    input  logic               clk,
    input  logic               rst,             // power-on reset (synchronous, high)
    input  logic               ce,              // chip clock enable (master clock), one pulse per chip clock
    input  logic               ic_n,            // /IC: a falling edge = MAME device_reset(); tie 1 if unused
    input  logic               cs_n,            // /CS
    input  logic               we_n,            // /WR
    input  logic               rd_n,            // /RD (no side effects: dout is live)
    input  logic               a0,              // A0: 0 = address (write) / status (read), 1 = data
    input  logic         [7:0] din,             // D7-D0 in
    output logic         [7:0] dout,            // D7-D0 out
    output logic               irq_n,           // /IRQ
    input  logic         [7:0] ioa_in,          // port A pins (read while register 7 bit 6 = 0)
    input  logic         [7:0] iob_in,          // port B pins (read while register 7 bit 7 = 0)
    output logic         [7:0] ioa_out,         // register 14 (port A output value)
    output logic         [7:0] iob_out,         // register 15
    output logic               ioa_oe,          // register 7 bit 6: port A is an output
    output logic               iob_oe,          // register 7 bit 7
    output logic               ioa_wr,          // one clk after a write to register 14 while port A is an output
    output logic               iob_wr,          //   (MAME's port write callback); ioa_out holds the value
    output logic signed [15:0] fm,              // FM output (MAME stream output 3, full scale 32768)
    output logic               fm_ce,           // one clk when fm changes (one per FM sample)
    output logic        [13:0] ssg_a,           // SSG outputs (MAME stream outputs 0 / 1 / 2, 0..16382)
    output logic        [13:0] ssg_b,
    output logic        [13:0] ssg_c,
    output logic               sample_ce,       // one clk when ssg_a / b / c change (one per output sample)
    output logic               ovf              // sticky: a bus event was lost (queue full)
);

// ---------------------------------------------------------------------------------------------------------------
// constants, functions
// ---------------------------------------------------------------------------------------------------------------
localparam int QN = 1 << QLOG2;
localparam logic [QLOG2:0] QFULL = {1'b1, {QLOG2{1'b0}}};

localparam logic [4:0] S_IDLE = 5'd0;
localparam logic [4:0] S_G1   = 5'd1;
localparam logic [4:0] S_G2   = 5'd2;
localparam logic [4:0] S_A    = 5'd3;
localparam logic [4:0] S_B    = 5'd4;
localparam logic [4:0] S_C    = 5'd5;
localparam logic [4:0] S_D    = 5'd6;
localparam logic [4:0] S_D2   = 5'd7;
localparam logic [4:0] S_E    = 5'd8;
localparam logic [4:0] S_FIN  = 5'd9;
localparam logic [4:0] S_CLR  = 5'd10;          // RAM clear sweep (rst, /IC): 16 clk
localparam logic [4:0] S_S0   = 5'd11;          // SSG step: plan, initial sums
localparam logic [4:0] S_SR   = 5'd12;          // SSG clock(): register reads, counters
localparam logic [4:0] S_SO   = 5'd13;          // SSG output(): register reads, amplitudes, sums
localparam logic [4:0] S_SD   = 5'd14;          // SSG / 3 and outputs

localparam logic [1:0] EG_RL = 2'd3;

// algorithm connections (ymfm s_algorithm_ops): {op1 / op2 / op3 in sum, op4 input (3), op3 input (3), op2 input}
function automatic [9:0] alg_ops(input [2:0] a);
    case (a)
        3'd0:    alg_ops = {3'b000, 3'd3, 3'd2, 1'b1};
        3'd1:    alg_ops = {3'b000, 3'd3, 3'd5, 1'b0};
        3'd2:    alg_ops = {3'b000, 3'd6, 3'd2, 1'b0};
        3'd3:    alg_ops = {3'b000, 3'd7, 3'd0, 1'b1};
        3'd4:    alg_ops = {3'b010, 3'd3, 3'd0, 1'b1};
        3'd5:    alg_ops = {3'b110, 3'd1, 3'd1, 1'b1};
        3'd6:    alg_ops = {3'b110, 3'd0, 3'd0, 1'b1};
        default: alg_ops = {3'b111, 3'd0, 3'd0, 1'b0};
    endcase
endfunction

// timer units x 12 operators x prescale (6 / 3 / 2) in chip clocks
function automatic [18:0] tmul(input [12:0] n, input [1:0] p);
    case (p)
        2'd0:    tmul = {n, 6'd0} + {3'd0, n, 3'd0};
        2'd1:    tmul = {1'b0, n, 5'd0} + {4'd0, n, 2'd0};
        default: tmul = {2'b00, n, 4'd0} + {3'd0, n, 3'd0};
    endcase
endfunction

// value x 0..3
function automatic [15:0] mul3(input [13:0] v, input [1:0] m);
    mul3 = (m[1] ? {1'b0, v, 1'b0} : 16'd0) + (m[0] ? {2'b00, v} : 16'd0);
endfunction

// SSG amplitude table (ymfm ssg_engine::output s_amplitudes)
function automatic [13:0] ssg_amp(input [4:0] v);
    case (v)
        5'd0:  ssg_amp = 14'd0;     5'd1:  ssg_amp = 14'd32;    5'd2:  ssg_amp = 14'd78;    5'd3:  ssg_amp = 14'd141;
        5'd4:  ssg_amp = 14'd178;   5'd5:  ssg_amp = 14'd222;   5'd6:  ssg_amp = 14'd262;   5'd7:  ssg_amp = 14'd306;
        5'd8:  ssg_amp = 14'd369;   5'd9:  ssg_amp = 14'd441;   5'd10: ssg_amp = 14'd509;   5'd11: ssg_amp = 14'd585;
        5'd12: ssg_amp = 14'd701;   5'd13: ssg_amp = 14'd836;   5'd14: ssg_amp = 14'd965;   5'd15: ssg_amp = 14'd1112;
        5'd16: ssg_amp = 14'd1334;  5'd17: ssg_amp = 14'd1595;  5'd18: ssg_amp = 14'd1853;  5'd19: ssg_amp = 14'd2146;
        5'd20: ssg_amp = 14'd2576;  5'd21: ssg_amp = 14'd3081;  5'd22: ssg_amp = 14'd3576;  5'd23: ssg_amp = 14'd4135;
        5'd24: ssg_amp = 14'd5000;  5'd25: ssg_amp = 14'd6006;  5'd26: ssg_amp = 14'd7023;  5'd27: ssg_amp = 14'd8155;
        5'd28: ssg_amp = 14'd9963;  5'd29: ssg_amp = 14'd11976; 5'd30: ssg_amp = 14'd14132; default: ssg_amp = 14'd16382;
    endcase
endfunction

// ---------------------------------------------------------------------------------------------------------------
// bus capture: a write happens when the /CS + /WR strobe ends, with A0 / D from its last clk
// ---------------------------------------------------------------------------------------------------------------
logic       stb, stb_q, a0_h, ic_q;
logic [7:0] d_h;
logic       ev_wr, ev_aw, ev_dw, ev_rs, ev_tk, ev_cx, push, pop, qacc;
logic [3:0] cecnt;                               // chip clocks in the output sample (0..11)
logic [3:0] sidx;                                // output samples so far mod 12 (MAME resampler m_sampindex)
logic [7:0] addr;                                // address latch (MAME m_address)
logic [1:0] psc, psc_w;                          // prescale: 0 = 6, 1 = 3, 2 = 2 (after this clk's address write)
logic       tk_fm;                               // this output tick computes an FM sample
(* ramstyle = "MLAB, no_rw_check" *) logic [24:0] qmem [0:QN-1];
logic [QLOG2-1:0] qw, qr;
logic [QLOG2:0]   qcnt;
logic [24:0] qhead;
logic [4:0]  st;
logic        rs_swept;
logic [7:0]  bcnt;                               // busy: chip clocks left

assign stb   = ~cs_n & ~we_n;
assign ev_wr = stb_q & ~stb;
assign ev_aw = ev_wr & ~a0_h;
assign ev_dw = ev_wr & a0_h;
assign ev_rs = ic_q & ~ic_n;
assign ev_tk = ce & (cecnt == 4'd11);
assign push  = ev_rs | ev_dw | ev_tk | ev_cx;
assign pop   = (st == S_IDLE) && (qcnt != 0) && !(qhead[24] && !rs_swept);
assign qacc  = push && ((qcnt != QFULL) || pop);
assign qhead = qmem[qr];

always_comb begin
    psc_w = psc;
    if (ev_aw) begin
        if (d_h == 8'h2d)
            psc_w = 2'd0;
        else if (d_h == 8'h2e && psc == 2'd0)
            psc_w = 2'd1;
        else if (d_h == 8'h2f)
            psc_w = 2'd2;
    end
    case (psc_w)
        2'd0:    tk_fm = (sidx == 4'd0) || (sidx == 4'd6);
        2'd1:    tk_fm = (sidx == 4'd0) || (sidx == 4'd3) || (sidx == 4'd6) || (sidx == 4'd9);
        default: tk_fm = ~sidx[0];
    endcase
end

always_ff @(posedge clk) begin
    if (rst) begin
        stb_q <= 1'b0;
        ic_q  <= 1'b1;
        a0_h  <= 1'b0;
        d_h   <= 8'd0;
        cecnt <= 4'd0;
        sidx  <= 4'd0;
        addr  <= 8'd0;
        psc   <= 2'd0;
        qw    <= '0;
        qr    <= '0;
        qcnt  <= '0;
        ovf   <= 1'b0;
        bcnt  <= 8'd0;
    end else begin
        stb_q <= stb;
        ic_q  <= ic_n;
        if (stb) begin
            a0_h <= a0;
            d_h  <= din;
        end
        if (ev_aw)
            addr <= d_h;
        psc <= psc_w;
        // busy for 32 x prescale chip clocks from the data write
        if (ev_dw)
            bcnt <= (psc == 2'd0) ? (ce ? 8'd191 : 8'd192) : (psc == 2'd1) ? (ce ? 8'd95 : 8'd96) : (ce ? 8'd63 : 8'd64);
        else if (ce && bcnt != 8'd0)
            bcnt <= bcnt - 8'd1;
        if (ce)
            cecnt <= (cecnt == 4'd11) ? 4'd0 : cecnt + 4'd1;
        if (ev_tk)
            sidx <= (sidx == 4'd11) ? 4'd0 : sidx + 4'd1;
        if (qacc) begin
            qmem[qw] <= {ev_rs, ev_dw, ev_tk, ev_cx, tk_fm, psc_w, sidx[1:0], addr, d_h};
            qw <= qw + 1'b1;
        end else if (push)
            ovf <= 1'b1;
        if (pop)
            qr <= qr + 1'b1;
        if (qacc && !pop)
            qcnt <= qcnt + 1'b1;
        else if (!qacc && pop)
            qcnt <= qcnt - 1'b1;
    end
end

// ---------------------------------------------------------------------------------------------------------------
// SSG registers at the pins: read-back copy (reads are live), register 7 / 14 / 15 for the port pins
// ---------------------------------------------------------------------------------------------------------------
(* ramstyle = "MLAB, no_rw_check" *) logic [7:0] rbm [0:15];
logic [15:0] rbv;                                // entry written since the last reset (else it reads 0)
logic [7:0]  r7p, r14p, r15p;
logic        ssg_dw;
logic [7:0]  rbq, sread;
logic [1:0]  w7;                                 // register 7 bits 7:6 after this clk's reset

assign ssg_dw = ev_dw && (addr[7:4] == 4'd0);
assign w7     = ev_rs ? 2'd0 : r7p[7:6];

always_ff @(posedge clk) begin
    if (ssg_dw)
        rbm[addr[3:0]] <= d_h;
end

always_ff @(posedge clk) begin
    ioa_wr <= 1'b0;
    iob_wr <= 1'b0;
    if (rst) begin
        rbv  <= 16'd0;
        r7p  <= 8'd0;
        r14p <= 8'd0;
        r15p <= 8'd0;
    end else begin
        if (ev_rs) begin
            rbv  <= 16'd0;
            r7p  <= 8'd0;
            r14p <= 8'd0;
            r15p <= 8'd0;
        end
        if (ssg_dw) begin
            rbv[addr[3:0]] <= 1'b1;
            if (addr[3:0] == 4'd7)
                r7p <= d_h;
            if (addr[3:0] == 4'd14) begin
                r14p   <= d_h;
                ioa_wr <= w7[0];
            end
            if (addr[3:0] == 4'd15) begin
                r15p   <= d_h;
                iob_wr <= w7[1];
            end
        end
    end
end

assign ioa_out = r14p;
assign iob_out = r15p;
assign ioa_oe  = r7p[6];
assign iob_oe  = r7p[7];

always_comb begin
    rbq = rbv[addr[3:0]] ? rbm[addr[3:0]] : 8'd0;
    if (addr == 8'h0e && !r7p[6])
        sread = ioa_in;
    else if (addr == 8'h0f && !r7p[7])
        sread = iob_in;
    else
        sread = rbq;
end

// ---------------------------------------------------------------------------------------------------------------
// timers, status, IRQ (bus side, real time). Order inside one clk: /IC, the write, then the chip clock of that clk.
// ---------------------------------------------------------------------------------------------------------------
logic [7:0]  r24, r26, r27;                      // timer A high bits, timer B, mode
logic [1:0]  r25;                                // timer A low bits
logic        fa, fb, ra, rb;
logic [16:0] ca;                                 // timer A: chip clocks left
logic [18:0] cb;                                 // timer B: chip clocks left
logic [3:0]  tclk;                               // FM samples so far, low 4 bits (MAME m_total_clocks & 15)
logic [7:0]  n_r24, n_r26, n_r27;
logic [1:0]  n_r25;
logic        n_fa, n_fb, n_ra, n_rb;
logic [16:0] n_ca;
logic [18:0] n_cb;
logic [7:0]  w24, w26;
logic [1:0]  w25;
logic [10:0] ta_u;                               // 1024 - timer A value
logic [12:0] tb_u, tb_ud;                        // 16 * (256 - timer B value), minus the x16 phase
logic [18:0] ta_c, tb_c, tb_cd;
logic        busy;

always_comb begin
    w24 = ev_rs ? 8'd0 : r24;
    w25 = ev_rs ? 2'd0 : r25;
    w26 = ev_rs ? 8'd0 : r26;
    if (ev_dw && addr == 8'h24)
        w24 = d_h;
    if (ev_dw && addr == 8'h25)
        w25 = d_h[1:0];
    if (ev_dw && addr == 8'h26)
        w26 = d_h;
    ta_u  = 11'd1024 - {1'b0, w24, w25};
    tb_u  = {w26 == 8'd0, ~w26 + 8'd1, 4'd0};
    tb_ud = tb_u - {9'd0, tclk};
    ta_c  = tmul({2'b00, ta_u}, psc_w);
    tb_c  = tmul(tb_u, psc_w);
    tb_cd = tmul(tb_ud, psc_w);
end

always_comb begin
    n_r24 = w24;
    n_r25 = w25;
    n_r26 = w26;
    n_r27 = r27;
    n_fa  = fa;
    n_fb  = fb;
    n_ra  = ra;
    n_rb  = rb;
    n_ca  = ca;
    n_cb  = cb;
    ev_cx = 1'b0;
    if (ev_rs) begin                             // reset: status 0, registers 0, mode write 0 (timers off)
        n_r27 = 8'd0;
        n_fa  = 1'b0;
        n_fb  = 1'b0;
        n_ra  = 1'b0;
        n_rb  = 1'b0;
    end
    if (ev_dw && addr == 8'h27) begin            // engine_mode_write
        n_r27 = d_h;
        if (d_h[5])
            n_fb = 1'b0;
        if (d_h[4])
            n_fa = 1'b0;
        if (!d_h[1])
            n_rb = 1'b0;
        else if (!n_rb) begin
            n_rb = 1'b1;
            n_cb = tb_cd;
        end
        if (!d_h[0])
            n_ra = 1'b0;
        else if (!n_ra) begin
            n_ra = 1'b1;
            n_ca = ta_c[16:0];
        end
    end
    if (ce) begin
        if (n_ra) begin
            if (n_ca == 17'd1) begin             // expiry: flag if enabled, CSM key on, re-arm from the expiry
                if (n_r27[2])
                    n_fa = 1'b1;
                ev_cx = (n_r27[7:6] == 2'b10);
                n_ca  = ta_c[16:0];
            end else
                n_ca = n_ca - 17'd1;
        end
        if (n_rb) begin
            if (n_cb == 19'd1) begin
                if (n_r27[3])
                    n_fb = 1'b1;
                n_cb = tb_c;
            end else
                n_cb = n_cb - 19'd1;
        end
    end
end

always_ff @(posedge clk) begin
    if (rst) begin
        r24  <= 8'd0;
        r25  <= 2'd0;
        r26  <= 8'd0;
        r27  <= 8'd0;
        fa   <= 1'b0;
        fb   <= 1'b0;
        ra   <= 1'b0;
        rb   <= 1'b0;
        ca   <= 17'd0;
        cb   <= 19'd0;
        tclk <= 4'd0;
    end else begin
        r24 <= n_r24;
        r25 <= n_r25;
        r26 <= n_r26;
        r27 <= n_r27;
        fa  <= n_fa;
        fb  <= n_fb;
        ra  <= n_ra;
        rb  <= n_rb;
        ca  <= n_ca;
        cb  <= n_cb;
        if (ev_tk && tk_fm)
            tclk <= tclk + 4'd1;
    end
end

assign busy  = (bcnt != 8'd0);
assign irq_n = ~(fa | fb);
assign dout  = a0 ? ((addr[7:4] == 4'd0) ? sread : 8'h00) : {busy, 5'b00000, fb, fa};

// ---------------------------------------------------------------------------------------------------------------
// synthesizer state
// ---------------------------------------------------------------------------------------------------------------
logic [1:0]  mode27;                             // register 27 bits 7:6 (multi-frequency / CSM), engine copy
logic [15:0] kon;                                // key-on source per operator offset (register 28)
logic [5:0]  b0r [0:2];                          // B0-B2: feedback (5:3), algorithm (2:0)
logic [5:0]  lb8, lb9;                           // frequency upper-bit latches (A4-A6, AC-AE)
logic [15:0] egcnt;
logic        modified;
logic [12:0] pcount;
logic [2:0]  active;
logic        prep;
logic        csm_pend;
logic        cx_after;
logic [1:0]  ch_cur;
logic [1:0]  k_cur;                              // operator of the channel in ymfm's order: offsets ch, +8, +4, +12
logic [1:0]  t_psc, t_step;                      // the tick being worked on: resampler plan

// per-operator registers (M10K, byte enables): rega lanes 30 DT / MUL, 40 TL, 50 KS / AR, 60 DR;
// regb lanes 70 SR, 80 SL / RR, 90 SSG-EG
(* ramstyle = "M10K, no_rw_check" *) logic [3:0][7:0] rega [0:15];
(* ramstyle = "M10K, no_rw_check" *) logic [2:0][7:0] regb [0:15];
logic [3:0][7:0] ra_q, ra_wd;
logic [2:0][7:0] rb_q, rb_wd;
logic [3:0]  ra_be;
logic [2:0]  rb_be;
logic [3:0]  r_wa;
// frequency RAM: slot 0-2 = channel A0-A2 / A4-A6, 3-5 = the channel 3 special frequencies A8-AA / AC-AE
(* ramstyle = "MLAB, no_rw_check" *) logic [13:0] fqm [0:7];
logic [13:0] fq_q, fq_wd;
logic [2:0]  fq_wa, fq_ra;
logic        fq_we;
logic        bk_we;
logic [7:0]  bk_a, bk_d;

// operator state RAM: phase (20) | attenuation (10) | envelope state (2) | key (1) | SSG-EG inverted (1)
(* ramstyle = "M10K, no_rw_check" *) logic [33:0] opmem [0:15];
logic [3:0]  op_ra, op_wa;
logic [33:0] op_rq, op_wd;
logic        op_we;

// channel RAM: feedback[1] (14) | feedback_in (14)
(* ramstyle = "MLAB, no_rw_check" *) logic [27:0] chmem [0:3];
logic [1:0]  ch_ra, ch_wa;
logic [27:0] ch_rq, ch_wd;
logic        ch_we;

logic        clr, clr_ic;
logic [3:0]  ccnt;

assign bk_we = pop && qhead[23] && (qhead[15:12] != 4'd0);
assign bk_a  = qhead[15:8];
assign bk_d  = qhead[7:0];

always_comb begin
    r_wa  = clr ? ccnt : bk_a[3:0];
    ra_wd = clr ? 32'd0 : {bk_d, bk_d, bk_d, bk_d};
    rb_wd = clr ? 24'd0 : {bk_d, bk_d, bk_d};
    ra_be = 4'd0;
    rb_be = 3'd0;
    if (clr) begin
        ra_be = 4'hf;
        rb_be = 3'h7;
    end else if (bk_we) begin
        case (bk_a[7:4])
            4'h3:    ra_be[0] = 1'b1;
            4'h4:    ra_be[1] = 1'b1;
            4'h5:    ra_be[2] = 1'b1;
            4'h6:    ra_be[3] = 1'b1;
            4'h7:    rb_be[0] = 1'b1;
            4'h8:    rb_be[1] = 1'b1;
            4'h9:    rb_be[2] = 1'b1;
            default: ;
        endcase
    end
    // frequency writes: A0-A2 <- {latch A4, data}, A8-AA <- {latch AC, data}
    fq_we = clr && !ccnt[3];
    fq_wa = ccnt[2:0];
    fq_wd = 14'd0;
    if (!clr && bk_we && bk_a[7:4] == 4'ha && bk_a[1:0] != 2'd3 && !bk_a[2]) begin
        fq_we = 1'b1;
        fq_wa = bk_a[3] ? {1'b0, bk_a[1:0]} + 3'd3 : {1'b0, bk_a[1:0]};
        fq_wd = bk_a[3] ? {lb9, bk_d} : {lb8, bk_d};
    end
end

always_ff @(posedge clk) begin
    if (ra_be[0]) rega[r_wa][0] <= ra_wd[0];
    if (ra_be[1]) rega[r_wa][1] <= ra_wd[1];
    if (ra_be[2]) rega[r_wa][2] <= ra_wd[2];
    if (ra_be[3]) rega[r_wa][3] <= ra_wd[3];
    ra_q <= rega[op_ra];
end

always_ff @(posedge clk) begin
    if (rb_be[0]) regb[r_wa][0] <= rb_wd[0];
    if (rb_be[1]) regb[r_wa][1] <= rb_wd[1];
    if (rb_be[2]) regb[r_wa][2] <= rb_wd[2];
    rb_q <= regb[op_ra];
end

always_ff @(posedge clk) begin
    if (fq_we)
        fqm[fq_wa] <= fq_wd;
    fq_q <= fqm[fq_ra];
end

always_ff @(posedge clk) begin
    if (op_we)
        opmem[op_wa] <= op_wd;
    op_rq <= opmem[op_ra];
    if (ch_we)
        chmem[ch_wa] <= ch_wd;
    ch_rq <= chmem[ch_ra];
end

logic [6:0]  q30, q40, q50;
logic [4:0]  q60, q70;
logic [7:0]  q80;
logic [3:0]  q90;
logic [5:0]  qb0;

always_comb begin
    q30 = ra_q[0][6:0];
    q40 = ra_q[1][6:0];
    q50 = {ra_q[2][7:6], ra_q[2][4:0]};
    q60 = ra_q[3][4:0];
    q70 = rb_q[0][4:0];
    q80 = rb_q[1];
    q90 = rb_q[2][3:0];
    qb0 = b0r[ch_cur];
end

// ---------------------------------------------------------------------------------------------------------------
// sequencer indices and RAM addresses
// ---------------------------------------------------------------------------------------------------------------
logic [3:0]  opn, opn_nx;
logic [1:0]  ch_nx, k_nx;

always_comb begin
    opn = {k_cur[0], k_cur[1], ch_cur};
    if (k_cur == 2'd3) begin
        ch_nx = ch_cur + 2'd1;
        k_nx  = 2'd0;
    end else begin
        ch_nx = ch_cur;
        k_nx  = k_cur + 2'd1;
    end
    opn_nx = {k_nx[0], k_nx[1], ch_nx};
    if (st == S_B || st == S_C || st == S_D || st == S_D2)
        op_ra = opn_nx;
    else if (st == S_E)
        op_ra = {2'b00, ch_cur + 2'd1};
    else
        op_ra = opn;
    ch_ra = (st == S_E) ? ch_cur + 2'd1 : ch_cur;
    // frequency slot of the operator being read: channel 3 in the special mode uses A8-AA for three operators
    if (op_ra[1:0] == 2'd2 && mode27 != 2'b00) begin
        case (op_ra[3:2])
            2'd1:    fq_ra = 3'd3;               // offset 6: A8 / AC
            2'd0:    fq_ra = 3'd4;               // offset 2: A9 / AD
            2'd2:    fq_ra = 3'd5;               // offset 10: AA / AE
            default: fq_ra = 3'd2;               // offset 14: the channel's own
        endcase
    end else
        fq_ra = {1'b0, op_ra[1:0]};
end

// ---------------------------------------------------------------------------------------------------------------
// phase step (OPN: fnum / block, detune from the key code, multiple)
// ---------------------------------------------------------------------------------------------------------------
logic [4:0]  kc;
logic [4:0]  dtm;
logic [18:0] fsh;
logic [16:0] st0, st1;
logic [20:0] pstep;
logic [19:0] pg_step;

ym2203sv_dt1 u_dt (.a({kc, q30[5:4]}), .q(dtm));

always_comb begin
    kc    = {fq_q[13:10], (fq_q[10:7] == 4'd7) || (fq_q[10:7] >= 4'd9)};
    fsh   = {7'd0, fq_q[10:0], 1'b0} << fq_q[13:11];          // (fnum << 1) << block, then >> 2 below
    st0   = fsh[18:2];
    st1   = q30[6] ? st0 - {12'd0, dtm} : st0 + {12'd0, dtm};  // & 0x1FFFF
    if (q30[3:0] == 4'd0)
        pstep = {5'd0, st1[16:1]};
    else
        pstep = (q30[0] ? {4'd0, st1} : 21'd0) + (q30[1] ? {3'd0, st1, 1'b0} : 21'd0)     // x MUL, shift-add
              + (q30[2] ? {2'd0, st1, 2'b00} : 21'd0) + (q30[3] ? {1'b0, st1, 3'b000} : 21'd0);
end

// ---------------------------------------------------------------------------------------------------------------
// operator: key state + SSG-EG (S_A) + envelope (S_B), phase step (S_A -> S_B), output (S_C -> the next S_B, or S_D2)
// ---------------------------------------------------------------------------------------------------------------
logic [19:0] o_ph;
logic [9:0]  o_att;
logic [1:0]  o_st;
logic        o_key, o_inv;
logic [9:0]  e_att;
logic [1:0]  e_st;
logic        e_key, e_phz, e_act, e_inv, e_dpn, e_phz2;

always_comb begin
    o_ph  = op_rq[33:14];
    o_att = op_rq[13:4];
    o_st  = op_rq[3:2];
    o_key = op_rq[1];
    o_inv = op_rq[0];
end

// envelope rates (OPN: AR / DR / SR x 2, RR x 4 + 2, each + the key code >> (3 - KS))
logic [4:0]  ksr;
logic [5:0]  r_ar, r_dr, r_sr, r_rr;

assign ksr = kc >> (q50[6:5] ^ 2'd3);

fmsv_rate u_rar (.raw({q50[4:0], 1'b0}), .ksr(ksr), .rate(r_ar));
fmsv_rate u_rdr (.raw({q60, 1'b0}), .ksr(ksr), .rate(r_dr));
fmsv_rate u_rsr (.raw({q70, 1'b0}), .ksr(ksr), .rate(r_sr));
fmsv_rate u_rrr (.raw({q80[3:0], 2'b10}), .ksr(ksr), .rate(r_rr));

fmsv_eg #(.HELD(0)) u_eg (
    .clk(clk), .att(o_att), .st(o_st), .key(o_key), .inv(o_inv), .dp(1'b0), .prep(prep),
    .keyin(kon[opn] | (csm_pend && ch_cur == 2'd2)), .ar(r_ar), .dr(r_dr), .sr(r_sr), .rr(r_rr), .sl4(q80[7:4]),
    .ssg(q90), .key_n(e_key), .phz(e_phz), .act(e_act), .egclk(egcnt[1:0] == 2'd0), .egc(egcnt[15:2]),
    .att_n(e_att), .st_n(e_st), .inv_n(e_inv), .dp_n(e_dpn), .phz2(e_phz2)
);

logic [19:0] w_ph, ph_n;
logic [9:0]  w_att;
logic [1:0]  w_st;
logic        w_key, w_inv;
logic [6:0]  w_tl;
logic        actacc;

logic signed [13:0] f0n, f1n;
logic signed [13:0] o1, o2, o3, o4;
logic [9:0]  alg;
logic signed [14:0] fsum, s12, s13, s23;
logic [9:0]  mod10;
logic signed [13:0] ov;

always_comb begin
    f0n   = ch_rq[27:14];
    f1n   = ch_rq[13:0];
    alg   = alg_ops(qb0[2:0]);
    ph_n  = w_ph + pg_step;
    fsum  = {f0n[13], f0n} + {f1n[13], f1n};
    s12   = {o1[13], o1} + {o2[13], o2};
    s13   = {o1[13], o1} + {o3[13], o3};
    s23   = {o2[13], o2} + {o3[13], o3};
    mod10 = 10'd0;
    case (k_cur)
        2'd0: begin                              // operator 1: self-feedback (f0 + f1) >> (10 - FB)
            case (qb0[5:3])
                3'd1:    mod10 = {{4{fsum[14]}}, fsum[14:9]};
                3'd2:    mod10 = {{3{fsum[14]}}, fsum[14:8]};
                3'd3:    mod10 = {{2{fsum[14]}}, fsum[14:7]};
                3'd4:    mod10 = {fsum[14], fsum[14:6]};
                3'd5:    mod10 = fsum[14:5];
                3'd6:    mod10 = fsum[13:4];
                3'd7:    mod10 = fsum[12:3];
                default: mod10 = 10'd0;
            endcase
        end
        2'd1:
            if (alg[0])
                mod10 = o1[10:1];
        2'd2:
            case (alg[3:1])
                3'd1:    mod10 = o1[10:1];
                3'd2:    mod10 = o2[10:1];
                3'd5:    mod10 = s12[10:1];
                default: mod10 = 10'd0;
            endcase
        default:
            case (alg[6:4])
                3'd1:    mod10 = o1[10:1];
                3'd3:    mod10 = o3[10:1];
                3'd6:    mod10 = s13[10:1];
                3'd7:    mod10 = s23[10:1];
                default: mod10 = 10'd0;
            endcase
    endcase
end

// operator output: index = phase + modulation, total level in attenuation units, no AM / noise on the YM2203
logic [9:0]  op_idx, op_tl;

assign op_idx = w_ph[19:10] + mod10;
assign op_tl  = {w_tl, 3'b000};

fmsv_op u_op (
    .clk(clk), .idx(op_idx), .ws(2'd0), .att(w_att), .inv(w_inv), .tl(op_tl), .am(10'd0), .noise(1'b0), .nst(1'b0),
    .val(ov)
);

// channel sum (S_E): operator 4 plus the operators the algorithm sends to the output (never clips: 4 x 8168 < 32768)
logic signed [15:0] csum;
logic        chact;

always_comb begin
    csum = {{2{o4[13]}}, o4};
    if (alg[7])
        csum = csum + {{2{o1[13]}}, o1};
    if (alg[8])
        csum = csum + {{2{o2[13]}}, o2};
    if (alg[9])
        csum = csum + {{2{o3[13]}}, o3};
    chact = prep ? actacc : active[ch_cur];
end

always_comb begin
    clr   = (st == S_CLR);
    op_we = (st == S_C) || clr;
    op_wa = clr ? ccnt : opn;
    op_wd = clr ? {20'd0, 10'h3ff, EG_RL, 1'b0, 1'b0} : {w_ph, w_att, w_st, w_key, w_inv};
    ch_we = (st == S_E) || (clr && ccnt[3:2] == 2'b00);
    ch_wa = clr ? ccnt[1:0] : ch_cur;
    ch_wd = clr ? 28'd0 : {f1n, chact ? o1 : f1n};
end

logic signed [19:0] acc;
logic signed [15:0] fpv;

fmsv_fp u_fp (.x(acc), .y(fpv));

// ---------------------------------------------------------------------------------------------------------------
// SSG engine (ymfm ssg_engine + ssg_resampler), registers read one per clk from the engine copy
// ---------------------------------------------------------------------------------------------------------------
(* ramstyle = "MLAB, no_rw_check" *) logic [7:0] smem [0:15];
logic [15:0] svld;
logic [3:0]  sra;                                // engine read address
logic [7:0]  sb;                                 // engine read data
logic        s_we;
logic [11:0] tcnt [0:2];
logic [2:0]  tst;
logic [15:0] ecnt;
logic [5:0]  est;
logic [5:0]  ncnt;
logic [16:0] nst;
logic [13:0] lastv [0:2];
logic [15:0] ssum [0:2];
logic [7:0]  slo;                                // low byte of a period
logic [7:0]  smix;                               // register 7 for this output()
logic [4:0]  evol, evol_q;
logic [2:0]  nmask, tmask;                      // register 7: noise / tone disable bits
logic [1:0]  s_n;                                // clock_and_add calls left
logic [5:0]  s_sc;                               // their scales (2 bits each, next in bits 1:0)
logic [1:0]  s_ch;
logic [12:0] tc13;
logic [6:0]  nc7;
logic [16:0] ec17;
logic [4:0]  vol;
logic [13:0] amp;
logic [15:0] amp_sc;
logic [32:0] dprod;
logic [5:0]  est_o;                              // envelope state after output()'s clamp

assign s_we = pop && qhead[23] && (qhead[15:12] == 4'd0);
assign sb   = svld[sra] ? smem[sra] : 8'd0;

always_ff @(posedge clk) begin
    if (s_we)
        smem[qhead[11:8]] <= qhead[7:0];
end

always_comb begin
    nmask = smix[5:3];
    tmask = smix[2:0];
    tc13  = {1'b0, tcnt[s_ch]} + 13'd1;
    nc7   = {1'b0, ncnt} + 7'd1;
    ec17  = {1'b0, ecnt} + 17'd1;
    // output(): envelope volume from register 13 (sb while sra = 13)
    est_o = est;
    if ((sb[0] | ~sb[3]) && est[5]) begin
        est_o = 6'd32;
        evol  = ((sb[2] ^ sb[1]) & sb[3]) ? 5'd31 : 5'd0;
    end else
        evol  = est[4:0] ^ ((sb[2] ^ (sb[1] & est[5])) ? 5'd0 : 5'd31);
    // channel volume (sb = register 8 + channel while sra = 8..10)
    if (!((nmask[s_ch] | nst[0]) & (tmask[s_ch] | tst[s_ch])))
        vol = 5'd0;
    else if (sb[4])
        vol = evol_q;
    else
        vol = {sb[3:0], sb[3:0] != 4'd0};
    amp    = ssg_amp(vol);
    amp_sc = (s_sc[1] ? {1'b0, amp, 1'b0} : 16'd0) + (s_sc[0] ? {2'b00, amp} : 16'd0);
    dprod  = ssum[s_ch] * 17'd43691;                          // floor(x / 3) = (x * 43691) >> 17 for x < 2^16
end


// ---------------------------------------------------------------------------------------------------------------
// sequencer
// ---------------------------------------------------------------------------------------------------------------
always_ff @(posedge clk) begin
    sample_ce <= 1'b0;
    fm_ce     <= 1'b0;
    if (rst) begin
        st       <= S_CLR;
        ccnt     <= 4'd0;
        clr_ic   <= 1'b0;
        rs_swept <= 1'b0;
        mode27   <= 2'd0;
        kon      <= 16'd0;
        b0r[0]   <= 6'd0;
        b0r[1]   <= 6'd0;
        b0r[2]   <= 6'd0;
        lb8      <= 6'd0;
        lb9      <= 6'd0;
        egcnt    <= 16'd0;
        modified <= 1'b1;
        pcount   <= 13'd0;
        active   <= 3'b111;
        prep     <= 1'b0;
        csm_pend <= 1'b0;
        cx_after <= 1'b0;
        ch_cur   <= 2'd0;
        k_cur    <= 2'd0;
        actacc   <= 1'b0;
        acc      <= 20'sd0;
        fm       <= 16'sd0;
        t_psc    <= 2'd0;
        t_step   <= 2'd0;
        svld     <= 16'd0;
        tcnt[0]  <= 12'd0;
        tcnt[1]  <= 12'd0;
        tcnt[2]  <= 12'd0;
        tst      <= 3'd0;
        ecnt     <= 16'd0;
        est      <= 6'd0;
        ncnt     <= 6'd0;
        nst      <= 17'd1;
        lastv[0] <= 14'd0;
        lastv[1] <= 14'd0;
        lastv[2] <= 14'd0;
        ssg_a    <= 14'd0;
        ssg_b    <= 14'd0;
        ssg_c    <= 14'd0;
        sra      <= 4'd0;
        s_n      <= 2'd0;
        s_sc     <= 6'd0;
        s_ch     <= 2'd0;
    end else begin
        case (st)
            S_IDLE: begin
                if (qcnt != 0 && qhead[24] && !rs_swept) begin   // /IC at the head: clear the RAMs first
                    clr_ic <= 1'b1;
                    ccnt   <= 4'd0;
                    st     <= S_CLR;
                end
                if (pop)
                    rs_swept <= 1'b0;
                if (pop) begin
                    if (qhead[24]) begin                 // device_reset: FM registers / voices, SSG registers / state
                        mode27   <= 2'd0;
                        kon      <= 16'd0;
                        b0r[0]   <= 6'd0;
                        b0r[1]   <= 6'd0;
                        b0r[2]   <= 6'd0;
                        lb8      <= 6'd0;
                        lb9      <= 6'd0;
                        csm_pend <= 1'b0;
                        modified <= 1'b1;
                        svld     <= 16'd0;
                        tcnt[0]  <= 12'd0;
                        tcnt[1]  <= 12'd0;
                        tcnt[2]  <= 12'd0;
                        tst      <= 3'd0;
                        ecnt     <= 16'd0;
                        est      <= 6'd0;
                        ncnt     <= 6'd0;
                        nst      <= 17'd1;
                    end
                    if (qhead[23]) begin                 // data write (address from the latch at the pins)
                        if (bk_a[7:4] == 4'd0) begin     // SSG register (engine copy written above)
                            svld[bk_a[3:0]] <= 1'b1;
                            if (bk_a[3:0] == 4'd13)
                                est <= 6'd0;
                        end else begin                   // FM register
                            modified <= 1'b1;
                            if (bk_a == 8'h27)
                                mode27 <= bk_d[7:6];
                            if (bk_a == 8'h28 && bk_d[1:0] != 2'd3) begin
                                kon[{2'b00, bk_d[1:0]}] <= bk_d[4];
                                kon[{2'b10, bk_d[1:0]}] <= bk_d[5];
                                kon[{2'b01, bk_d[1:0]}] <= bk_d[6];
                                kon[{2'b11, bk_d[1:0]}] <= bk_d[7];
                            end
                            if (bk_a[7:4] == 4'ha && bk_a[1:0] != 2'd3 && bk_a[2]) begin
                                if (bk_a[3])
                                    lb9 <= bk_d[5:0];
                                else
                                    lb8 <= bk_d[5:0];
                            end
                            if (bk_a[7:4] == 4'hb && bk_a[3:2] == 2'b00 && bk_a[1:0] != 2'd3)
                                b0r[bk_a[1:0]] <= bk_d[5:0];
                        end
                    end
                    if (qhead[22]) begin                 // output tick
                        // a CSM expiry in the tick's clk lands after the sample: at S_FIN for an FM tick, at once
                        // for a tick without FM (nothing in its sample reads the CSM source)
                        cx_after <= qhead[21] && qhead[20];
                        if (qhead[21] && !qhead[20]) begin
                            csm_pend <= 1'b1;
                            modified <= 1'b1;
                        end
                        t_psc    <= qhead[19:18];
                        t_step   <= qhead[17:16];
                        st       <= qhead[20] ? S_G1 : S_S0;
                    end else if (qhead[21]) begin        // CSM timer A expiry between ticks
                        csm_pend <= 1'b1;
                        modified <= 1'b1;
                    end
                end
            end
            S_G1: begin                                  // FM clock(): prepare decision, envelope counter
                if (modified || pcount >= 13'd4096) begin
                    prep   <= 1'b1;
                    pcount <= 13'd0;
                end else begin
                    prep   <= 1'b0;
                    pcount <= pcount + 13'd1;
                end
                modified <= 1'b0;
                egcnt    <= (egcnt[1:0] == 2'd2) ? egcnt + 16'd2 : egcnt + 16'd1;
                ch_cur   <= 2'd0;
                k_cur    <= 2'd0;
                actacc   <= 1'b0;
                acc      <= 20'sd0;
                st       <= S_G2;
            end
            S_G2:
                st <= S_A;
            S_A: begin                                   // key state, SSG-EG; phase step; previous output
                w_ph    <= e_phz ? 20'd0 : o_ph;
                w_key   <= e_key;
                w_tl    <= q40;
                actacc  <= actacc | e_act;
                pg_step <= pstep[19:0];
                st      <= S_B;
            end
            S_B: begin                                   // envelope step, phase step; previous operator's output
                case (k_cur)
                    2'd1:    o1 <= ov;
                    2'd2:    o2 <= ov;
                    2'd3:    o3 <= ov;
                    default: ;
                endcase
                w_att <= e_att;
                w_st  <= e_st;
                w_inv <= e_inv;
                w_ph  <= ph_n;
                st    <= S_C;
            end
            S_C: begin                                   // state written back; operator output stage 1
                if (k_cur == 2'd3)
                    st <= S_D;
                else begin
                    k_cur <= k_cur + 2'd1;
                    st    <= S_A;
                end
            end
            S_D:
                st <= S_D2;
            S_D2: begin
                o4 <= ov;
                st <= S_E;
            end
            S_E: begin                                   // channel output, feedback written back
                if (prep)
                    active[ch_cur] <= actacc;
                if (chact)
                    acc <= acc + {{4{csum[15]}}, csum};
                actacc <= 1'b0;
                ch_cur <= ch_cur + 2'd1;
                k_cur  <= 2'd0;
                st     <= (ch_cur == 2'd2) ? S_FIN : S_A;
            end
            S_FIN: begin
                fm    <= fpv;
                fm_ce <= 1'b1;
                if (prep)
                    csm_pend <= 1'b0;
                if (cx_after) begin
                    csm_pend <= 1'b1;
                    modified <= 1'b1;
                end
                cx_after <= 1'b0;
                st       <= S_S0;
            end
            // ---- SSG step of this tick ----
            S_S0: begin                                  // resampler plan and the sums of the held value
                s_ch <= 2'd0;
                sra  <= 4'd0;
                case (t_psc)
                    2'd0: begin                          // 4:3: last x step, then (if step != 3) a new one x (3 - step)
                        ssum[0] <= mul3(lastv[0], t_step);
                        ssum[1] <= mul3(lastv[1], t_step);
                        ssum[2] <= mul3(lastv[2], t_step);
                        s_n     <= (t_step == 2'd3) ? 2'd0 : 2'd1;
                        s_sc    <= {4'd0, 2'd3 - t_step};
                    end
                    2'd1: begin                          // 2:3: even: new x 2, new x 1; odd: last x 1, new x 2
                        ssum[0] <= t_step[0] ? {2'b00, lastv[0]} : 16'd0;
                        ssum[1] <= t_step[0] ? {2'b00, lastv[1]} : 16'd0;
                        ssum[2] <= t_step[0] ? {2'b00, lastv[2]} : 16'd0;
                        s_n     <= t_step[0] ? 2'd1 : 2'd2;
                        s_sc    <= t_step[0] ? 6'b000010 : 6'b000110;
                    end
                    default: begin                       // 1:3: three new ones
                        ssum[0] <= 16'd0;
                        ssum[1] <= 16'd0;
                        ssum[2] <= 16'd0;
                        s_n     <= 2'd3;
                        s_sc    <= 6'b010101;
                    end
                endcase
                st <= ((t_psc == 2'd0) && (t_step == 2'd3)) ? S_SD : S_SR;
            end
            S_SR: begin                                  // clock(): registers 0-6, 11, 12 one per clk
                case (sra)
                    4'd0, 4'd2, 4'd4, 4'd11:
                        slo <= sb;
                    4'd1, 4'd3, 4'd5: begin              // tone: count up, toggle at the period
                        if (tc13 >= {1'b0, sb[3:0], slo}) begin
                            tcnt[s_ch] <= 12'd0;
                            tst[s_ch]  <= ~tst[s_ch];
                        end else
                            tcnt[s_ch] <= tc13[11:0];
                    end
                    4'd6: begin                          // noise: count >> 1 vs the period, count 1 never steps
                        if (nc7[6:1] >= {1'b0, sb[4:0]} && nc7 != 7'd1) begin
                            nst  <= {nst[0] ^ nst[3], nst[16:1]};
                            ncnt <= 6'd0;
                        end else
                            ncnt <= nc7[5:0];
                    end
                    default: begin                       // 12: envelope period high byte
                        if (ec17 >= {1'b0, sb, slo}) begin
                            est  <= est + 6'd1;
                            ecnt <= 16'd0;
                        end else
                            ecnt <= ec17[15:0];
                    end
                endcase
                case (sra)
                    4'd1:    s_ch <= 2'd1;
                    4'd3:    s_ch <= 2'd2;
                    4'd5:    s_ch <= 2'd0;
                    default: ;
                endcase
                case (sra)
                    4'd6:    sra <= 4'd11;
                    4'd12:   begin sra <= 4'd7; st <= S_SO; end
                    default: sra <= sra + 4'd1;
                endcase
            end
            S_SO: begin                                  // output(): register 7, 13, then 8 / 9 / 10 per channel
                case (sra)
                    4'd7: begin
                        smix <= sb;
                        sra  <= 4'd13;
                    end
                    4'd13: begin
                        est    <= est_o;
                        evol_q <= evol;
                        sra    <= 4'd8;
                        s_ch   <= 2'd0;
                    end
                    default: begin                       // 8 / 9 / 10: channel s_ch
                        lastv[s_ch] <= amp;
                        ssum[s_ch]  <= ssum[s_ch] + amp_sc;
                        if (sra == 4'd10) begin
                            s_ch <= 2'd0;
                            sra  <= 4'd0;
                            s_sc <= {2'd0, s_sc[5:2]};
                            s_n  <= s_n - 2'd1;
                            st   <= (s_n == 2'd1) ? S_SD : S_SR;
                        end else begin
                            s_ch <= s_ch + 2'd1;
                            sra  <= sra + 4'd1;
                        end
                    end
                endcase
            end
            S_SD: begin                                  // sums / 3, one channel per clk
                case (s_ch)
                    2'd0:    ssg_a <= dprod[30:17];
                    2'd1:    ssg_b <= dprod[30:17];
                    default: ssg_c <= dprod[30:17];
                endcase
                if (s_ch == 2'd2) begin
                    sample_ce <= 1'b1;
                    st        <= S_IDLE;
                end
                s_ch <= s_ch + 2'd1;
            end
            S_CLR: begin                                 // RAM clear sweep
                ccnt <= ccnt + 4'd1;
                if (ccnt == 4'd15) begin
                    rs_swept <= clr_ic;
                    clr_ic   <= 1'b0;
                    st       <= S_IDLE;
                end
            end
            default:
                st <= S_IDLE;
        endcase
    end
end

// bits computed but not needed
logic unused_bits;
assign unused_bits = ^{rd_n, e_dpn, e_phz2, ra_q[0][7], ra_q[1][7], ra_q[2][5], ra_q[3][7:5], rb_q[0][7:5], rb_q[2][7:4], fsum[2:0],
                       s12[14:11], s12[0], s13[14:11], s13[0], s23[14:11], s23[0], fsh[1:0], pstep[20], dprod[32:31],
                       dprod[16:0], ta_c[18:17], r7p[5:0], smix[7:6]};

endmodule
