`default_nettype none

// in -> ring_buf -> enc -> lz4_frame_out -> out
module lz4_top (
    input logic clk,
    input logic rst_n,

    input logic in_valid,
    output logic in_ready,
    input logic [7:0] in_data,
    input logic in_last,

    output logic out_valid,
    input logic out_ready,
    output logic [7:0] out_data,
    output logic out_last
);

    import lz4_pkg::*;

    logic [POS_W-1:0] ip; // scan pos
    logic [POS_W-1:0] anchor; // start of run
    logic [POS_W-1:0] bs; // block start
    logic stream_done;

    // keeps anchor and ip - MAX_OFF alive
    logic [POS_W-1:0] wr_pos; // bytes in
    logic last_seen; // got in_last
    logic [POS_W-1:0] r0_pos, r1_pos;
    logic [7:0] r0_data, r1_data;

    ring_buf ring (
        .clk(clk),
        .rst_n(rst_n),
        .in_valid(in_valid),
        .in_ready(in_ready),
        .in_data(in_data),
        .in_last(in_last),
        .keep_lits(anchor),
        .keep_window(ip - MAX_OFF),
        .wr_pos(wr_pos),
        .last_seen(last_seen),
        .r0_pos(r0_pos),
        .r0_data(r0_data),
        .r1_pos(r1_pos),
        .r1_data(r1_data)
    );

    typedef enum logic [3:0] {
        S_CHECK, // room to match?
        S_PRIME, // load window
        S_SCAN0, // insert ip in the hash table
        S_SCAN1, // candidate is back now decide
        S_MATCH0, // ask ring for both bytes
        S_MATCH1, // bytes showed up compare em
        S_MDONE, // emit or slide
        S_EM_TOKEN, // spit the token
        S_EM_LEN, // spit 255s for a long length
        S_EM_LITS_ADDR, // ask ring for a literal
        S_EM_LITS_PUSH, // literal showed up spit it
        S_EM_OFF0, // offset low byte
        S_EM_OFF1, // offset high byte
        S_BLKEND, // size to frame out
        S_DONE // park here til reset
    } state_t;

    state_t state;

    logic [POS_W-1:0] cand;
    logic [LEN_W-1:0] k; // match length counter
    logic [31:0] win; // in[ip..ip+3]
    logic win_ok; // win is current
    logic [2:0] pc; // prime counter
    logic [7:0] nb; // in[ip+4]
    logic [7:0] tok;
    logic [LEN_W-1:0] lit; // literal count
    logic [POS_W-1:0] lit_base;
    logic [LEN_W-1:0] j; // literal emit idx
    logic [LEN_W-1:0] rem; // remaining length
    logic [15:0] off;
    logic [LEN_W-1:0] mcode; // match len - MIN_MATCH
    logic final_seq; // last sequence of the block
    logic [POS_W-1:0] seq_end; // block end
    logic len_is_match; // track the run that S_EM_LEN is on
    logic [LEN_W-1:0] csize; // block bytes out

    // match-end insert, ip+k-2 like lz4
    logic ins_busy;
    logic [2:0] ins_pc;
    logic [POS_W-1:0] ins_pos;
    logic [31:0] ins_win;
    wire ins_we = ins_busy && (ins_pc == 3'd5);

    // relative to ip, wrap safe
    wire [POS_W-1:0] avail = wr_pos - ip; // bytes past ip
    wire [POS_W-1:0] to_cap = bs + BLOCK_SZ - ip; // bytes til block full
    wire [POS_W-1:0] to_end = (last_seen && avail < to_cap) ? avail : to_cap;
    wire end_known = last_seen || (avail >= to_cap);
    wire can_try = (to_cap >= POS_W'(MF_LIMIT)) && (avail >= POS_W'(MF_LIMIT));

    // LAST_LITS rule. avail not end, in_last can still come
    wire [POS_W-1:0] kx = POS_W'(k) + POS_W'(LAST_LITS);
    wire match_go = (kx < to_cap) && (kx < avail);
    wire match_stop = (kx >= to_cap) || last_seen;

    // table never resets, range check
    logic [HPOS_W-1:0] ht_prev;
    wire [15:0] cand_off = ip[15:0] - ht_prev;
    wire cand_ok = (cand_off != 16'd0) && (POS_W'(cand_off) <= MAX_OFF) && (POS_W'(cand_off) <= ip);

    // S_PRIME waits so no clash w S_SCAN0
    hash_table ht (
        .clk(clk),
        .data_in(ins_we ? ins_win : win),
        .current_pos(ins_we ? ins_pos[HPOS_W-1:0] : ip[HPOS_W-1:0]),
        .write_en((state == S_SCAN0) || ins_we),
        .previous_pos(ht_prev)
    );

    logic push;
    logic [7:0] push_data;
    logic push_ready;
    wire fire = push && push_ready; // byte actually left. gate every emit state on this

    logic size_ready;
    wire sz_fire = (state == S_BLKEND) && size_ready;

    function automatic logic [7:0] make_token(
        input logic [LEN_W-1:0] l,
        input logic [LEN_W-1:0] m
    );
        logic [3:0] hi, lo;
        hi = (l >= LEN_W'(15)) ? 4'd15 : l[3:0]; // lit count, match code
        lo = (m >= LEN_W'(15)) ? 4'd15 : m[3:0];
        return {hi, lo};
    endfunction

    wire state_t after_lits = final_seq ? S_BLKEND : S_EM_OFF0; // last seq just stops

    wire [LEN_W-1:0] cur_lit = LEN_W'(ip - anchor);
    wire [LEN_W-1:0] fin_lit = LEN_W'(ip - anchor + to_end);

    // who owns the ring ports right now. stalls keep pos
    always_comb begin
        r0_pos = '0;
        r1_pos = ins_busy ? ins_pos + POS_W'(ins_pc) : '0;
        case (state)
            S_PRIME: r0_pos = ip + POS_W'(pc);
            S_SCAN0: r0_pos = ip + POS_W'(4);
            S_MATCH0, S_MATCH1: begin
                r0_pos = ip + POS_W'(k);
                r1_pos = cand + POS_W'(k);
            end
            S_EM_LITS_ADDR, S_EM_LITS_PUSH: r0_pos = lit_base + POS_W'(j);
            default: ;
        endcase
    end

    // which byte are we spitting this cycle
    always_comb begin
        push = 1'b0;
        push_data = '0;
        case (state)
            S_EM_TOKEN: begin
                push = 1'b1;
                push_data = tok;
            end
            S_EM_LEN: begin
                push = 1'b1;
                push_data = (rem >= LEN_W'(255)) ? 8'd255 : rem[7:0];
            end
            S_EM_LITS_PUSH: begin
                push = 1'b1;
                push_data = r0_data;
            end
            S_EM_OFF0: begin
                push = 1'b1;
                push_data = off[7:0];
            end
            S_EM_OFF1: begin
                push = 1'b1;
                push_data = off[15:8];
            end
            default: ;
        endcase
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            // reset everything or --x-assign unique randomizes it and tests flake
            state <= S_CHECK;
            ip <= '0;
            anchor <= '0;
            bs <= '0;
            cand <= '0;
            k <= '0;
            win <= '0;
            win_ok <= 1'b0;
            pc <= '0;
            nb <= '0;
            tok <= '0;
            lit <= '0;
            lit_base <= '0;
            j <= '0;
            rem <= '0;
            off <= '0;
            mcode <= '0;
            final_seq <= 1'b0;
            seq_end <= '0;
            len_is_match <= 1'b0;
            csize <= '0;
            stream_done <= 1'b0;
            ins_busy <= 1'b0;
            ins_pc <= '0;
            ins_pos <= '0;
            ins_win <= '0;
        end else begin
            if (fire) csize <= csize + LEN_W'(1);

            // match-end insert
            if (ins_busy) begin
                if (ins_pc != 3'd0 && ins_pc != 3'd5) ins_win <= {r1_data, ins_win[31:8]};
                ins_pc <= ins_pc + 3'd1;
                if (ins_we) ins_busy <= 1'b0;
            end

            case (state)
                // everything that moves ip comes back here so the rule lives in one spot
                S_CHECK: begin
                    if (can_try) begin
                        pc <= '0;
                        state <= win_ok ? S_SCAN0 : S_PRIME;
                    end else if (end_known) begin
                        if (to_end == '0) begin
                            // ended on a block edge
                            stream_done <= 1'b1;
                            state <= S_DONE;
                        end else begin // trailing lits close the block
                            tok <= make_token(fin_lit, '0);
                            lit <= fin_lit;
                            lit_base <= anchor;
                            rem <= fin_lit - LEN_W'(15); // underflow doesn't matter
                            j <= '0;
                            final_seq <= 1'b1;
                            seq_end <= ip + to_end;
                            state <= S_EM_TOKEN;
                        end
                    end
                    // else wait
                end
                // insert overlaps, prime is ring0 only
                S_PRIME: begin
                    if (pc != 3'd0) win <= {r0_data, win[31:8]};
                    if (pc != 3'd4) pc <= pc + 3'd1; // hold at 4
                    if (pc == 3'd4 && !ins_busy) begin // table free for S_SCAN0
                        win_ok <= 1'b1;
                        state <= S_SCAN0;
                    end
                end
                // insert happens just by being here
                S_SCAN0:
                    state <= S_SCAN1;
                S_SCAN1: begin
                    nb <= r0_data;
                    if (cand_ok) begin
                        cand <= ip - POS_W'(cand_off);
                        k <= '0;
                        state <= S_MATCH0;
                    end else begin
                        ip <= ip + POS_W'(1);
                        win <= {r0_data, win[31:8]};
                        state <= S_CHECK;
                    end
                end
                S_MATCH0: begin
                    if (match_go) state <= S_MATCH1;
                    else if (match_stop) state <= S_MDONE;
                    // else wait
                end
                // k started at 0 so no 4 byte verify needed
                S_MATCH1: begin
                    if (r0_data == r1_data) begin
                        k <= k + LEN_W'(1);
                        state <= S_MATCH0;
                    end else begin
                        state <= S_MDONE;
                    end
                end
                S_MDONE: begin
                    if (k >= LEN_W'(MIN_MATCH)) begin
                        tok <= make_token(cur_lit, k - LEN_W'(MIN_MATCH));
                        lit <= cur_lit;
                        lit_base <= anchor;
                        rem <= cur_lit - LEN_W'(15);
                        j <= '0;
                        off <= 16'(ip - cand);
                        mcode <= k - LEN_W'(MIN_MATCH);
                        ip <= ip + POS_W'(k);
                        anchor <= ip + POS_W'(k);
                        win_ok <= 1'b0;
                        // ip+k+1 already in
                        ins_busy <= 1'b1;
                        ins_pc <= '0;
                        ins_pos <= ip + POS_W'(k) - POS_W'(2);
                        final_seq <= 1'b0;
                        state <= S_EM_TOKEN;
                    end else begin
                        ip <= ip + POS_W'(1);
                        win <= {nb, win[31:8]};
                        state <= S_CHECK;
                    end
                end
                S_EM_TOKEN: if (fire) begin
                    if (lit >= LEN_W'(15)) begin
                        len_is_match <= 1'b0;
                        state <= S_EM_LEN;
                    end else if (lit != '0)
                        state <= S_EM_LITS_ADDR;
                    else
                        state <= after_lits;
                end
                // same put_length loop for both lengths. len_is_match picks the way out
                S_EM_LEN: if (fire) begin
                    if (rem >= LEN_W'(255))
                        rem <= rem - LEN_W'(255);
                    else if (len_is_match)
                        state <= S_CHECK;
                    else
                        state <= S_EM_LITS_ADDR;
                end
                S_EM_LITS_ADDR: // spits nothing so no fire gate here
                    state <= S_EM_LITS_PUSH;
                S_EM_LITS_PUSH: if (fire) begin
                    j <= j + LEN_W'(1);
                    if ((j + LEN_W'(1)) == lit)
                        state <= after_lits;
                    else
                        state <= S_EM_LITS_ADDR;
                end
                S_EM_OFF0:
                    if (fire) state <= S_EM_OFF1;
                S_EM_OFF1: if (fire) begin
                    if (mcode >= LEN_W'(15)) begin
                        len_is_match <= 1'b1;
                        rem <= mcode - LEN_W'(15);
                        state <= S_EM_LEN;
                    end else begin
                        state <= S_CHECK;
                    end
                end
                S_BLKEND: if (sz_fire) begin
                    csize <= '0;
                    if (last_seen && seq_end == wr_pos) begin
                        stream_done <= 1'b1;
                        state <= S_DONE;
                    end else begin
                        bs <= seq_end;
                        anchor <= seq_end;
                        ip <= seq_end;
                        win_ok <= 1'b0;
                        state <= S_CHECK;
                    end
                end
                S_DONE: ; // nothing left to do
                default:
                    state <= S_CHECK;
            endcase
        end
    end

    // framing

    lz4_frame_out frame (
        .clk(clk),
        .rst_n(rst_n),
        .byte_valid(push),
        .byte_ready(push_ready),
        .byte_data(push_data),
        .size_valid(state == S_BLKEND),
        .size_ready(size_ready),
        .size_data(csize),
        .stream_done(stream_done),
        .out_valid(out_valid),
        .out_ready(out_ready),
        .out_data(out_data),
        .out_last(out_last)
    );

    // sim checks
`ifndef SYNTHESIS
    always_ff @(posedge clk) begin
        if (rst_n && state == S_MDONE && k >= LEN_W'(MIN_MATCH) &&
            ((ip - cand) == '0 || (ip - cand) > MAX_OFF))
            $error("lz4_top: bad match offset %0d at %0d", ip - cand, ip);
        if (rst_n && state == S_SCAN0 && ins_busy)
            $error("lz4_top: hash table insert collided with S_SCAN0 at %0d", ip);
    end
`endif

endmodule

`default_nettype wire
