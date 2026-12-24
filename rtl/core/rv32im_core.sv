// ============================================================================
// File: rv32im_core.sv
// Project: rv32im_3d_quadcore
// Description: 6-stage pipelined 32-bit RV32IM processor core
//              Stages: IF1 -> IF2 -> ID -> EX -> MEM -> WB
//              Features:
//                - Full RV32I + RV32M (iterative mul/div)
//                - Full data forwarding (EX/MEM/WB -> EX) + load-use stall
//                - Synchronous request/response L1I & L1D interfaces
//                - FENCE, FENCE.I (1-cycle L1I flush), ECALL/EBREAK/MRET, CSRs
//                - Clean commit/retire trace ports for DV golden ISS checking
// ============================================================================

module rv32im_core
  import soc_pkg::*;
#(
  parameter logic [31:0] HART_ID = 32'd0
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic [31:0] boot_addr,

  // Instruction Cache (L1I) Interface
  output logic        ic_req_valid,
  output logic [31:0] ic_req_addr,
  input  logic        ic_req_ready,
  input  logic        ic_rsp_valid,
  input  logic [31:0] ic_rsp_data,
  output logic        ic_rsp_ready,
  output logic        ic_inv_req,
  input  logic        ic_inv_done,

  // Data Cache / MMIO Interface (L1D)
  output logic        dc_req_valid,
  output logic        dc_req_we,
  output logic [31:0] dc_req_addr,
  output logic [31:0] dc_req_wdata,
  output logic [3:0]  dc_req_be,
  input  logic        dc_req_ready,
  input  logic        dc_rsp_valid,
  input  logic [31:0] dc_rsp_rdata,

  // Status / Trap indicator
  output logic        halted_o,

  // Commit / Retire Trace Interface (for DV scoreboard & golden ISS)
  output logic        rvfi_valid,
  output logic [31:0] rvfi_pc,
  output logic [31:0] rvfi_insn,
  output logic        rvfi_rd_we,
  output logic [4:0]  rvfi_rd_addr,
  output logic [31:0] rvfi_rd_wdata,
  output logic        rvfi_mem_we,
  output logic        rvfi_mem_re,
  output logic [31:0] rvfi_mem_addr,
  output logic [31:0] rvfi_mem_wdata,
  output logic [3:0]  rvfi_mem_be,
  output logic        rvfi_trap
);

  // --------------------------------------------------------------------------
  // Pipeline Control & Redirect Signals
  // --------------------------------------------------------------------------
  logic        redirect_ex;
  logic [31:0] redirect_pc_ex;
  logic        redirect_mem;
  logic [31:0] redirect_pc_mem;
  logic        redirect;
  logic [31:0] redirect_pc;

  logic        stall_mem;
  logic        stall_ex;
  logic        stall_load_use;
  logic        stall_id;
  logic        if2_can_advance;

  logic        halted_q;
  assign halted_o = halted_q;

  // --------------------------------------------------------------------------
  // Stage 1: IF1 (PC Generation & L1I Fetch Launch)
  // --------------------------------------------------------------------------
  logic [31:0] pc_if1_q;
  logic        if_inflight_q;
  logic [31:0] if_inflight_pc_q;
  logic        if_kill_q;

  logic        if2_valid_q;
  logic [31:0] if2_pc_q;
  logic [31:0] if2_insn_q;

  // Fence.I redirect in MEM has priority over EX redirect
  assign redirect    = redirect_mem || redirect_ex;
  assign redirect_pc = redirect_mem ? redirect_pc_mem : redirect_pc_ex;

  // Can accept L1I response into IF2 (or discard if killed/redirected)
  always_comb begin
    if (if_kill_q || redirect) begin
      ic_rsp_ready = 1'b1;
    end else begin
      ic_rsp_ready = (!if2_valid_q || if2_can_advance);
    end
  end

  // Launch new L1I fetch whenever no kill/redirect and channel is free
  assign ic_req_valid = !halted_q && !redirect && !if_kill_q &&
                        (!if_inflight_q || (ic_rsp_valid && ic_rsp_ready));
  assign ic_req_addr  = pc_if1_q;

  // --------------------------------------------------------------------------
  // Stage 2: IF2 (Instruction Latch)
  // --------------------------------------------------------------------------
  logic        id_valid_q;
  logic [31:0] id_pc_q;
  logic [31:0] id_insn_q;

  assign if2_can_advance = !stall_id;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      pc_if1_q         <= boot_addr;
      if_inflight_q    <= 1'b0;
      if_inflight_pc_q <= 32'd0;
      if_kill_q        <= 1'b0;
      if2_valid_q      <= 1'b0;
      if2_pc_q         <= 32'd0;
      if2_insn_q       <= 32'h0000_0013; // NOP
    end else begin
      // Handle IF2 advancement
      if (redirect) begin
        if2_valid_q <= 1'b0;
      end else if (ic_rsp_valid && ic_rsp_ready && !if_kill_q) begin
        if2_valid_q <= 1'b1;
        if2_pc_q    <= if_inflight_pc_q;
        if2_insn_q  <= ic_rsp_data;
      end else if (if2_can_advance) begin
        if2_valid_q <= 1'b0;
      end

      // Handle PC & in-flight tracking
      if (redirect) begin
        pc_if1_q <= redirect_pc;
        if (if_inflight_q && !ic_rsp_valid) begin
          if_kill_q <= 1'b1;
        end else begin
          if_inflight_q <= 1'b0;
          if_kill_q     <= 1'b0;
        end
      end else begin
        // Completion of killed response
        if (if_kill_q && ic_rsp_valid) begin
          if_kill_q     <= 1'b0;
          if_inflight_q <= 1'b0;
        end else if (ic_req_valid && ic_req_ready) begin
          if_inflight_q    <= 1'b1;
          if_inflight_pc_q <= pc_if1_q;
          pc_if1_q         <= pc_if1_q + 32'd4;
        end else if (ic_rsp_valid && ic_rsp_ready) begin
          if_inflight_q <= 1'b0;
        end
      end
    end
  end

  // --------------------------------------------------------------------------
  // Stage 3: ID (Decode, Register Read, Immediate Gen, Hazard Detection)
  // --------------------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      id_valid_q <= 1'b0;
      id_pc_q    <= 32'd0;
      id_insn_q  <= 32'h0000_0013;
    end else if (redirect) begin
      id_valid_q <= 1'b0;
    end else if (!stall_id) begin
      id_valid_q <= if2_valid_q;
      id_pc_q    <= if2_pc_q;
      id_insn_q  <= if2_insn_q;
    end
  end

  logic [6:0]  id_opcode;
  logic [4:0]  id_rd, id_rs1, id_rs2;
  logic [2:0]  id_funct3;
  logic [6:0]  id_funct7;
  logic [11:0] id_csr_addr;

  assign id_opcode   = id_insn_q[6:0];
  assign id_rd       = id_insn_q[11:7];
  assign id_funct3   = id_insn_q[14:12];
  assign id_rs1      = id_insn_q[19:15];
  assign id_rs2      = id_insn_q[24:20];
  assign id_funct7   = id_insn_q[31:25];
  assign id_csr_addr = id_insn_q[31:20];

  // Immediates
  logic [31:0] id_imm_i, id_imm_s, id_imm_b, id_imm_u, id_imm_j, id_imm;
  assign id_imm_i = {{20{id_insn_q[31]}}, id_insn_q[31:20]};
  assign id_imm_s = {{20{id_insn_q[31]}}, id_insn_q[31:25], id_insn_q[11:7]};
  assign id_imm_b = {{19{id_insn_q[31]}}, id_insn_q[31], id_insn_q[7],
                     id_insn_q[30:25], id_insn_q[11:8], 1'b0};
  assign id_imm_u = {id_insn_q[31:12], 12'd0};
  assign id_imm_j = {{11{id_insn_q[31]}}, id_insn_q[31], id_insn_q[19:12],
                     id_insn_q[20], id_insn_q[30:21], 1'b0};

  // Control decode
  alu_op_e    id_alu_op;
  logic       id_alu_src_a_pc;
  logic       id_alu_src_b_imm;
  logic       id_uses_rs1, id_uses_rs2;
  logic       id_rd_we;
  logic       id_is_load, id_is_store, id_is_branch, id_is_jal, id_is_jalr;
  logic       id_is_muldiv;
  logic       id_is_fence_i;
  logic       id_is_csr;
  logic       id_is_ecall, id_is_ebreak, id_is_mret;
  logic       id_illegal;

  always_comb begin
    id_alu_op        = ALU_ADD;
    id_alu_src_a_pc  = 1'b0;
    id_alu_src_b_imm = 1'b0;
    id_imm           = id_imm_i;
    id_uses_rs1      = 1'b0;
    id_uses_rs2      = 1'b0;
    id_rd_we         = 1'b0;
    id_is_load       = 1'b0;
    id_is_store      = 1'b0;
    id_is_branch     = 1'b0;
    id_is_jal        = 1'b0;
    id_is_jalr       = 1'b0;
    id_is_muldiv     = 1'b0;
    id_is_fence_i    = 1'b0;
    id_is_csr        = 1'b0;
    id_is_ecall      = 1'b0;
    id_is_ebreak     = 1'b0;
    id_is_mret       = 1'b0;
    id_illegal       = 1'b0;

    case (id_opcode)
      OPC_LUI: begin
        id_alu_op        = ALU_PASS_B;
        id_alu_src_b_imm = 1'b1;
        id_imm           = id_imm_u;
        id_rd_we         = 1'b1;
      end

      OPC_AUIPC: begin
        id_alu_op        = ALU_ADD;
        id_alu_src_a_pc  = 1'b1;
        id_alu_src_b_imm = 1'b1;
        id_imm           = id_imm_u;
        id_rd_we         = 1'b1;
      end

      OPC_JAL: begin
        id_is_jal        = 1'b1;
        id_imm           = id_imm_j;
        id_rd_we         = 1'b1;
      end

      OPC_JALR: begin
        id_is_jalr       = 1'b1;
        id_uses_rs1      = 1'b1;
        id_imm           = id_imm_i;
        id_rd_we         = 1'b1;
      end

      OPC_BRANCH: begin
        id_is_branch     = 1'b1;
        id_uses_rs1      = 1'b1;
        id_uses_rs2      = 1'b1;
        id_imm           = id_imm_b;
      end

      OPC_LOAD: begin
        id_is_load       = 1'b1;
        id_alu_op        = ALU_ADD;
        id_alu_src_b_imm = 1'b1;
        id_uses_rs1      = 1'b1;
        id_imm           = id_imm_i;
        id_rd_we         = 1'b1;
      end

      OPC_STORE: begin
        id_is_store      = 1'b1;
        id_alu_op        = ALU_ADD;
        id_alu_src_b_imm = 1'b1;
        id_uses_rs1      = 1'b1;
        id_uses_rs2      = 1'b1;
        id_imm           = id_imm_s;
      end

      OPC_OP_IMM: begin
        id_alu_src_b_imm = 1'b1;
        id_uses_rs1      = 1'b1;
        id_imm           = id_imm_i;
        id_rd_we         = 1'b1;
        case (id_funct3)
          3'b000: id_alu_op = ALU_ADD;
          3'b010: id_alu_op = ALU_SLT;
          3'b011: id_alu_op = ALU_SLTU;
          3'b100: id_alu_op = ALU_XOR;
          3'b110: id_alu_op = ALU_OR;
          3'b111: id_alu_op = ALU_AND;
          3'b001: id_alu_op = ALU_SLL;
          3'b101: id_alu_op = id_funct7[5] ? ALU_SRA : ALU_SRL;
          default: id_illegal = 1'b1;
        endcase
      end

      OPC_OP: begin
        id_uses_rs1 = 1'b1;
        id_uses_rs2 = 1'b1;
        id_rd_we    = 1'b1;
        if (id_funct7 == 7'b0000001) begin
          id_is_muldiv = 1'b1;
        end else begin
          case (id_funct3)
            3'b000: id_alu_op = id_funct7[5] ? ALU_SUB : ALU_ADD;
            3'b001: id_alu_op = ALU_SLL;
            3'b010: id_alu_op = ALU_SLT;
            3'b011: id_alu_op = ALU_SLTU;
            3'b100: id_alu_op = ALU_XOR;
            3'b101: id_alu_op = id_funct7[5] ? ALU_SRA : ALU_SRL;
            3'b110: id_alu_op = ALU_OR;
            3'b111: id_alu_op = ALU_AND;
            default: id_illegal = 1'b1;
          endcase
        end
      end

      OPC_MISC_MEM: begin
        if (id_funct3 == 3'b001) begin
          id_is_fence_i = 1'b1;
        end
        // FENCE (funct3 == 000) is ordered by our blocking coherent L1D
      end

      OPC_SYSTEM: begin
        if (id_funct3 == 3'b000) begin
          if (id_insn_q[31:20] == 12'h000)      id_is_ecall  = 1'b1;
          else if (id_insn_q[31:20] == 12'h001) id_is_ebreak = 1'b1;
          else if (id_insn_q[31:20] == 12'h302) id_is_mret   = 1'b1;
          else                                  id_illegal   = 1'b1;
        end else begin
          id_is_csr   = 1'b1;
          id_rd_we    = 1'b1;
          id_uses_rs1 = !id_funct3[2];
        end
      end

      default: id_illegal = 1'b1;
    endcase
  end

  // Register file
  logic [31:0] id_rs1_data, id_rs2_data;
  logic        wb_valid_q;
  logic        wb_rd_we_q;
  logic [4:0]  wb_rd_addr_q;
  logic [31:0] wb_rd_wdata_q;

  rv32im_regfile u_regfile (
    .clk      (clk),
    .rst_n    (rst_n),
    .rs1_addr (id_rs1),
    .rs1_data (id_rs1_data),
    .rs2_addr (id_rs2),
    .rs2_data (id_rs2_data),
    .rd_we    (wb_valid_q && wb_rd_we_q),
    .rd_addr  (wb_rd_addr_q),
    .rd_wdata (wb_rd_wdata_q)
  );

  // --------------------------------------------------------------------------
  // Pipeline Register: ID -> EX
  // --------------------------------------------------------------------------
  logic        ex_valid_q;
  logic [31:0] ex_pc_q, ex_insn_q;
  logic [31:0] ex_rs1_data_q, ex_rs2_data_q, ex_imm_q;
  logic [4:0]  ex_rs1_q, ex_rs2_q, ex_rd_q;
  logic [2:0]  ex_funct3_q;
  logic [11:0] ex_csr_addr_q;
  alu_op_e     ex_alu_op_q;
  logic        ex_alu_src_a_pc_q, ex_alu_src_b_imm_q;
  logic        ex_rd_we_q;
  logic        ex_is_load_q, ex_is_store_q, ex_is_branch_q;
  logic        ex_is_jal_q, ex_is_jalr_q, ex_is_muldiv_q;
  logic        ex_is_fence_i_q, ex_is_csr_q;
  logic        ex_is_ecall_q, ex_is_ebreak_q, ex_is_mret_q, ex_illegal_q;

  // Load-use hazard detection
  assign stall_load_use = id_valid_q && ex_valid_q && ex_is_load_q && (ex_rd_q != 5'd0) &&
                          ((id_uses_rs1 && (id_rs1 == ex_rd_q)) ||
                           (id_uses_rs2 && (id_rs2 == ex_rd_q)));

  assign stall_id = stall_mem || stall_ex || stall_load_use;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ex_valid_q <= 1'b0;
      ex_pc_q    <= 32'd0;
      ex_insn_q  <= 32'h0000_0013;
      ex_rs1_data_q <= 32'd0;
      ex_rs2_data_q <= 32'd0;
      ex_imm_q      <= 32'd0;
      ex_rs1_q      <= 5'd0;
      ex_rs2_q      <= 5'd0;
      ex_rd_q       <= 5'd0;
      ex_funct3_q   <= 3'd0;
      ex_csr_addr_q <= 12'd0;
      ex_alu_op_q   <= ALU_ADD;
      ex_alu_src_a_pc_q  <= 1'b0;
      ex_alu_src_b_imm_q <= 1'b0;
      ex_rd_we_q         <= 1'b0;
      ex_is_load_q       <= 1'b0;
      ex_is_store_q      <= 1'b0;
      ex_is_branch_q     <= 1'b0;
      ex_is_jal_q        <= 1'b0;
      ex_is_jalr_q       <= 1'b0;
      ex_is_muldiv_q     <= 1'b0;
      ex_is_fence_i_q    <= 1'b0;
      ex_is_csr_q        <= 1'b0;
      ex_is_ecall_q      <= 1'b0;
      ex_is_ebreak_q     <= 1'b0;
      ex_is_mret_q       <= 1'b0;
      ex_illegal_q       <= 1'b0;
    end else if (redirect) begin
      ex_valid_q <= 1'b0;
    end else if (!stall_mem && !stall_ex) begin
      if (stall_load_use) begin
        ex_valid_q <= 1'b0;
      end else begin
        ex_valid_q         <= id_valid_q;
        ex_pc_q            <= id_pc_q;
        ex_insn_q          <= id_insn_q;
        ex_rs1_data_q      <= id_rs1_data;
        ex_rs2_data_q      <= id_rs2_data;
        ex_imm_q           <= id_imm;
        ex_rs1_q           <= id_rs1;
        ex_rs2_q           <= id_rs2;
        ex_rd_q            <= id_rd;
        ex_funct3_q        <= id_funct3;
        ex_csr_addr_q      <= id_csr_addr;
        ex_alu_op_q        <= id_alu_op;
        ex_alu_src_a_pc_q  <= id_alu_src_a_pc;
        ex_alu_src_b_imm_q <= id_alu_src_b_imm;
        ex_rd_we_q         <= id_rd_we;
        ex_is_load_q       <= id_is_load;
        ex_is_store_q      <= id_is_store;
        ex_is_branch_q     <= id_is_branch;
        ex_is_jal_q        <= id_is_jal;
        ex_is_jalr_q       <= id_is_jalr;
        ex_is_muldiv_q     <= id_is_muldiv;
        ex_is_fence_i_q    <= id_is_fence_i;
        ex_is_csr_q        <= id_is_csr;
        ex_is_ecall_q      <= id_is_ecall;
        ex_is_ebreak_q     <= id_is_ebreak;
        ex_is_mret_q       <= id_is_mret;
        ex_illegal_q       <= id_illegal;
      end
    end
  end

  // --------------------------------------------------------------------------
  // Stage 4: EX (Forwarding, ALU, Branch Resolve, MulDiv, CSRs)
  // --------------------------------------------------------------------------
  logic        mem_valid_q;
  logic        mem_rd_we_q;
  logic [4:0]  mem_rd_q;
  logic [31:0] mem_result_q;
  logic        mem_is_load_q;

  logic [31:0] fwd_rs1, fwd_rs2;
  always_comb begin
    // Forward rs1: MEM > WB > ID/EX register
    if (mem_valid_q && mem_rd_we_q && (mem_rd_q != 5'd0) &&
        !mem_is_load_q && (mem_rd_q == ex_rs1_q)) begin
      fwd_rs1 = mem_result_q;
    end else if (wb_valid_q && wb_rd_we_q && (wb_rd_addr_q != 5'd0) &&
                 (wb_rd_addr_q == ex_rs1_q)) begin
      fwd_rs1 = wb_rd_wdata_q;
    end else begin
      fwd_rs1 = ex_rs1_data_q;
    end

    // Forward rs2: MEM > WB > ID/EX register
    if (mem_valid_q && mem_rd_we_q && (mem_rd_q != 5'd0) &&
        !mem_is_load_q && (mem_rd_q == ex_rs2_q)) begin
      fwd_rs2 = mem_result_q;
    end else if (wb_valid_q && wb_rd_we_q && (wb_rd_addr_q != 5'd0) &&
                 (wb_rd_addr_q == ex_rs2_q)) begin
      fwd_rs2 = wb_rd_wdata_q;
    end else begin
      fwd_rs2 = ex_rs2_data_q;
    end
  end

  // ALU
  logic [31:0] alu_a, alu_b, alu_result;
  logic        br_taken;
  assign alu_a = ex_alu_src_a_pc_q  ? ex_pc_q  : fwd_rs1;
  assign alu_b = ex_alu_src_b_imm_q ? ex_imm_q : fwd_rs2;

  rv32im_alu u_alu (
    .op        (ex_alu_op_q),
    .a         (alu_a),
    .b         (alu_b),
    .result    (alu_result),
    .br_funct3 (ex_funct3_q),
    .br_taken  (br_taken)
  );

  // MulDiv (multi-cycle)
  logic        md_start;
  logic        md_busy;
  logic        md_done;
  logic [31:0] md_result;
  logic        md_started_q;
  logic        md_res_valid_q;
  logic [31:0] md_res_q;

  assign md_start = ex_valid_q && ex_is_muldiv_q && !md_started_q && !md_res_valid_q && !redirect_mem;

  rv32im_muldiv u_muldiv (
    .clk    (clk),
    .rst_n  (rst_n),
    .flush  (redirect_mem),
    .start  (md_start),
    .op     (muldiv_op_e'(ex_funct3_q)),
    .a      (fwd_rs1),
    .b      (fwd_rs2),
    .busy   (md_busy),
    .done   (md_done),
    .result (md_result)
  );

  always_ff @(posedge clk) begin
    if (!rst_n || redirect_mem) begin
      md_started_q   <= 1'b0;
      md_res_valid_q <= 1'b0;
      md_res_q       <= 32'd0;
    end else begin
      if (md_start) begin
        md_started_q <= 1'b1;
      end
      if (md_done) begin
        if (stall_mem) begin
          // Capture result while MEM stalls so it is never lost
          md_res_valid_q <= 1'b1;
          md_res_q       <= md_result;
        end else begin
          md_started_q   <= 1'b0;
          md_res_valid_q <= 1'b0;
        end
      end else if (md_res_valid_q && !stall_mem) begin
        md_started_q   <= 1'b0;
        md_res_valid_q <= 1'b0;
      end
    end
  end

  logic        md_complete;
  logic [31:0] md_final_res;
  assign md_complete  = md_done || md_res_valid_q;
  assign md_final_res = md_res_valid_q ? md_res_q : md_result;

  assign stall_ex = ex_valid_q && ex_is_muldiv_q && !md_complete;

  // CSR unit
  logic        ex_trap;
  logic [31:0] ex_trap_cause;
  logic [31:0] csr_wdata, csr_rdata;
  logic [31:0] mtvec_val, mepc_val;
  logic        ex_csr_en, ex_mret_en;

  assign ex_trap       = ex_valid_q && !stall_mem && !redirect_mem &&
                         (ex_is_ecall_q || ex_is_ebreak_q || ex_illegal_q);
  assign ex_trap_cause = ex_illegal_q   ? 32'd2 :
                         ex_is_ebreak_q ? 32'd3 :
                                          32'd11; // ECALL from M-mode
  assign ex_csr_en     = ex_valid_q && !stall_mem && !redirect_mem && ex_is_csr_q;
  assign ex_mret_en    = ex_valid_q && !stall_mem && !redirect_mem && ex_is_mret_q;
  assign csr_wdata     = ex_funct3_q[2] ? {27'd0, ex_rs1_q} : fwd_rs1;

  rv32im_csr #(
    .HART_ID (HART_ID)
  ) u_csr (
    .clk         (clk),
    .rst_n       (rst_n),
    .instret_inc (wb_valid_q),
    .csr_en      (ex_csr_en),
    .csr_addr    (ex_csr_addr_q),
    .csr_funct3  (ex_funct3_q),
    .csr_wdata   (csr_wdata),
    .csr_rdata   (csr_rdata),
    .trap_en     (ex_trap),
    .trap_pc     (ex_pc_q),
    .trap_cause  (ex_trap_cause),
    .mtvec_out   (mtvec_val),
    .mepc_out    (mepc_val),
    .mret_en     (ex_mret_en)
  );

  // Branch / jump / trap redirect calculation in EX
  always_comb begin
    redirect_ex    = 1'b0;
    redirect_pc_ex = 32'd0;
    if (ex_valid_q && !stall_mem && !stall_ex && !redirect_mem) begin
      if (ex_trap) begin
        if (mtvec_val != 32'd0) begin
          redirect_ex    = 1'b1;
          redirect_pc_ex = mtvec_val;
        end
        // If mtvec == 0, EBREAK/ECALL halts core cleanly for DV tests
      end else if (ex_is_mret_q) begin
        redirect_ex    = 1'b1;
        redirect_pc_ex = mepc_val;
      end else if (ex_is_jal_q) begin
        redirect_ex    = 1'b1;
        redirect_pc_ex = ex_pc_q + ex_imm_q;
      end else if (ex_is_jalr_q) begin
        redirect_ex    = 1'b1;
        redirect_pc_ex = (fwd_rs1 + ex_imm_q) & 32'hFFFF_FFFE;
      end else if (ex_is_branch_q && br_taken) begin
        redirect_ex    = 1'b1;
        redirect_pc_ex = ex_pc_q + ex_imm_q;
      end
    end
  end

  // Halt if ECALL/EBREAK with mtvec == 0
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      halted_q <= 1'b0;
    end else if (ex_trap && (ex_is_ecall_q || ex_is_ebreak_q) && (mtvec_val == 32'd0)) begin
      halted_q <= 1'b1;
    end
  end

  // Select EX result
  logic [31:0] ex_result;
  always_comb begin
    if (ex_is_jal_q || ex_is_jalr_q) begin
      ex_result = ex_pc_q + 32'd4;
    end else if (ex_is_muldiv_q) begin
      ex_result = md_final_res;
    end else if (ex_is_csr_q) begin
      ex_result = csr_rdata;
    end else begin
      ex_result = alu_result;
    end
  end

  // --------------------------------------------------------------------------
  // Stage 5: MEM (L1D Access, Sub-Word Align/Extend, FENCE.I)
  // --------------------------------------------------------------------------
  logic [31:0] mem_pc_q, mem_insn_q;
  logic [31:0] mem_rs2_data_q;
  logic [2:0]  mem_funct3_q;
  logic        mem_is_store_q;
  logic        mem_is_fence_i_q;
  logic        mem_trap_q;
  logic        mem_inflight_q;
  logic        mem_fence_i_started_q;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      mem_valid_q      <= 1'b0;
      mem_pc_q         <= 32'd0;
      mem_insn_q       <= 32'h0000_0013;
      mem_result_q     <= 32'd0;
      mem_rs2_data_q   <= 32'd0;
      mem_rd_q         <= 5'd0;
      mem_funct3_q     <= 3'd0;
      mem_rd_we_q      <= 1'b0;
      mem_is_load_q    <= 1'b0;
      mem_is_store_q   <= 1'b0;
      mem_is_fence_i_q <= 1'b0;
      mem_trap_q       <= 1'b0;
    end else if (redirect_mem) begin
      mem_valid_q <= 1'b0;
    end else if (!stall_mem) begin
      if (stall_ex) begin
        mem_valid_q <= 1'b0;
      end else begin
        mem_valid_q      <= ex_valid_q;
        mem_pc_q         <= ex_pc_q;
        mem_insn_q       <= ex_insn_q;
        mem_result_q     <= ex_result;
        mem_rs2_data_q   <= fwd_rs2;
        mem_rd_q         <= ex_rd_q;
        mem_funct3_q     <= ex_funct3_q;
        mem_rd_we_q      <= ex_rd_we_q;
        mem_is_load_q    <= ex_is_load_q;
        mem_is_store_q   <= ex_is_store_q;
        mem_is_fence_i_q <= ex_is_fence_i_q;
        mem_trap_q       <= ex_trap;
      end
    end
  end

  // Sub-word store lane alignment and byte enables
  logic [1:0]  mem_byte_off;
  logic [3:0]  store_be;
  logic [31:0] store_wdata;
  assign mem_byte_off = mem_result_q[1:0];

  always_comb begin
    store_be    = 4'b0000;
    store_wdata = 32'd0;
    case (mem_funct3_q[1:0])
      2'b00: begin // SB
        store_be    = 4'b0001 << mem_byte_off;
        store_wdata = mem_rs2_data_q << (mem_byte_off * 8);
      end
      2'b01: begin // SH
        store_be    = mem_byte_off[1] ? 4'b1100 : 4'b0011;
        store_wdata = mem_byte_off[1] ? {mem_rs2_data_q[15:0], 16'd0}
                                      : {16'd0, mem_rs2_data_q[15:0]};
      end
      2'b10: begin // SW
        store_be    = 4'b1111;
        store_wdata = mem_rs2_data_q;
      end
      default: begin
        store_be    = 4'b0000;
        store_wdata = 32'd0;
      end
    endcase
  end

  // Load data extraction & sign/zero extension
  logic [31:0] load_rdata_aligned;
  logic [31:0] load_word_shifted;
  assign load_word_shifted = dc_rsp_rdata >> (mem_byte_off * 8);

  always_comb begin
    case (mem_funct3_q)
      3'b000:  load_rdata_aligned = {{24{load_word_shifted[7]}},  load_word_shifted[7:0]};   // LB
      3'b001:  load_rdata_aligned = {{16{load_word_shifted[15]}}, load_word_shifted[15:0]};  // LH
      3'b010:  load_rdata_aligned = dc_rsp_rdata;                                            // LW
      3'b100:  load_rdata_aligned = {24'd0, load_word_shifted[7:0]};                         // LBU
      3'b101:  load_rdata_aligned = {16'd0, load_word_shifted[15:0]};                        // LHU
      default: load_rdata_aligned = dc_rsp_rdata;
    endcase
  end

  // Data cache request/response handshake
  logic mem_is_daccess;
  assign mem_is_daccess = mem_valid_q && (mem_is_load_q || mem_is_store_q);

  assign dc_req_valid = mem_is_daccess && !mem_inflight_q;
  assign dc_req_we    = mem_is_store_q;
  assign dc_req_addr  = {mem_result_q[31:2], 2'b00};
  assign dc_req_wdata = store_wdata;
  assign dc_req_be    = mem_is_store_q ? store_be : 4'b1111;

  // FENCE.I invalidation handshake
  assign ic_inv_req      = mem_valid_q && mem_is_fence_i_q && !mem_fence_i_started_q;
  assign redirect_mem    = mem_valid_q && mem_is_fence_i_q && ic_inv_done;
  assign redirect_pc_mem = mem_pc_q + 32'd4;

  assign stall_mem = (mem_is_daccess && !dc_rsp_valid) ||
                     (mem_valid_q && mem_is_fence_i_q && !ic_inv_done);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      mem_inflight_q        <= 1'b0;
      mem_fence_i_started_q <= 1'b0;
    end else begin
      if (dc_rsp_valid) begin
        mem_inflight_q <= 1'b0;
      end else if (dc_req_valid && dc_req_ready) begin
        mem_inflight_q <= 1'b1;
      end

      if (ic_inv_done) begin
        mem_fence_i_started_q <= 1'b0;
      end else if (ic_inv_req) begin
        mem_fence_i_started_q <= 1'b1;
      end
    end
  end

  // --------------------------------------------------------------------------
  // Stage 6: WB (Writeback & Retire Trace)
  // --------------------------------------------------------------------------
  logic [31:0] wb_pc_q, wb_insn_q;
  logic        wb_mem_we_q, wb_mem_re_q;
  logic [31:0] wb_mem_addr_q, wb_mem_wdata_q;
  logic [3:0]  wb_mem_be_q;
  logic        wb_trap_q;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      wb_valid_q     <= 1'b0;
      wb_pc_q        <= 32'd0;
      wb_insn_q      <= 32'h0000_0013;
      wb_rd_we_q     <= 1'b0;
      wb_rd_addr_q   <= 5'd0;
      wb_rd_wdata_q  <= 32'd0;
      wb_mem_we_q    <= 1'b0;
      wb_mem_re_q    <= 1'b0;
      wb_mem_addr_q  <= 32'd0;
      wb_mem_wdata_q <= 32'd0;
      wb_mem_be_q    <= 4'd0;
      wb_trap_q      <= 1'b0;
    end else if (!stall_mem || redirect_mem) begin
      wb_valid_q     <= mem_valid_q;
      wb_pc_q        <= mem_pc_q;
      wb_insn_q      <= mem_insn_q;
      wb_rd_we_q     <= mem_rd_we_q && (mem_rd_q != 5'd0) && !mem_trap_q;
      wb_rd_addr_q   <= mem_rd_q;
      wb_rd_wdata_q  <= mem_is_load_q ? load_rdata_aligned : mem_result_q;
      wb_mem_we_q    <= mem_is_store_q;
      wb_mem_re_q    <= mem_is_load_q;
      wb_mem_addr_q  <= mem_result_q;
      wb_mem_wdata_q <= store_wdata;
      wb_mem_be_q    <= store_be;
      wb_trap_q      <= mem_trap_q;
    end else begin
      wb_valid_q <= 1'b0;
    end
  end

  // Retire trace outputs
  assign rvfi_valid     = wb_valid_q;
  assign rvfi_pc        = wb_pc_q;
  assign rvfi_insn      = wb_insn_q;
  assign rvfi_rd_we     = wb_rd_we_q;
  assign rvfi_rd_addr   = wb_rd_addr_q;
  assign rvfi_rd_wdata  = wb_rd_wdata_q;
  assign rvfi_mem_we    = wb_mem_we_q;
  assign rvfi_mem_re    = wb_mem_re_q;
  assign rvfi_mem_addr  = wb_mem_addr_q;
  assign rvfi_mem_wdata = wb_mem_wdata_q;
  assign rvfi_mem_be    = wb_mem_be_q;
  assign rvfi_trap      = wb_trap_q;

endmodule
