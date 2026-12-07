// random push/pop vs queue. order + no loss, not timing
module tb_bram_fifo;

    localparam int DEPTH_LB = 3;
    localparam int DEPTH = 1 << DEPTH_LB;

    logic clk = 0, rst_n = 0;
    logic wr_valid = 0, wr_ready;
    logic [7:0] wr_data = '0;
    logic rd_valid, rd_ready = 0;
    logic [7:0] rd_data;
    logic [DEPTH_LB:0] count;

    logic [7:0] model [$];
    logic [7:0] next_val = 0;
    int pushed = 0, popped = 0, max_count = 0;
    logic do_rd, do_wr;
    logic [7:0] got;

    initial forever #5 clk = ~clk;

    bram_fifo #(.DEPTH_LB(DEPTH_LB), .DATA_W(8)) dut (.*);

    initial begin
        repeat (3) @(posedge clk);
        rst_n = 1;

        for (int cyc = 0; cyc < 20000; cyc++) begin
            // shift odds, hit full and empty
            int p_wr = (cyc / 2000) % 3 == 0 ? 80 : (cyc / 2000) % 3 == 1 ? 20 : 50;
            @(negedge clk);
            wr_valid = ($urandom_range(99) < p_wr);
            wr_data = next_val;
            rd_ready = ($urandom_range(99) < 100 - p_wr);
            // negedge, no race
            do_rd = rd_valid && rd_ready;
            do_wr = wr_valid && wr_ready;
            got = rd_data;
            @(posedge clk);

            if (do_rd) begin
                if (model.size() == 0) $fatal(1, "popped %h from a fifo that should be empty", got);
                if (got !== model[0]) $fatal(1, "pop %0d: got %h expected %h", popped, got, model[0]);
                void'(model.pop_front());
                popped++;
            end
            if (do_wr) begin
                model.push_back(wr_data);
                next_val++;
                pushed++;
            end
            if (model.size() > DEPTH) $fatal(1, "accepted more than %0d entries", DEPTH);
            if (int'(count) > max_count) max_count = int'(count);
        end

        // drain the rest
        @(negedge clk);
        wr_valid = 0;
        rd_ready = 1;
        for (int t = 0; t < 4 * DEPTH && model.size() != 0; t++) begin
            do_rd = rd_valid;
            got = rd_data;
            @(negedge clk);
            if (do_rd) begin
                if (got !== model[0]) $fatal(1, "drain: got %h expected %h", got, model[0]);
                void'(model.pop_front());
                popped++;
            end
        end
        if (model.size() != 0) $fatal(1, "%0d entries never came out", model.size());
        if (max_count != DEPTH) $fatal(1, "never filled up (max %0d), test is too weak", max_count);

        $display("tb_bram_fifo done. %0d pushed, %0d popped", pushed, popped);
        $finish;
    end

endmodule
