/* verilator lint_off UNUSEDPARAM */

package lz4_pkg;

    localparam int POS_W = 32;
    localparam int HPOS_W = 16; // ht keeps low bits

    localparam int BLOCK_LB = 12; // 4 KiB
    localparam int WINDOW_LB = 12; // max off 2^WINDOW_LB - 1
    localparam int RING_LB = 13; // window + block
    localparam int LEN_W = 16; // lit/match/size counters

    localparam int HASH_LB = 12;
    localparam int MIN_MATCH = 4;
    localparam int LAST_LITS = 5;
    localparam int MF_LIMIT = 12;

    localparam logic [POS_W-1:0] BLOCK_SZ = POS_W'(1) << BLOCK_LB;
    localparam logic [POS_W-1:0] MAX_OFF = (POS_W'(1) << WINDOW_LB) - POS_W'(1);
    localparam logic [POS_W-1:0] RING_SZ = POS_W'(1) << RING_LB;

    // checked against liblz4
    localparam logic [7:0] FRAME_HDR [0:6] = '{8'h04, 8'h22, 8'h4D, 8'h18, 8'h40, 8'h40, 8'hC0};

    function automatic logic [HASH_LB-1:0] hash4(input logic [31:0] v);
        return HASH_LB'((v * 32'd2654435761) >> (32 - HASH_LB));
    endfunction

endpackage

/* verilator lint_on UNUSEDPARAM */
