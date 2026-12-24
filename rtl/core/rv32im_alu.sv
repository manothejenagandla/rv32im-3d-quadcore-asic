// ============================================================================
// File: rv32im_alu.sv
// Project: rv32im_3d_quadcore
// Description: RV32I ALU and branch comparator.
// ============================================================================

module rv32im_alu
  import soc_pkg::*;
(
  input  alu_op_e     op,
  input  logic [31:0] a,
  input  logic [31:0] b,
  output logic [31:0] result,

  // Branch comparison outputs
  input  logic [2:0]  br_funct3,
  output logic        br_taken
);

  logic [31:0] sum_sub;
  logic        slt_s;
  logic        slt_u;
  logic        eq;

  always_comb begin
    sum_sub = (op == ALU_SUB) ? (a - b) : (a + b);
    slt_s   = ($signed(a) < $signed(b));
    slt_u   = (a < b);
    eq      = (a == b);

    case (op)
      ALU_ADD:    result = sum_sub;
      ALU_SUB:    result = sum_sub;
      ALU_SLL:    result = a << b[4:0];
      ALU_SLT:    result = {31'd0, slt_s};
      ALU_SLTU:   result = {31'd0, slt_u};
      ALU_XOR:    result = a ^ b;
      ALU_SRL:    result = a >> b[4:0];
      ALU_SRA:    result = $unsigned($signed(a) >>> b[4:0]);
      ALU_OR:     result = a | b;
      ALU_AND:    result = a & b;
      ALU_PASS_B: result = b;
      default:    result = 32'd0;
    endcase

    case (br_funct3)
      3'b000:  br_taken = eq;      // BEQ
      3'b001:  br_taken = !eq;     // BNE
      3'b100:  br_taken = slt_s;   // BLT
      3'b101:  br_taken = !slt_s;  // BGE
      3'b110:  br_taken = slt_u;   // BLTU
      3'b111:  br_taken = !slt_u;  // BGEU
      default: br_taken = 1'b0;
    endcase
  end

endmodule
