// ============================================================================
// File: d2d_tsv_link.sv
// Project: rv32im_3d_quadcore
// Description: Registered elastic valid/ready pipeline stage modeling a
//              vertical 3D TSV / hybrid-bonding die-to-die (D2D) link.
//              LATENCY_STAGES = 0 => pure wire bypass
//              LATENCY_STAGES >= 1 => chain of registered valid/ready slices
//
//              Uses pure scalar inter-stage wires (no shared rdy[]/vld[] array)
//              so Verilator sees the exact acyclic ready chain with zero
//              false UNOPTFLAT circular-dependency warnings.
// ============================================================================

module d2d_tsv_link #(
  parameter int DATA_W         = 160,
  parameter int LATENCY_STAGES = 1
) (
  input  logic              clk,
  input  logic              rst_n,

  input  logic              s_valid,
  output logic              s_ready,
  input  logic [DATA_W-1:0] s_data,

  output logic              m_valid,
  input  logic              m_ready,
  output logic [DATA_W-1:0] m_data
);

  generate
    if (LATENCY_STAGES == 0) begin : gen_bypass
      assign m_valid = s_valid;
      assign s_ready = m_ready;
      assign m_data  = s_data;
    end else if (LATENCY_STAGES == 1) begin : gen_single
      logic              full_q;
      logic [DATA_W-1:0] data_q;

      // Skid-free forward-registered slice (ready when empty or draining)
      assign s_ready = !full_q || m_ready;
      assign m_valid = full_q;
      assign m_data  = data_q;

      always_ff @(posedge clk) begin
        if (!rst_n) begin
          full_q <= 1'b0;
          data_q <= '0;
        end else if (s_ready) begin
          full_q <= s_valid;
          if (s_valid) begin
            data_q <= s_data;
          end
        end
      end
    end else begin : gen_chain
      // Explicit scalar wires between head slice and remaining chain
      logic              mid_valid;
      logic              mid_ready;
      logic [DATA_W-1:0] mid_data;

      d2d_tsv_link #(
        .DATA_W         (DATA_W),
        .LATENCY_STAGES (1)
      ) u_head (
        .clk     (clk),
        .rst_n   (rst_n),
        .s_valid (s_valid),
        .s_ready (s_ready),
        .s_data  (s_data),
        .m_valid (mid_valid),
        .m_ready (mid_ready),
        .m_data  (mid_data)
      );

      d2d_tsv_link #(
        .DATA_W         (DATA_W),
        .LATENCY_STAGES (LATENCY_STAGES - 1)
      ) u_tail (
        .clk     (clk),
        .rst_n   (rst_n),
        .s_valid (mid_valid),
        .s_ready (mid_ready),
        .s_data  (mid_data),
        .m_valid (m_valid),
        .m_ready (m_ready),
        .m_data  (m_data)
      );
    end
  endgenerate

endmodule
