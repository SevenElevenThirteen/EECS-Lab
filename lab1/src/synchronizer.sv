module Synchronizer (
    input  clk,
    input  async_in,
    output sync_out
);

  wire tmp;

  REGISTER #() reg1 (
    .d(async_in),
    .clk(clk),
    .q(tmp)
  );

  REGISTER #() reg2 (
    .d(tmp),
    .clk(clk),
    .q(sync_out)
  );

endmodule
