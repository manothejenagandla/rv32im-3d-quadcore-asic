// ============================================================================
// File: rv32im_muldiv.sv
// Project: rv32im_3d_quadcore
// Description: Iterative RV32M multiplier/divider unit with exact RISC-V
//              corner-case handling (divide by zero, INT32_MIN / -1).
//              Short combinational depth per cycle for high-Fmax structure.
// ============================================================================

module rv32im_muldiv
  import soc_pkg::*;
(
  input  logic        clk,
  input  logic        rst_n,
  input  logic        flush,

  input  logic        start,
  input  muldiv_op_e  op,
  input  logic [31:0] a,
  input  logic [31:0] b,

  output logic        busy,
  output logic        done,
  output logic [31:0] result
);

  typedef enum logic [1:0] {
    MD_IDLE = 2'd0,
    MD_MUL_RUN = 2'd1,
    MD_DIV_RUN = 2'd2,
    MD_FIN  = 2'd3
  } md_state_e;

  md_state_e   state;
  muldiv_op_e  op_q;
  logic [5:0]  cnt;
  logic        neg_res_q;
  logic        neg_rem_q;
  logic        special_q;
  logic [31:0] special_res_q;

  // Multiplier registers (64-bit product accumulator = {hi, lo})
  logic [31:0] hi_q;
  logic [31:0] lo_q;
  logic [31:0] mcand_q;

  // Divider registers
  logic [32:0] rem_q;
  logic [31:0] quot_q;
  logic [31:0] div_q;

  // Combinational sign-abs decode for start
  logic        is_div_op;
  logic        a_is_signed, b_is_signed;
  logic        neg_a, neg_b;
  logic [31:0] abs_a, abs_b;
  logic        div_by_zero, div_overflow;

  always_comb begin
    is_div_op   = op[2]; // DIV=100, DIVU=101, REM=110, REMU=111
    a_is_signed = (op == MD_MUL) || (op == MD_MULH) || (op == MD_MULHSU) ||
                  (op == MD_DIV) || (op == MD_REM);
    b_is_signed = (op == MD_MUL) || (op == MD_MULH) ||
                  (op == MD_DIV) || (op == MD_REM);
    neg_a = a_is_signed && a[31];
    neg_b = b_is_signed && b[31];
    abs_a = neg_a ? (~a + 32'd1) : a;
    abs_b = neg_b ? (~b + 32'd1) : b;

    div_by_zero  = is_div_op && (b == 32'd0);
    div_overflow = (op == MD_DIV || op == MD_REM) &&
                   (a == 32'h8000_0000) && (b == 32'hFFFF_FFFF);
  end

  // Iterative step helpers
  logic [32:0] mul_sum;
  logic [32:0] rem_shift;
  logic        rem_ge_div;
  logic [63:0] full_prod;
  logic [31:0] q_signed, r_signed;

  always_comb begin
    mul_sum    = {1'b0, hi_q} + (lo_q[0] ? {1'b0, mcand_q} : 33'd0);
    rem_shift  = {rem_q[31:0], quot_q[31]};
    rem_ge_div = (rem_shift >= {1'b0, div_q});

    full_prod  = neg_res_q ? (~{hi_q, lo_q} + 64'd1) : {hi_q, lo_q};
    q_signed   = neg_res_q ? (~quot_q + 32'd1)       : quot_q;
    r_signed   = neg_rem_q ? (~rem_q[31:0] + 32'd1)  : rem_q[31:0];

    busy   = (state != MD_IDLE) && (state != MD_FIN);
    done   = (state == MD_FIN);
    result = 32'd0;

    if (state == MD_FIN) begin
      if (special_q) begin
        result = special_res_q;
      end else begin
        case (op_q)
          MD_MUL:    result = full_prod[31:0];
          MD_MULH:   result = full_prod[63:32];
          MD_MULHSU: result = full_prod[63:32];
          MD_MULHU:  result = full_prod[63:32];
          MD_DIV:    result = q_signed;
          MD_DIVU:   result = quot_q;
          MD_REM:    result = r_signed;
          MD_REMU:   result = rem_q[31:0];
          default:   result = 32'd0;
        endcase
      end
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n || flush) begin
      state         <= MD_IDLE;
      op_q          <= MD_MUL;
      cnt           <= 6'd0;
      neg_res_q     <= 1'b0;
      neg_rem_q     <= 1'b0;
      special_q     <= 1'b0;
      special_res_q <= 32'd0;
      hi_q          <= 32'd0;
      lo_q          <= 32'd0;
      mcand_q       <= 32'd0;
      rem_q         <= 33'd0;
      quot_q        <= 32'd0;
      div_q         <= 32'd0;
    end else begin
      case (state)
        MD_IDLE: begin
          if (start) begin
            op_q      <= op;
            neg_res_q <= neg_a ^ neg_b;
            neg_rem_q <= neg_a;
            cnt       <= 6'd32;

            if (div_by_zero) begin
              special_q     <= 1'b1;
              special_res_q <= (op == MD_DIV || op == MD_DIVU) ? 32'hFFFF_FFFF : a;
              state         <= MD_FIN;
            end else if (div_overflow) begin
              special_q     <= 1'b1;
              special_res_q <= (op == MD_DIV) ? 32'h8000_0000 : 32'd0;
              state         <= MD_FIN;
            end else begin
              special_q <= 1'b0;
              if (is_div_op) begin
                rem_q  <= 33'd0;
                quot_q <= abs_a;
                div_q  <= abs_b;
                state  <= MD_DIV_RUN;
              end else begin
                hi_q    <= 32'd0;
                lo_q    <= abs_a;
                mcand_q <= abs_b;
                state   <= MD_MUL_RUN;
              end
            end
          end
        end

        MD_MUL_RUN: begin
          {hi_q, lo_q} <= {mul_sum, lo_q[31:1]};
          cnt          <= cnt - 6'd1;
          if (cnt == 6'd1) begin
            state <= MD_FIN;
          end
        end

        MD_DIV_RUN: begin
          if (rem_ge_div) begin
            rem_q  <= rem_shift - {1'b0, div_q};
            quot_q <= {quot_q[30:0], 1'b1};
          end else begin
            rem_q  <= rem_shift;
            quot_q <= {quot_q[30:0], 1'b0};
          end
          cnt <= cnt - 6'd1;
          if (cnt == 6'd1) begin
            state <= MD_FIN;
          end
        end

        MD_FIN: begin
          state <= MD_IDLE;
        end

        default: state <= MD_IDLE;
      endcase
    end
  end

endmodule
