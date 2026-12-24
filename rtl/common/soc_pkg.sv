// ============================================================================
// File: soc_pkg.sv
// Project: rv32im_3d_quadcore
// Description: Shared parameters, RV32IM opcodes, and MSI D2D protocol codes.
//              Kept flat/enum-based for broad Yosys, Verilator, and Icarus compat.
// ============================================================================

package soc_pkg;

  // --------------------------------------------------------------------------
  // Global Architectural Parameters
  // --------------------------------------------------------------------------
  localparam int XLEN        = 32;
  localparam int NUM_CORES   = 4;
  localparam int CORE_ID_W   = 2;

  // Cache line geometry (16 B = 4 x 32-bit words = 128-bit single-beat TSV)
  localparam int LINE_BYTES  = 16;
  localparam int LINE_WORDS  = LINE_BYTES / 4;
  localparam int LINE_BITS   = LINE_BYTES * 8;
  localparam int OFFSET_BITS = 4;                  // $clog2(LINE_BYTES)
  localparam int LINE_ADDR_W = XLEN - OFFSET_BITS; // 28-bit line address [31:4]

  // Default memory map
  localparam logic [31:0] MMIO_BASE_MASK = 32'hF000_0000;
  localparam logic [31:0] MMIO_BASE_VAL  = 32'hF000_0000;

  // --------------------------------------------------------------------------
  // Die-to-Die (D2D) / 3D TSV Coherence Message Encodings
  // --------------------------------------------------------------------------
  // REQ channel: Core -> L2
  typedef enum logic [2:0] {
    REQ_GETS     = 3'd0, // L1D read miss: request Shared copy
    REQ_GETM     = 3'd1, // L1D write miss / upgrade: request Modified copy
    REQ_PUTM     = 3'd2, // L1D dirty eviction writeback
    REQ_PUTS     = 3'd3, // L1D clean eviction notification
    REQ_IC_FETCH = 3'd4  // L1I instruction line fetch (read-only)
  } d2d_req_cmd_e;

  // FWD channel: L2 -> Core (probe / back-invalidation)
  typedef enum logic [1:0] {
    FWD_INV       = 2'd0, // Invalidate Shared copy (S -> I)
    FWD_DOWNGRADE = 2'd1, // Downgrade Modified copy to Shared + writeback (M -> S)
    FWD_FLUSH_INV = 2'd2  // Flush & invalidate Modified copy + writeback (M -> I)
  } d2d_fwd_cmd_e;

  // PRSP channel: Core -> L2 (probe response)
  typedef enum logic [1:0] {
    PRSP_INV_ACK = 2'd0, // Acknowledge invalidation (no data)
    PRSP_DATA_WB = 2'd1  // Return dirty line data for downgrade / flush-inv
  } d2d_prsp_cmd_e;

  // RSP channel: L2 -> Core (request response)
  typedef enum logic [2:0] {
    RSP_DATA_S  = 3'd0, // Data grant in Shared state
    RSP_DATA_M  = 3'd1, // Data grant in Modified state
    RSP_PUT_ACK = 3'd2, // Acknowledge PUTM / PUTS
    RSP_IC_DATA = 3'd3  // Instruction line response
  } d2d_rsp_cmd_e;

  // MSI Cache Line States
  typedef enum logic [1:0] {
    MSI_I = 2'd0, // Invalid
    MSI_S = 2'd1, // Shared (clean)
    MSI_M = 2'd2  // Modified (exclusive / dirty)
  } msi_state_e;

  // --------------------------------------------------------------------------
  // RV32IM Opcodes [6:0]
  // --------------------------------------------------------------------------
  localparam logic [6:0] OPC_LUI    = 7'b0110111;
  localparam logic [6:0] OPC_AUIPC  = 7'b0010111;
  localparam logic [6:0] OPC_JAL    = 7'b1101111;
  localparam logic [6:0] OPC_JALR   = 7'b1100111;
  localparam logic [6:0] OPC_BRANCH = 7'b1100011;
  localparam logic [6:0] OPC_LOAD   = 7'b0000011;
  localparam logic [6:0] OPC_STORE  = 7'b0100011;
  localparam logic [6:0] OPC_OP_IMM = 7'b0010011;
  localparam logic [6:0] OPC_OP     = 7'b0110011;
  localparam logic [6:0] OPC_MISC_MEM = 7'b0001111; // FENCE, FENCE.I
  localparam logic [6:0] OPC_SYSTEM = 7'b1110011;   // ECALL, EBREAK, MRET, CSR*

  // ALU Operations
  typedef enum logic [3:0] {
    ALU_ADD  = 4'd0,
    ALU_SUB  = 4'd1,
    ALU_SLL  = 4'd2,
    ALU_SLT  = 4'd3,
    ALU_SLTU = 4'd4,
    ALU_XOR  = 4'd5,
    ALU_SRL  = 4'd6,
    ALU_SRA  = 4'd7,
    ALU_OR   = 4'd8,
    ALU_AND  = 4'd9,
    ALU_PASS_B = 4'd10
  } alu_op_e;

  // RV32M Operations (funct3 when opcode == OPC_OP && funct7 == 7'b0000001)
  typedef enum logic [2:0] {
    MD_MUL    = 3'b000,
    MD_MULH   = 3'b001,
    MD_MULHSU = 3'b010,
    MD_MULHU  = 3'b011,
    MD_DIV    = 3'b100,
    MD_DIVU   = 3'b101,
    MD_REM    = 3'b110,
    MD_REMU   = 3'b111
  } muldiv_op_e;

  // CSR Addresses
  localparam logic [11:0] CSR_MSTATUS  = 12'h300;
  localparam logic [11:0] CSR_MTVEC    = 12'h305;
  localparam logic [11:0] CSR_MEPC     = 12'h341;
  localparam logic [11:0] CSR_MCAUSE   = 12'h342;
  localparam logic [11:0] CSR_MCYCLE   = 12'hB00;
  localparam logic [11:0] CSR_MINSTRET = 12'hB02;
  localparam logic [11:0] CSR_MCYCLEH  = 12'hB80;
  localparam logic [11:0] CSR_MINSTRETH= 12'hB82;
  localparam logic [11:0] CSR_MHARTID  = 12'hF14;

  // Helper: check if address is in uncacheable MMIO region
  function automatic logic is_mmio_addr(input logic [31:0] addr);
    return ((addr & MMIO_BASE_MASK) == MMIO_BASE_VAL);
  endfunction

endpackage
