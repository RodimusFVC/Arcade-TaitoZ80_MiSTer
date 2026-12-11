// Fujitsu MB14241 data shifter: a 15-bit two-byte window and a 3-bit shift amount; the read port returns the window
// shifted right by the amount.
// Based on MAME mb14241.cpp (Fabio Priuli, BSD-3-Clause)
//
//   data write  : window = {din, window[14:8]}          (MAME: data = (data >> 8) | (din << 7))
//   count write : count  = ~din[2:0]                     (MAME: count = ~din & 7)
//   read        : dout   = window[count + 7 : count]     (MAME: (data >> count) & 0xFF)
// Only din[2:0] reach the count register (the chip's three count inputs). There are no read side effects, so dout is
// a combinational function of the state: valid in the same clock, and in the clock after a write it already follows
// the new state.

module mb14241 (
    input  logic       clk,
    input  logic       rst,         // synchronous device reset: window and count 0 (MAME device_reset)
    input  logic       cnt_wr,      // one-clock strobe: din[2:0] -> shift amount (inverted)
    input  logic       data_wr,     // one-clock strobe: din -> window high byte, old high byte -> low bits
    input  logic [7:0] din,
    output logic [7:0] dout         // shifted window, combinational
);

logic [14:0] win;
logic  [2:0] cnt;

always_ff @(posedge clk) begin
    if (rst) begin
        win <= 15'd0;
        cnt <= 3'd0;
    end else begin
        if (data_wr) win <= {din, win[14:8]};
        if (cnt_wr)  cnt <= ~din[2:0];
    end
end

always_comb begin
    case (cnt)
        3'd0:    dout = win[7:0];
        3'd1:    dout = win[8:1];
        3'd2:    dout = win[9:2];
        3'd3:    dout = win[10:3];
        3'd4:    dout = win[11:4];
        3'd5:    dout = win[12:5];
        3'd6:    dout = win[13:6];
        default: dout = win[14:7];
    endcase
end

endmodule
