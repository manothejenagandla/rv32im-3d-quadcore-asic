// ============================================================================
// File: rv32im_csr.sv
// Project: rv32im_3d_quadcore
// Description: Minimal Machine-mode CSR unit (mhartid, mcycle, minstret,
//              mstatus, mtvec, mepc, mcause) with trap/MRET support.
// ============================================================================

module rv32im_csr
  import soc_pkg::*;
#(
  parameter logic [31:0] HART_ID = 32'd0
) (
  input  logic        clk,
  input  logic        rst_n,

  input  logic        instret_inc,

  // CSR access from EX stage
  input  logic        csr_en,
  input  logic [11:0] csr_addr,
  input  logic [2:0]  csr_funct3, // [1:0]: 01=RW, 10=RS, 11=RC; [2]: imm
  input  logic [31:0] csr_wdata,  // rs1 value or zero-extended zimm
  output logic [31:0] csr_rdata,

  // Trap entry / return
  input  logic        trap_en,
  input  logic [31:0] trap_pc,
  input  logic [31:0] trap_cause,
  output logic [31:0] mtvec_out,
  output logic [31:0] mepc_out,
  input  logic        mret_en
);

  logic [31:0] mstatus_q;
  logic [31:0] mtvec_q;
  logic [31:0] mepc_q;
  logic [31:0] mcause_q;
  logic [63:0] mcycle_q;
  logic [63:0] minstret_q;

  logic [31:0] csr_new_val;
  logic        csr_write_en;

  always_comb begin
    case (csr_addr)
      CSR_MSTATUS:   csr_rdata = mstatus_q;
      CSR_MTVEC:     csr_rdata = mtvec_q;
      CSR_MEPC:      csr_rdata = mepc_q;
      CSR_MCAUSE:    csr_rdata = mcause_q;
      CSR_MCYCLE:    csr_rdata = mcycle_q[31:0];
      CSR_MCYCLEH:   csr_rdata = mcycle_q[63:32];
      CSR_MINSTRET:  csr_rdata = minstret_q[31:0];
      CSR_MINSTRETH: csr_rdata = minstret_q[63:32];
      CSR_MHARTID:   csr_rdata = HART_ID;
      default:       csr_rdata = 32'd0;
    endcase

    case (csr_funct3[1:0])
      2'b01:   csr_new_val = csr_wdata;               // CSRRW/I
      2'b10:   csr_new_val = csr_rdata | csr_wdata;   // CSRRS/I
      2'b11:   csr_new_val = csr_rdata & ~csr_wdata;  // CSRRC/I
      default: csr_new_val = csr_rdata;
    endcase

    // RISC-V spec: RS/RC with rs1/uimm == 0 does not write
    csr_write_en = csr_en && ((csr_funct3[1:0] == 2'b01) || (csr_wdata != 32'd0));
  end

  assign mtvec_out = mtvec_q;
  assign mepc_out  = mepc_q;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      mstatus_q  <= 32'h0000_1800; // MPP = M-mode
      mtvec_q    <= 32'd0;
      mepc_q     <= 32'd0;
      mcause_q   <= 32'd0;
      mcycle_q   <= 64'd0;
      minstret_q <= 64'd0;
    end else begin
      mcycle_q <= mcycle_q + 64'd1;
      if (instret_inc) begin
        minstret_q <= minstret_q + 64'd1;
      end

      if (trap_en) begin
        mepc_q   <= trap_pc;
        mcause_q <= trap_cause;
        // MPIE <= MIE, MIE <= 0, MPP <= 2'b11
        mstatus_q[7]     <= mstatus_q[3];
        mstatus_q[3]     <= 1'b0;
        mstatus_q[12:11] <= 2'b11;
      end else if (mret_en) begin
        // MIE <= MPIE, MPIE <= 1
        mstatus_q[3] <= mstatus_q[7];
        mstatus_q[7] <= 1'b1;
      end else if (csr_write_en) begin
        case (csr_addr)
          CSR_MSTATUS: mstatus_q <= csr_new_val;
          CSR_MTVEC:   mtvec_q   <= {csr_new_val[31:2], 2'b00};
          CSR_MEPC:    mepc_q    <= {csr_new_val[31:1], 1'b0};
          CSR_MCAUSE:  mcause_q  <= csr_new_val;
          default: ;
        endcase
      end
    end
  end

endmodule
