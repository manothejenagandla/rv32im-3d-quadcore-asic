// ============================================================================
// File: l1i_cache.sv
// Project: rv32im_3d_quadcore
// Description: Parameterized private L1 Instruction Cache (default 8 KB,
//              direct-mapped, 16-byte lines, synchronous 1RW SRAM macros).
//              Supports 1-CPI streaming hits and 1-cycle FENCE.I invalidation.
// ============================================================================

module l1i_cache
  import soc_pkg::*;
#(
  parameter int CACHE_BYTES = 8192,
  parameter int LINE_B      = LINE_BYTES,
  parameter int SETS        = CACHE_BYTES / LINE_B,
  parameter int IDX_W       = (SETS > 1) ? $clog2(SETS) : 1,
  parameter int OFF_W       = $clog2(LINE_B),
  parameter int TAG_W       = XLEN - IDX_W - OFF_W
) (
  input  logic                   clk,
  input  logic                   rst_n,

  // Core Fetch Interface
  input  logic                   ic_req_valid,
  input  logic [31:0]            ic_req_addr,
  output logic                   ic_req_ready,
  output logic                   ic_rsp_valid,
  output logic [31:0]            ic_rsp_data,
  input  logic                   ic_rsp_ready,

  // FENCE.I Flush Interface
  input  logic                   ic_inv_req,
  output logic                   ic_inv_done,

  // L1I -> D2D Request Channel (REQ_IC_FETCH)
  output logic                   d2d_req_valid,
  output logic [LINE_ADDR_W-1:0] d2d_req_addr,
  input  logic                   d2d_req_ready,

  // D2D -> L1I Response Channel (RSP_IC_DATA)
  input  logic                   d2d_rsp_valid,
  input  logic [LINE_BITS-1:0]   d2d_rsp_data,
  output logic                   d2d_rsp_ready
);

  typedef enum logic [2:0] {
    IC_IDLE      = 3'd0,
    IC_LOOKUP    = 3'd1,
    IC_MISS_REQ  = 3'd2,
    IC_MISS_WAIT = 3'd3,
    IC_RESP      = 3'd4
  } ic_state_e;

  ic_state_e state_q;

  logic [SETS-1:0]      valid_q;
  logic [31:0]          req_addr_q;
  logic [LINE_BITS-1:0] refill_data_q;
  logic                 ic_inv_done_q;
  logic                 inv_pending_q;

  logic [IDX_W-1:0] req_idx;
  logic [TAG_W-1:0] req_tag;
  logic [1:0]       req_word_off;

  assign req_idx      = req_addr_q[OFF_W +: IDX_W];
  assign req_tag      = req_addr_q[31 -: TAG_W];
  assign req_word_off = req_addr_q[3:2];

  // SRAM Signals
  logic                 sram_en;
  logic                 sram_we;
  logic [IDX_W-1:0]     sram_addr;
  logic [TAG_W-1:0]     tag_rdata;
  logic [LINE_BITS-1:0] data_rdata;

  sram_macro_1rw #(
    .DEPTH  (SETS),
    .DATA_W (TAG_W),
    .BE_W   (1)
  ) u_tag_sram (
    .clk   (clk),
    .en    (sram_en),
    .we    (sram_we),
    .be    (1'b1),
    .addr  (sram_addr),
    .wdata (req_tag),
    .rdata (tag_rdata)
  );

  sram_macro_1rw #(
    .DEPTH  (SETS),
    .DATA_W (LINE_BITS)
  ) u_data_sram (
    .clk   (clk),
    .en    (sram_en),
    .we    (sram_we),
    .be    ({LINE_B{1'b1}}),
    .addr  (sram_addr),
    .wdata (d2d_rsp_data),
    .rdata (data_rdata)
  );

  logic hit;
  assign hit = valid_q[req_idx] && (tag_rdata == req_tag);

  assign ic_inv_done   = ic_inv_done_q;
  assign d2d_req_valid = (state_q == IC_MISS_REQ);
  assign d2d_req_addr  = req_addr_q[31:OFF_W];
  assign d2d_rsp_ready = (state_q == IC_MISS_WAIT);

  // Combinational SRAM & handshake control
  always_comb begin
    sram_en      = 1'b0;
    sram_we      = 1'b0;
    sram_addr    = ic_req_addr[OFF_W +: IDX_W];
    ic_req_ready = 1'b0;
    ic_rsp_valid = 1'b0;
    ic_rsp_data  = 32'd0;

    case (state_q)
      IC_IDLE: begin
        if (!ic_inv_req && !inv_pending_q) begin
          ic_req_ready = 1'b1;
          if (ic_req_valid) begin
            sram_en   = 1'b1;
            sram_addr = ic_req_addr[OFF_W +: IDX_W];
          end
        end
      end

      IC_LOOKUP: begin
        if (hit) begin
          ic_rsp_valid = 1'b1;
          ic_rsp_data  = data_rdata[req_word_off*32 +: 32];
          if (ic_rsp_ready && !ic_inv_req && !inv_pending_q) begin
            ic_req_ready = 1'b1;
            if (ic_req_valid) begin
              sram_en   = 1'b1;
              sram_addr = ic_req_addr[OFF_W +: IDX_W];
            end
          end
        end
      end

      IC_MISS_WAIT: begin
        if (d2d_rsp_valid) begin
          sram_en   = 1'b1;
          sram_we   = 1'b1;
          sram_addr = req_idx;
        end
      end

      IC_RESP: begin
        ic_rsp_valid = 1'b1;
        ic_rsp_data  = refill_data_q[req_word_off*32 +: 32];
      end

      default: ;
    endcase
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      state_q       <= IC_IDLE;
      valid_q       <= '0;
      req_addr_q    <= 32'd0;
      refill_data_q <= '0;
      ic_inv_done_q <= 1'b0;
      inv_pending_q <= 1'b0;
    end else begin
      ic_inv_done_q <= 1'b0;
      if (ic_inv_req) begin
        inv_pending_q <= 1'b1;
      end

      case (state_q)
        IC_IDLE: begin
          if (ic_inv_req || inv_pending_q) begin
            valid_q       <= '0;
            ic_inv_done_q <= 1'b1;
            inv_pending_q <= 1'b0;
          end else if (ic_req_valid && ic_req_ready) begin
            req_addr_q <= ic_req_addr;
            state_q    <= IC_LOOKUP;
          end
        end

        IC_LOOKUP: begin
          if (hit) begin
            if (ic_rsp_ready) begin
              if (ic_inv_req || inv_pending_q) begin
                valid_q       <= '0;
                ic_inv_done_q <= 1'b1;
                inv_pending_q <= 1'b0;
                state_q       <= IC_IDLE;
              end else if (ic_req_valid && ic_req_ready) begin
                req_addr_q <= ic_req_addr;
                state_q    <= IC_LOOKUP;
              end else begin
                state_q <= IC_IDLE;
              end
            end
          end else begin
            state_q <= IC_MISS_REQ;
          end
        end

        IC_MISS_REQ: begin
          if (d2d_req_ready) begin
            state_q <= IC_MISS_WAIT;
          end
        end

        IC_MISS_WAIT: begin
          if (d2d_rsp_valid) begin
            valid_q[req_idx] <= 1'b1;
            refill_data_q    <= d2d_rsp_data;
            state_q          <= IC_RESP;
          end
        end

        IC_RESP: begin
          if (ic_rsp_ready) begin
            if (ic_inv_req || inv_pending_q) begin
              valid_q       <= '0;
              ic_inv_done_q <= 1'b1;
              inv_pending_q <= 1'b0;
            end
            state_q <= IC_IDLE;
          end
        end

        default: state_q <= IC_IDLE;
      endcase
    end
  end

endmodule
