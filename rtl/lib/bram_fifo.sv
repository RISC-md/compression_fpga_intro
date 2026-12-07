`default_nettype none

// byte_fifo w registered read so its bram. write to read is 2 cycles
module bram_fifo #(
    parameter int DEPTH_LB = 13,
    parameter int DATA_W = 8
) (
    input logic clk,
    input logic rst_n,

    input logic wr_valid,
    output logic wr_ready,
    input logic [DATA_W-1:0] wr_data,

    output logic rd_valid,
    input logic rd_ready,
    output logic [DATA_W-1:0] rd_data,

    output logic [DEPTH_LB:0] count // testing ONLY
);

    logic [DATA_W-1:0] mem [0:(1 << DEPTH_LB) - 1];
    logic [DEPTH_LB:0] wr_ptr, wr_ptr_d, rd_ptr;
    logic [DATA_W-1:0] rd_q;

    wire full = (wr_ptr[DEPTH_LB] != rd_ptr[DEPTH_LB]) && (wr_ptr[DEPTH_LB-1:0] == rd_ptr[DEPTH_LB-1:0]);
    wire empty = (wr_ptr_d == rd_ptr); // wr_ptr_d for the extra cycle

    assign wr_ready = !full;
    assign rd_valid = !empty;
    assign rd_data = rd_q;
    assign count = wr_ptr - rd_ptr;

    wire wr_fire = wr_valid && wr_ready;
    wire rd_fire = rd_valid && rd_ready;
    wire [DEPTH_LB:0] rd_ptr_nxt = rd_ptr + {{DEPTH_LB{1'b0}}, rd_fire};

    // no reset or no bram
    always_ff @(posedge clk) begin
        if (wr_fire) mem[wr_ptr[DEPTH_LB-1:0]] <= wr_data;
    end

    // read-first, wr_ptr_d hides same addr
    always_ff @(posedge clk) begin
        rd_q <= mem[rd_ptr_nxt[DEPTH_LB-1:0]];
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            wr_ptr <= '0;
            wr_ptr_d <= '0;
            rd_ptr <= '0;
        end else begin
            if (wr_fire) wr_ptr <= wr_ptr + 1'b1;
            wr_ptr_d <= wr_ptr;
            rd_ptr <= rd_ptr_nxt;
        end
    end

endmodule

`default_nettype wire
