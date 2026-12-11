// msm5232 on the fleet pool bus types (chip_pool_pkg::msm5232_i_t / _o_t; proposed in verify/pool_type_proposal.sv).
// The per-board parameters pass through (defaults = the chip's: 2 MHz, 1 uF on every voice, every Taito user); other
// boards: verify/gen_tables.py params <clock> <cap1..cap8>. Fields are assigned one by one (Quartus 17: no
// whole-struct outputs driven from a sub-instance).

module msm5232_fleet #(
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
    parameter int QLOG2 = 3
) (
    input  logic                        clk,
    input  chip_pool_pkg::msm5232_i_t   i,
    output chip_pool_pkg::msm5232_o_t   o
);

logic signed [13:0] g1_2, g1_4, g1_8, g1_16, g2_2, g2_4, g2_8, g2_16, solo8, solo16;
logic               noise, sample_ce, gate, ovf;

msm5232 #(.SR(SR), .US(US), .NSTEP(NSTEP), .NB(NB), .KW(KW), .FSH(FSH), .KTAB(KTAB), .QLOG2(QLOG2)) tg (
    .clk(clk), .rst(i.rst), .ce(i.ce), .sreset(i.sreset), .cs_n(i.cs_n), .wr_n(i.wr_n), .a(i.a), .din(i.din),
    .g1_2(g1_2), .g1_4(g1_4), .g1_8(g1_8), .g1_16(g1_16), .g2_2(g2_2), .g2_4(g2_4), .g2_8(g2_8), .g2_16(g2_16),
    .solo8(solo8), .solo16(solo16), .noise(noise), .sample_ce(sample_ce), .gate(gate), .ovf(ovf)
);

assign o.g1_2      = g1_2;
assign o.g1_4      = g1_4;
assign o.g1_8      = g1_8;
assign o.g1_16     = g1_16;
assign o.g2_2      = g2_2;
assign o.g2_4      = g2_4;
assign o.g2_8      = g2_8;
assign o.g2_16     = g2_16;
assign o.solo8     = solo8;
assign o.solo16    = solo16;
assign o.noise     = noise;
assign o.sample_ce = sample_ce;
assign o.gate      = gate;
assign o.ovf       = ovf;

endmodule
