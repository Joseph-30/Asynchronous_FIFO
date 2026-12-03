`timescale 1ns/1ps

module tb_async_fifo;

    localparam DATASIZE = 8;
    localparam ADDRSIZE = 4;
    localparam DEPTH    = 1 << ADDRSIZE;
    localparam QSIZE    = 1024;

    // DUT signals
    reg                 wclk = 0, wrst_n = 0, winc = 0;
    reg  [DATASIZE-1:0] wdata = 0;
    wire                wfull;

    reg                 rclk = 0, rrst_n = 0, rinc = 0;
    wire [DATASIZE-1:0] rdata;
    wire                rempty;

    // Dynamic clock half-periods (ns) — >= 10ns to give margin for Sky130 #1 unit delays
    real wclk_half = 10.0;
    real rclk_half = 10.0;

    always #(wclk_half) wclk = ~wclk;
    always #(rclk_half) rclk = ~rclk;

    // Circular-buffer scoreboard (replaces SV queue for Icarus Verilog)
    reg [DATASIZE-1:0] ref_mem [0:QSIZE-1];
    integer ref_head  = 0;
    integer ref_tail  = 0;
    integer ref_cnt   = 0;
    integer write_cnt = 0;
    integer read_cnt  = 0;
    integer err_cnt   = 0;

    // Gate-level DUT instantiation (no parameter overrides)
    async_fifo dut (
        .wclk   (wclk),
        .wrst_n (wrst_n),
        .winc   (winc),
        .wdata  (wdata),
        .wfull  (wfull),
        .rclk   (rclk),
        .rrst_n (rrst_n),
        .rinc   (rinc),
        .rdata  (rdata),
        .rempty (rempty)
    );

    // ---------------------------------------------------------
    // Reference Scoreboard
    // ---------------------------------------------------------
    always @(posedge wclk) begin
        if (wrst_n && winc && !wfull) begin
            ref_mem[ref_tail] = wdata;
            ref_tail = (ref_tail + 1) % QSIZE;
            ref_cnt  = ref_cnt + 1;
            write_cnt = write_cnt + 1;
        end
    end

    reg [DATASIZE-1:0] exp_data;
    always @(posedge rclk) begin
        if (rrst_n && rinc && !rempty) begin
            if (ref_cnt == 0) begin
                $display("ERROR [%0t] UNDERFLOW: Read 0x%0h when scoreboard is empty!", $time, rdata);
                err_cnt = err_cnt + 1;
            end else begin
                exp_data = ref_mem[ref_head];
                ref_head = (ref_head + 1) % QSIZE;
                ref_cnt  = ref_cnt - 1;
                if (rdata !== exp_data) begin
                    $display("ERROR [%0t] DATA MISMATCH: exp=0x%0h, got=0x%0h", $time, exp_data, rdata);
                    err_cnt = err_cnt + 1;
                end
                read_cnt = read_cnt + 1;
            end
        end
    end

    // ---------------------------------------------------------
    // Helper Tasks
    // ---------------------------------------------------------
    task apply_reset;
        input integer hold_ns;
        begin
            winc     = 0;
            rinc     = 0;
            wrst_n   = 0;
            rrst_n   = 0;
            ref_head = 0;
            ref_tail = 0;
            ref_cnt  = 0;

            #(hold_ns);

            if (wfull !== 1'b1) begin
                $display("ERROR [%0t] RESET FAIL: wfull should be 1 during reset, got %b", $time, wfull);
                err_cnt = err_cnt + 1;
            end
            if (rempty !== 1'b1) begin
                $display("ERROR [%0t] RESET FAIL: rempty should be 1 during reset, got %b", $time, rempty);
                err_cnt = err_cnt + 1;
            end

            wrst_n = 1;
            rrst_n = 1;

            repeat (6) @(posedge wclk);
            repeat (6) @(posedge rclk);
            #2;

            if (wfull !== 1'b0) begin
                $display("ERROR [%0t] RESET FAIL: wfull did not deassert after reset release", $time);
                err_cnt = err_cnt + 1;
            end
        end
    endtask

    task run_random_traffic;
        input [8*24-1:0] name;
        input real       w_half;
        input real       r_half;
        input integer    num_writes;
        integer sent;
        begin
            sent = 0;
            $display("[%0t] --- Starting %0s ---", $time, name);
            wclk_half = w_half;
            rclk_half = r_half;
            apply_reset(80);

            fork
                // Writer
                begin
                    while (sent < num_writes) begin
                        @(negedge wclk);
                        if (!wfull && (($random & 32'h7fffffff) % 100 < 70)) begin
                            winc  = 1'b1;
                            wdata = $random;
                            sent  = sent + 1;
                        end else begin
                            winc = 1'b0;
                        end
                    end
                    @(negedge wclk);
                    winc = 1'b0;
                end

                // Reader
                begin
                    while (sent < num_writes || ref_cnt > 0 || !rempty) begin
                        @(negedge rclk);
                        rinc = (!rempty && (($random & 32'h7fffffff) % 100 < 70));
                    end
                    @(negedge rclk);
                    rinc = 1'b0;
                end
            join

            repeat (6) @(posedge rclk);
            if (ref_cnt != 0 || !rempty) begin
                $display("ERROR [%0t] %0s FAIL: Scoreboard=%0d, rempty=%b", $time, name, ref_cnt, rempty);
                err_cnt = err_cnt + 1;
            end
        end
    endtask

    // Watchdog timeout
    initial begin
        #5_000_000;
        $display("ERROR [%0t] TIMEOUT: Simulation hung!", $time);
        $finish;
    end

    // ---------------------------------------------------------
    // Main Test Sequence
    // ---------------------------------------------------------
    integer i;
    initial begin
        // 1. Boundary test
        $display("[%0t] --- Starting Full/Empty Boundary Test ---", $time);
        apply_reset(80);

        for (i = 0; i < DEPTH; i = i + 1) begin
            @(negedge wclk);
            winc  = 1'b1;
            wdata = i[DATASIZE-1:0];
        end
        @(negedge wclk);
        winc = 1'b0;
        @(posedge wclk); #5;

        if (!wfull) begin
            $display("ERROR [%0t] BOUNDARY FAIL: wfull did not assert after %0d writes", $time, DEPTH);
            err_cnt = err_cnt + 1;
        end

        // Attempt overflow write (must be ignored)
        @(negedge wclk);
        winc  = 1'b1;
        wdata = 8'hEE;
        @(negedge wclk);
        winc  = 1'b0;

        // Wait for wptr sync, then drain
        repeat (5) @(posedge rclk);
        for (i = 0; i < DEPTH; i = i + 1) begin
            @(negedge rclk);
            rinc = 1'b1;
        end
        @(negedge rclk);
        rinc = 1'b0;
        @(posedge rclk); #5;

        if (!rempty) begin
            $display("ERROR [%0t] BOUNDARY FAIL: rempty did not assert after draining", $time);
            err_cnt = err_cnt + 1;
        end

        // 2. Clock ratio tests
        run_random_traffic("Fast Write / Slow Read", 10.0, 30.0, 200);
        run_random_traffic("Slow Write / Fast Read", 30.0, 10.0, 200);
        run_random_traffic("Near-Equal Async",       10.0, 10.3, 200);

        // 3. Mid-flight async reset recovery test
        $display("[%0t] --- Starting Mid-Flight Reset Recovery Test ---", $time);
        wclk_half = 10.0;
        rclk_half = 14.6;
        apply_reset(80);

        for (i = 0; i < DEPTH/2; i = i + 1) begin
            @(negedge wclk);
            winc  = 1'b1;
            wdata = 8'hA0 + i[DATASIZE-1:0];
        end
        #4.7;
        apply_reset(70);

        run_random_traffic("Post-Reset Recovery", 10.0, 14.6, 100);

        // Final verdict
        $display("=================================================");
        if (err_cnt == 0)
            $display("PASS: %0d writes, %0d reads verified, 0 errors.", write_cnt, read_cnt);
        else
            $display("FAIL: %0d errors detected.", err_cnt);
        $display("=================================================");
        $finish;
    end

endmodule
