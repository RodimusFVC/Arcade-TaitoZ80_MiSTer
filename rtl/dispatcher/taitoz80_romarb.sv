//============================================================================
//  taitoz80_romarb - ROM channels of the active board onto the ddr_rom row port
//  Copyright (C) 2026 Rodimus
//
//  A channel raises req with addr (index-0 byte address, 8-byte row) and holds both until rdy pulses; q is the
//  64-bit row in the clock rdy is high; a channel is not granted in its own rdy clock (its req is still up). Round-robin over the waiting channels, at most INFL reads in flight;
//  ddr_rom answers in request order, so a FIFO of channel numbers routes each answer. A channel that drops req
//  before its answer still gets the rdy pulse (clients ignore it when idle). INFL must be a power of two (FIFO
//  pointers wrap); NCH may be any count (the round-robin wraps at NCH).
//============================================================================

module taitoz80_romarb #(parameter int NCH = 8, parameter int INFL = 4)
(
    input  logic                 clk,
    input  logic                 reset,

    input  logic       [NCH-1:0] req,
    input  logic [NCH-1:0][24:0] addr,
    output logic       [NCH-1:0] rdy,
    output logic          [63:0] q,

    output logic                 row_req,
    output logic          [24:0] row_addr,
    input  logic          [63:0] row_q,
    input  logic                 row_rdy
);

localparam int CB = $clog2(NCH);
localparam int FB = $clog2(INFL);
localparam logic [FB:0] INFL_N = INFL;

logic [NCH-1:0] issued = '0;
logic  [CB-1:0] rr = '0;
logic  [CB-1:0] fifo [INFL];
logic  [FB-1:0] wp = '0, rp = '0;
logic    [FB:0] inflight = '0;

logic           pick_v;
logic  [CB-1:0] pick, cand;
logic    [31:0] csum;

always_comb begin
    pick_v = 1'b0;
    pick   = '0;
    for (int k = NCH - 1; k >= 0; k--) begin
        csum = {{(32 - CB){1'b0}}, rr} + k;
        if (csum >= NCH) csum = csum - NCH;
        cand = csum[CB-1:0];
        if (req[cand] && !issued[cand] && !rdy[cand]) begin pick_v = 1'b1; pick = cand; end
    end
end

wire          grant = pick_v && !reset && (inflight != INFL_N || row_rdy);
wire [CB-1:0] head  = fifo[rp];

always_ff @(posedge clk) begin
    row_req <= 1'b0;
    rdy     <= '0;
    if (row_rdy) begin
        q            <= row_q;
        rdy[head]    <= 1'b1;
        issued[head] <= 1'b0;
        rp <= rp + 1'b1;
    end
    if (grant) begin
        row_req      <= 1'b1;
        row_addr     <= addr[pick];
        issued[pick] <= 1'b1;
        fifo[wp]     <= pick;
        wp <= wp + 1'b1;
        rr <= (pick == CB'(NCH - 1)) ? '0 : pick + 1'b1;
    end
    inflight <= inflight + {{FB{1'b0}}, grant} - {{FB{1'b0}}, row_rdy};
end

endmodule
