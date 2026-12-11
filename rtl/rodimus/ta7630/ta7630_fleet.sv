// ta7630 on the fleet pool bus types (chip_pool_pkg::ta7630_i_t / _o_t; proposed in verify/pool_type_proposal.sv):
// 4 gain channels of 18 bits. Fields are assigned one by one (Quartus 17: no whole-struct outputs driven from a
// sub-instance).

module ta7630_fleet (
    input  logic                       clk,
    input  chip_pool_pkg::ta7630_i_t   i,
    output chip_pool_pkg::ta7630_o_t   o
);

logic [71:0] snd_out;

ta7630 #(.CH(4), .W(18)) gain (
    .clk(clk), .rst(i.rst), .vol(i.vol), .snd_in(i.snd_in), .snd_out(snd_out)
);

assign o.snd_out = snd_out;

endmodule
