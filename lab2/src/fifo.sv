module fifo #(
    parameter WIDTH = 8, // data bit-length
    parameter DEPTH = 32, // size
    parameter POINTER_WIDTH = $clog2(DEPTH)
) (
    input clk, rst,

    // Write side
    input wr_en,
    input [WIDTH-1:0] din,
    output full,

    // Read side
    input rd_en,
    output [WIDTH-1:0] dout,
    output empty
);

    wire [POINTER_WIDTH: 0] hd, tl;

    REGISTER_R #(
        .N(POINTER_WIDTH + 1)
    ) reg_hd (
        .q(hd), .d(hd + (rd_en && !empty)), .clk(clk), .rst(rst)
    );
    REGISTER_R #(
        .N(POINTER_WIDTH + 1)
    ) reg_tl (
        .q(tl), .d(tl + (wr_en && !full)), .clk(clk), .rst(rst)
    );

    wire [WIDTH - 1: 0] _q0, _d1; // useless
    SYNC_RAM_DP #(
        .DWIDTH(WIDTH),
        .AWIDTH(POINTER_WIDTH),
        .DEPTH(DEPTH)
    ) ram (
        .q0(_q0),  .d0(din), .addr0(tl[POINTER_WIDTH - 1: 0]), .we0(1'b1), .en0(wr_en && !full), 
        .q1(dout), .d1(_d1), .addr1(hd[POINTER_WIDTH - 1: 0]), .we1(1'b0), .en1(rd_en && !empty),
        .clk(clk)
    );

    assign full = (hd[POINTER_WIDTH] != tl[POINTER_WIDTH] && hd[POINTER_WIDTH - 1: 0] == tl[POINTER_WIDTH - 1: 0]);
    assign empty = (hd == tl);

endmodule