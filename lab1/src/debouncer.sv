module Debouncer #(
    parameter SAMPLE_CNT_MAX     = 10,
    parameter PULSE_CNT_MAX      = 4,
    parameter WRAPPING_CNT_WIDTH = $clog2(SAMPLE_CNT_MAX),
    parameter SAT_CNT_WIDTH      = $clog2(PULSE_CNT_MAX) + 1
) (
    input  clk,
    input  glitchy_signal,
    output debounced_signal
);

    wire [WRAPPING_CNT_WIDTH - 1: 0] wrap_cnt;
    REGISTER #(
        .N(WRAPPING_CNT_WIDTH)
    ) wrap (
        .clk(clk),
        .d((wrap_cnt == SAMPLE_CNT_MAX) ? WRAPPING_CNT_WIDTH'(0) : (wrap_cnt + 1)),
        .q(wrap_cnt)
    );

    wire [SAT_CNT_WIDTH - 1: 0] sat_cnt;
    REGISTER_R_CE #(
        .N(SAT_CNT_WIDTH)
    ) sat (
        .clk(clk),
        .rst(!glitchy_signal),
        .ce((wrap_cnt == SAMPLE_CNT_MAX) & glitchy_signal),
        .d((sat_cnt == PULSE_CNT_MAX) ? sat_cnt : (sat_cnt + 1)),
        .q(sat_cnt)
    );

    assign debounced_signal = (sat_cnt == PULSE_CNT_MAX);

endmodule
