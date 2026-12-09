module EdgeDetector (
    input  clk,
    input  serial_in,
    output edge_detect_pulse
);

    wire first, second;

    REGISTER #() reg1 (
        .clk(clk),
        .d(serial_in),
        .q(first)
    );

    REGISTER #() reg2 (
        .clk(clk),
        .d(first),
        .q(second)
    );

    assign edge_detect_pulse = (first == 1 && second == 0);

endmodule
