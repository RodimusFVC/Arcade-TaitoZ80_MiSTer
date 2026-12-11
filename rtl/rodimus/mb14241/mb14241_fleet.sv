// mb14241 on the fleet pool bus types (chip_pool_pkg::mb14241_i_t / _o_t; proposed in verify/pool_type_proposal.sv).
// Fields are assigned one by one (Quartus 17: no whole-struct outputs driven from a sub-instance).

module mb14241_fleet (
    input  logic                        clk,
    input  chip_pool_pkg::mb14241_i_t   i,
    output chip_pool_pkg::mb14241_o_t   o
);

logic [7:0] dout;

mb14241 shifter (
    .clk(clk), .rst(i.rst), .cnt_wr(i.cnt_wr), .data_wr(i.data_wr), .din(i.din), .dout(dout)
);

assign o.dout = dout;

endmodule
