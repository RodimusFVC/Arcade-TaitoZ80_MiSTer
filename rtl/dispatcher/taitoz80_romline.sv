//============================================================================
//  taitoz80_romline - one 8-byte ROM row in front of a CPU's ROM channel
//  Copyright (C) 2026 Rodimus
//
//  rd = the CPU reads ROM now (address in addr, an index-0 byte address). A hit answers from the held row in the
//  same clock; a miss holds wait_n low, fetches the row through the channel (req / rdy) and answers when it lands.
//  reset (held during every download) forgets the row.
//============================================================================

module taitoz80_romline
(
    input  logic        clk,
    input  logic        reset,

    input  logic        rd,
    input  logic [24:0] addr,
    output logic  [7:0] q,
    output logic        wait_n,

    output logic        req,
    output logic [24:0] req_addr,
    input  logic        rdy,
    input  logic [63:0] rdq
);

logic        valid = 1'b0;
logic [21:0] tag;
logic [63:0] row;
logic [21:0] tag_req;

wire hit = valid && tag == addr[24:3];

assign q        = row[{addr[2:0], 3'b000} +: 8];
assign wait_n   = !(rd && !hit);
assign req_addr = {tag_req, 3'b000};

always_ff @(posedge clk) begin
    if (reset) begin
        valid <= 1'b0;
        req   <= 1'b0;
    end
    else if (req) begin
        if (rdy) begin
            row   <= rdq;
            tag   <= tag_req;
            valid <= 1'b1;
            req   <= 1'b0;
        end
    end
    else if (rd && !hit) begin
        req     <= 1'b1;
        tag_req <= addr[24:3];
    end
end

endmodule
