`default_nettype none

// input ring, 2 copies for 2 read ports
module ring_buf (
    input logic clk,
    input logic rst_n,

    input logic in_valid,
    output logic in_ready,
    input logic [7:0] in_data,
    input logic in_last,

    // oldest still needed. ip - MAX_OFF can wrap
    input logic [lz4_pkg::POS_W-1:0] keep_lits,
    input logic [lz4_pkg::POS_W-1:0] keep_window,

    output logic [lz4_pkg::POS_W-1:0] wr_pos, // bytes in
    output logic last_seen, // got in_last

    // 1 cycle. low RING_LB bits = slot
    /* verilator lint_off UNUSEDSIGNAL */
    input logic [lz4_pkg::POS_W-1:0] r0_pos,
    output logic [7:0] r0_data,
    input logic [lz4_pkg::POS_W-1:0] r1_pos,
    /* verilator lint_on UNUSEDSIGNAL */
    output logic [7:0] r1_data
);

    import lz4_pkg::*;

    wire room = ((wr_pos - keep_lits) < RING_SZ) && ((wr_pos - keep_window) < RING_SZ);
    assign in_ready = rst_n && !last_seen && room;
    wire in_fire = in_valid && in_ready;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            wr_pos <= '0;
            last_seen <= 1'b0;
        end else if (in_fire) begin
            wr_pos <= wr_pos + POS_W'(1);
            if (in_last) last_seen <= 1'b1;
        end
    end

    // a writes, b reads
    /* verilator lint_off UNUSEDSIGNAL */
    logic [7:0] copy0_a_rdata, copy1_a_rdata;
    /* verilator lint_on UNUSEDSIGNAL */

    ram #(.DATA_W(8), .ADDR_W(RING_LB)) copy0 (
        .clk(clk),
        .a_we(in_fire),
        .a_addr(wr_pos[RING_LB-1:0]),
        .a_wdata(in_data),
        .a_rdata(copy0_a_rdata),
        .b_we(1'b0),
        .b_addr(r0_pos[RING_LB-1:0]),
        .b_wdata(8'h00),
        .b_rdata(r0_data)
    );

    ram #(.DATA_W(8), .ADDR_W(RING_LB)) copy1 (
        .clk(clk),
        .a_we(in_fire),
        .a_addr(wr_pos[RING_LB-1:0]),
        .a_wdata(in_data),
        .a_rdata(copy1_a_rdata),
        .b_we(1'b0),
        .b_addr(r1_pos[RING_LB-1:0]),
        .b_wdata(8'h00),
        .b_rdata(r1_data)
    );

endmodule

`default_nettype wire
