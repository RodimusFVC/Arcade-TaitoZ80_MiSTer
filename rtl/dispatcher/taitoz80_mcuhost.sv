//============================================================================
//  taitoz80_mcuhost - Taito 68705 MCU host interface (latch pair + semaphores) between a Z80 and mc68705p3_0
//  Copyright (C) 2026 Rodimus
//  Based on MAME taito68705.cpp (David Haywood, Vas Crabb, BSD-3-Clause)
//
//  host_wr: the Z80 writes the data latch (host flag set, MCU /INT low). host_rd: the Z80 read the MCU latch
//  (MCU flag cleared). Port B of the MCU: PB1 high = host latch off the port A bus (a rising edge clears the host
//  flag), PB1 low = host latch drives port A; PB2 low sets the MCU flag, its falling edge latches port A for the Z80.
//  Port C reads PC0 = host flag, PC1 = MCU flag low.
//============================================================================

module taitoz80_mcuhost
(
    input  logic       clk,
    input  logic       reset,
    input  logic       host_wr,
    input  logic       host_rd,
    input  logic [7:0] host_d,
    output logic [7:0] mcu_latch,
    output logic [7:0] status,
    input  logic [7:0] pa_out,
    input  logic [7:0] pb_out,
    output logic [7:0] pa_in,
    output logic [3:0] pc_in,
    output logic       irq_n
);

logic [7:0] host_latch, pb_prev;
logic       host_flag, mcu_flag, latch_driven;

wire [7:0] pa_val = pa_out & (latch_driven ? host_latch : 8'hFF);

always_ff @(posedge clk) begin
    if (reset) begin
        host_latch <= 8'hFF; mcu_latch <= 8'hFF; pb_prev <= 8'hFF;
        host_flag <= 1'b0; mcu_flag <= 1'b0; latch_driven <= 1'b0;
    end
    else begin
        if (host_wr) begin host_latch <= host_d; host_flag <= 1'b1; end
        if (host_rd) mcu_flag <= 1'b0;
        if (pb_out != pb_prev) begin
            pb_prev <= pb_out;
            if (pb_out[1]) begin
                latch_driven <= 1'b0;
                if (!pb_prev[1]) host_flag <= 1'b0;
            end
            else latch_driven <= 1'b1;
            if (!pb_out[2]) begin
                mcu_flag <= 1'b1;
                if (pb_prev[2]) mcu_latch <= pa_val;
            end
        end
    end
end

assign status = {6'd0, mcu_flag, !host_flag};
assign pa_in  = latch_driven ? host_latch : 8'hFF;
assign pc_in  = {2'b11, !mcu_flag, host_flag};
assign irq_n  = !host_flag;

endmodule
