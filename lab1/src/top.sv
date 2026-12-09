module top (
    input CLK100MHZ,
    input BTNU,  // up button for increase counter
    input BTNC,  // center button for reset
    output CA, CB, CC, CD, CE, CF, CG,  // seven segments
    output [7:0] AN
);

    wire btnu, btnc;
    GetButton adjust_btnu(
        .clk(CLK100MHZ),
        .async_in(BTNU),
        .flip(btnu)
    );
    GetButton adjust_btnc(
        .clk(CLK100MHZ),
        .async_in(BTNC),
        .flip(btnc)
    );

    wire en, rst;
    assign en = btnu;
    assign rst = btnc;

    wire [31: 0] digitsBCD;
    Counter cnt(
        .clk(CLK100MHZ),
        .rst(rst),
        .en(en),
        .out(digitsBCD)
    );

    wire [8 * 7 - 1: 0] digits;
    for (genvar i = 0; i < 8; i++) begin: translate
        SevenSegments decode(
            .in(digitsBCD[i * 4+: 4]),
            .out(digits[i * 7+: 7])
        );
    end

    wire [6: 0] seg;
    DisplayController display(
        .clk(CLK100MHZ),
        .in(digits),
        .seg(seg),
        .an(AN)
    );

    assign CA = seg[6];
    assign CB = seg[5];
    assign CC = seg[4];
    assign CD = seg[3];
    assign CE = seg[2];
    assign CF = seg[1];
    assign CG = seg[0];

endmodule

module GetButton (
    input clk,
    input async_in,
    output flip
);

    wire sync_out;
    Synchronizer sync(
        .clk(clk),
        .async_in(async_in),
        .sync_out(sync_out)
    );

    wire debounced_signal;
    Debouncer deb(
        .clk(clk),
        .glitchy_signal(sync_out),
        .debounced_signal(debounced_signal)
    );

    EdgeDetector det(
        .clk(clk),
        .serial_in(debounced_signal),
        .edge_detect_pulse(flip)
    );

endmodule
