// -----------------------------------------------------------
// File: async_fifo.v
// Description: Production-Hardened Asynchronous FIFO (Cummings)
// Features:
//   - Internal async-assert, sync-deassert reset synchronizers
//   - wfull resets to 1'b1 to backpressure upstream during reset
//   - ASYNC_REG / SHREG_EXTRACT attributes on all CDC flops
//   - Supports ADDRSIZE >= 1 (Depth >= 2)
//   - Lint-clean explicit bit widths (Verilator / SpyGlass)
// -----------------------------------------------------------

module async_fifo #(
    parameter DATASIZE = 8,
    parameter ADDRSIZE = 4  // FIFO depth = 2^ADDRSIZE (must be >= 1)
)(
    input  wire                wclk, wrst_n, winc,
    input  wire [DATASIZE-1:0] wdata,
    output wire                wfull,

    input  wire                rclk, rrst_n, rinc,
    output wire [DATASIZE-1:0] rdata,
    output wire                rempty
);

    wire                wsrst_n, rsrst_n;
    wire [ADDRSIZE-1:0] waddr, raddr;
    wire [ADDRSIZE:0]   wptr, rptr, wq2_rptr, rq2_wptr;

    // Synchronize resets into their respective clock domains
    // Note: wrst_n and rrst_n should still be asserted together at the system level
    rst_sync u_wrst_sync (
        .clk    (wclk),
        .arst_n (wrst_n),
        .srst_n (wsrst_n)
    );

    rst_sync u_rrst_sync (
        .clk    (rclk),
        .arst_n (rrst_n),
        .srst_n (rsrst_n)
    );

    // Dual-Port RAM (FWFT combinational read; unused rclk removed)
    fifomem #(
        .DATASIZE (DATASIZE),
        .ADDRSIZE (ADDRSIZE)
    ) u_fifomem (
        .wclk   (wclk),
        .wclken (winc & ~wfull),
        .waddr  (waddr),
        .wdata  (wdata),
        .raddr  (raddr),
        .rdata  (rdata)
    );

    // Read-to-Write Pointer Synchronizer
    cdc_sync #(
        .WIDTH (ADDRSIZE + 1)
    ) u_sync_r2w (
        .clk   (wclk),
        .rst_n (wsrst_n),
        .din   (rptr),
        .dout  (wq2_rptr)
    );

    // Write-to-Read Pointer Synchronizer
    cdc_sync #(
        .WIDTH (ADDRSIZE + 1)
    ) u_sync_w2r (
        .clk   (rclk),
        .rst_n (rsrst_n),
        .din   (wptr),
        .dout  (rq2_wptr)
    );

    // Write Pointer & Full Generation
    wptr_full #(
        .ADDRSIZE (ADDRSIZE)
    ) u_wptr_full (
        .wclk     (wclk),
        .wrst_n   (wsrst_n),
        .winc     (winc),
        .wq2_rptr (wq2_rptr),
        .wfull    (wfull),
        .waddr    (waddr),
        .wptr     (wptr)
    );

    // Read Pointer & Empty Generation
    rptr_empty #(
        .ADDRSIZE (ADDRSIZE)
    ) u_rptr_empty (
        .rclk     (rclk),
        .rrst_n   (rsrst_n),
        .rinc     (rinc),
        .rq2_wptr (rq2_wptr),
        .rempty   (rempty),
        .raddr    (raddr),
        .rptr     (rptr)
    );

endmodule

(* keep_hierarchy *)
module rst_sync (
    input  wire clk,
    input  wire arst_n,
    output wire srst_n
);
    (* keep = "true", ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO" *) reg rst_ff1;
    (* keep = "true", ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO" *) reg rst_ff2;

    always @(posedge clk or negedge arst_n) begin
        if (!arst_n) begin
            rst_ff1 <= 1'b0;
            rst_ff2 <= 1'b0;
        end else begin
            rst_ff1 <= 1'b1;
            rst_ff2 <= rst_ff1;
        end
    end

    assign srst_n = rst_ff2;
endmodule

(* keep_hierarchy *)
module cdc_sync #(
    parameter WIDTH = 5
)(
    input  wire             clk,
    input  wire             rst_n,
    input  wire [WIDTH-1:0] din,
    output wire [WIDTH-1:0] dout
);
    (* keep = "true", ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO" *) reg [WIDTH-1:0] sync_ff1;
    (* keep = "true", ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO" *) reg [WIDTH-1:0] sync_ff2;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sync_ff1 <= {WIDTH{1'b0}};
            sync_ff2 <= {WIDTH{1'b0}};
        end else begin
            sync_ff1 <= din;
            sync_ff2 <= sync_ff1;
        end
    end

    assign dout = sync_ff2;
endmodule


module fifomem #(
    parameter DATASIZE = 8,
    parameter ADDRSIZE = 4
)(
    input  wire                wclk, wclken,
    input  wire [ADDRSIZE-1:0] waddr, raddr,
    input  wire [DATASIZE-1:0] wdata,
    output wire [DATASIZE-1:0] rdata
);
    localparam DEPTH = 1 << ADDRSIZE;
    reg [DATASIZE-1:0] mem [0:DEPTH-1];

    assign rdata = mem[raddr]; // FWFT combinational read (LUTRAM / FFs)

    always @(posedge wclk) begin
        if (wclken) begin
            mem[waddr] <= wdata;
        end
    end
endmodule


module wptr_full #(
    parameter ADDRSIZE = 4
)(
    input  wire                wclk, wrst_n, winc,
    input  wire [ADDRSIZE:0]   wq2_rptr,
    output reg                 wfull,
    output wire [ADDRSIZE-1:0] waddr,
    output reg  [ADDRSIZE:0]   wptr
);
    reg  [ADDRSIZE:0] wbin;
    wire [ADDRSIZE:0] wgray_next, wbin_next;
    wire              wfull_val;

    assign waddr      = wbin[ADDRSIZE-1:0];
    assign wbin_next  = wbin + {{ADDRSIZE{1'b0}}, (winc & ~wfull)};
    assign wgray_next = {1'b0, wbin_next[ADDRSIZE:1]} ^ wbin_next;

    always @(posedge wclk or negedge wrst_n) begin
        if (!wrst_n) begin
            wbin <= {(ADDRSIZE+1){1'b0}};
            wptr <= {(ADDRSIZE+1){1'b0}};
        end else begin
            wbin <= wbin_next;
            wptr <= wgray_next;
        end
    end

    // Handle both ADDRSIZE == 1 (depth 2) and ADDRSIZE >= 2
    generate
        if (ADDRSIZE == 1) begin : gen_full_depth2
            assign wfull_val = (wgray_next == ~wq2_rptr);
        end else begin : gen_full_standard
            assign wfull_val = (wgray_next == {~wq2_rptr[ADDRSIZE:ADDRSIZE-1], wq2_rptr[ADDRSIZE-2:0]});
        end
    endgenerate

    // Reset wfull to 1'b1 to backpressure upstream while in reset;
    // deasserts cleanly on the first wclk edge after reset release.
    always @(posedge wclk or negedge wrst_n) begin
        if (!wrst_n) wfull <= 1'b1;
        else         wfull <= wfull_val;
    end
endmodule


module rptr_empty #(
    parameter ADDRSIZE = 4
)(
    input  wire                rclk, rrst_n, rinc,
    input  wire [ADDRSIZE:0]   rq2_wptr,
    output reg                 rempty,
    output wire [ADDRSIZE-1:0] raddr,
    output reg  [ADDRSIZE:0]   rptr
);
    reg  [ADDRSIZE:0] rbin;
    wire [ADDRSIZE:0] rgray_next, rbin_next;
    wire              rempty_val;

    assign raddr      = rbin[ADDRSIZE-1:0];
    assign rbin_next  = rbin + {{ADDRSIZE{1'b0}}, (rinc & ~rempty)};
    assign rgray_next = {1'b0, rbin_next[ADDRSIZE:1]} ^ rbin_next;

    always @(posedge rclk or negedge rrst_n) begin
        if (!rrst_n) begin
            rbin <= {(ADDRSIZE+1){1'b0}};
            rptr <= {(ADDRSIZE+1){1'b0}};
        end else begin
            rbin <= rbin_next;
            rptr <= rgray_next;
        end
    end

    assign rempty_val = (rgray_next == rq2_wptr);

    always @(posedge rclk or negedge rrst_n) begin
        if (!rrst_n) rempty <= 1'b1;
        else         rempty <= rempty_val;
    end
endmodule
