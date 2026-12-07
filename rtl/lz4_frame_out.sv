`default_nettype none

// header, size + block per block, 0000
module lz4_frame_out (
    input logic clk,
    input logic rst_n,

    input logic byte_valid,
    output logic byte_ready,
    input logic [7:0] byte_data,

    // block done, after its bytes
    input logic size_valid,
    output logic size_ready,
    input logic [lz4_pkg::LEN_W-1:0] size_data,

    // after last size
    input logic stream_done,

    output logic out_valid,
    input logic out_ready,
    output logic [7:0] out_data,
    output logic out_last
);

    import lz4_pkg::*;

    // fits a worst case block + one draining
    localparam int CFIFO_LB = 13;
    localparam int SFIFO_LB = 2;

    /* verilator lint_off UNUSEDSIGNAL */
    logic [CFIFO_LB:0] cfifo_count; // waveform only
    logic [SFIFO_LB:0] sfifo_count;
    /* verilator lint_on UNUSEDSIGNAL */
    logic cfifo_rd_valid, cfifo_rd_ready;
    logic [7:0] cfifo_rd_data;
    logic sfifo_rd_valid, sfifo_rd_ready;
    logic [LEN_W-1:0] sfifo_rd_data;

    // too big for luts
    bram_fifo #(.DEPTH_LB(CFIFO_LB), .DATA_W(8)) cfifo (
        .clk(clk),
        .rst_n(rst_n),
        .wr_valid(byte_valid),
        .wr_ready(byte_ready),
        .wr_data(byte_data),
        .rd_valid(cfifo_rd_valid),
        .rd_ready(cfifo_rd_ready),
        .rd_data(cfifo_rd_data),
        .count(cfifo_count)
    );

    byte_fifo #(.DEPTH_LB(SFIFO_LB), .DATA_W(LEN_W)) sfifo (
        .clk(clk),
        .rst_n(rst_n),
        .wr_valid(size_valid),
        .wr_ready(size_ready),
        .wr_data(size_data),
        .rd_valid(sfifo_rd_valid),
        .rd_ready(sfifo_rd_ready),
        .rd_data(sfifo_rd_data),
        .count(sfifo_count)
    );

    typedef enum logic [2:0] {
        O_HDR, // 7 byte frame header
        O_WAIT, // next size or end
        O_SZ, // 4 byte little endian block size
        O_DATA, // block out of cfifo
        O_END, // 4 zero bytes
        O_FIN // park til reset
    } ostate_t;

    ostate_t ostate;
    logic [2:0] oidx;
    logic [LEN_W-1:0] osize;
    logic [LEN_W-1:0] orem;

    wire [31:0] osize32 = 32'(osize);
    wire out_fire = out_valid && out_ready;

    assign sfifo_rd_ready = (ostate == O_WAIT);
    assign cfifo_rd_ready = (ostate == O_DATA) && out_ready;

    always_comb begin
        out_valid = 1'b0;
        out_data = '0;
        out_last = 1'b0;
        case (ostate)
            O_HDR: begin
                out_valid = 1'b1;
                out_data = FRAME_HDR[oidx];
            end
            O_SZ: begin
                out_valid = 1'b1;
                out_data = osize32[8*oidx[1:0] +: 8];
            end
            O_DATA: begin
                out_valid = cfifo_rd_valid;
                out_data = cfifo_rd_data;
            end
            O_END: begin
                out_valid = 1'b1;
                out_last = (oidx == 3'd3);
            end
            default: ;
        endcase
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            ostate <= O_HDR;
            oidx <= '0;
            osize <= '0;
            orem <= '0;
        end else begin
            case (ostate)
                O_HDR: if (out_fire) begin
                    oidx <= oidx + 3'd1;
                    if (oidx == 3'd6) begin
                        oidx <= '0;
                        ostate <= O_WAIT;
                    end
                end
                // sfifo first
                O_WAIT: begin
                    oidx <= '0;
                    if (sfifo_rd_valid) begin
                        osize <= sfifo_rd_data;
                        ostate <= O_SZ;
                    end else if (stream_done) begin
                        ostate <= O_END;
                    end
                end
                O_SZ: if (out_fire) begin
                    oidx <= oidx + 3'd1;
                    if (oidx == 3'd3) begin
                        orem <= osize;
                        ostate <= O_DATA;
                    end
                end
                O_DATA: if (out_fire) begin
                    orem <= orem - LEN_W'(1);
                    if (orem == LEN_W'(1)) ostate <= O_WAIT;
                end
                O_END: if (out_fire) begin
                    oidx <= oidx + 3'd1;
                    if (oidx == 3'd3) ostate <= O_FIN;
                end
                O_FIN: ;
                default: ostate <= O_FIN;
            endcase
        end
    end

    // sim checks
`ifndef SYNTHESIS
    always_ff @(posedge clk) begin
        // 0 = end mark
        if (rst_n && size_valid && size_ready && size_data == '0)
            $error("lz4_frame_out: empty block");
        if (rst_n && size_valid && size_ready && size_data > (LEN_W'(1) << CFIFO_LB))
            $error("lz4_frame_out: block of %0d bytes can't fit cfifo", size_data);
    end
`endif

endmodule

`default_nettype wire
