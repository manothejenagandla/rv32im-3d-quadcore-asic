// ============================================================================
// File: rv32im_regfile.sv
// Project: rv32im_3d_quadcore
// Description: 32 x 32-bit RISC-V integer register file with x0 hardwired to 0
//              and write-first internal forwarding (WB -> ID).
// ============================================================================

module rv32im_regfile (
  input  logic        clk,
  input  logic        rst_n,

  input  logic [4:0]  rs1_addr,
  output logic [31:0] rs1_data,

  input  logic [4:0]  rs2_addr,
  output logic [31:0] rs2_data,

  input  logic        rd_we,
  input  logic [4:0]  rd_addr,
  input  logic [31:0] rd_wdata
);

  logic [31:0] regs [1:31];

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      for (int i = 1; i < 32; i++) begin
        regs[i] <= 32'd0;
      end
    end else if (rd_we && (rd_addr != 5'd0)) begin
      regs[rd_addr] <= rd_wdata;
    end
  end

  always_comb begin
    if (rs1_addr == 5'd0) begin
      rs1_data = 32'd0;
    end else if (rd_we && (rd_addr == rs1_addr)) begin
      rs1_data = rd_wdata;
    end else begin
      rs1_data = regs[rs1_addr];
    end

    if (rs2_addr == 5'd0) begin
      rs2_data = 32'd0;
    end else if (rd_we && (rd_addr == rs2_addr)) begin
      rs2_data = rd_wdata;
    end else begin
      rs2_data = regs[rs2_addr];
    end
  end

endmodule
