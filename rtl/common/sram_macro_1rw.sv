// ============================================================================
// File: sram_macro_1rw.sv
// Project: rv32im_3d_quadcore
// Description: Synchronous 1-port (1RW) SRAM macro wrapper with byte-enable.
//              Define SYNTH_BLACKBOX during physical implementation to swap in
//              OpenRAM / Sky130 / GF180 foundry SRAM macros.
// ============================================================================

module sram_macro_1rw #(
  parameter int DEPTH  = 256,
  parameter int DATA_W = 128,
  parameter int BE_W   = (DATA_W >= 8) ? (DATA_W / 8) : 1,
  parameter int ADDR_W = (DEPTH > 1) ? $clog2(DEPTH) : 1
) (
  input  logic              clk,
  input  logic              en,
  input  logic              we,
  input  logic [BE_W-1:0]   be,
  input  logic [ADDR_W-1:0] addr,
  input  logic [DATA_W-1:0] wdata,
  output logic [DATA_W-1:0] rdata
);

`ifdef SYNTH_BLACKBOX
  // Hook for foundry / OpenRAM generated SRAM macro matching DEPTH x DATA_W.
  // Replace instance name with the generated macro wrapper for Sky130/GF180.
  sky130_sram_macro_stub #(
    .DEPTH  (DEPTH),
    .DATA_W (DATA_W),
    .BE_W   (BE_W),
    .ADDR_W (ADDR_W)
  ) u_macro (
    .clk   (clk),
    .en    (en),
    .we    (we),
    .be    (be),
    .addr  (addr),
    .wdata (wdata),
    .rdata (rdata)
  );
`else
  logic [DATA_W-1:0] mem [0:DEPTH-1];

`ifndef SYNTHESIS
  initial begin
    for (int i = 0; i < DEPTH; i++) begin
      mem[i] = '0;
    end
  end
`endif

  // Read-first synchronous 1RW SRAM behavior
  always_ff @(posedge clk) begin
    if (en) begin
      rdata <= mem[addr];
      if (we) begin
        if (DATA_W >= 8 && (BE_W * 8 == DATA_W)) begin
          for (int b = 0; b < BE_W; b++) begin
            if (be[b]) begin
              mem[addr][b*8 +: 8] <= wdata[b*8 +: 8];
            end
          end
        end else if (be[0]) begin
          mem[addr] <= wdata;
        end
      end
    end
  end
`endif

endmodule
