// Verilated -*- C++ -*-
// DESCRIPTION: Verilator output: Model implementation (design independent parts)

#include "Vtb_top__pch.h"
#include "verilated_rtmd.h"

extern const VlRtmdActSetRow* const Vtb_top__RtmdActSetTable[];
extern const VlRtmdDataTypeRow* const Vtb_top__RtmdDataTypeTable[];
extern const VlRtmdGlobalSymRow* const Vtb_top__RtmdGlobalTable[];
extern const VlRtmdHierRow* const Vtb_top__RtmdHierTable[];
extern const VlRtmdVarTypeRow* const Vtb_top__RtmdVarTypeTable[];


//============================================================
// Constructors

Vtb_top::Vtb_top(VerilatedContext* _vcontextp__, const char* _vcname__)
    : Vtb_top{_vcontextp__, _vcname__, true} {}

Vtb_top::Vtb_top(VerilatedContext* _vcontextp__, const char* _vcname__, bool _vcisRoot__)
    : VerilatedModel{*_vcontextp__}
    , vlSymsp{new Vtb_top__Syms(contextp(), this, _vcname__, _vcisRoot__)}
    , m_evalLoop{*this, /*convergeLimit:*/ 10000}
    , clk{vlSymsp->vlInst.TOP.__VprimaryPorts.clk}
    , rst_n{vlSymsp->vlInst.TOP.__VprimaryPorts.rst_n}
    , boot_addr{vlSymsp->vlInst.TOP.__VprimaryPorts.boot_addr}
    , mem_req_valid{vlSymsp->vlInst.TOP.__VprimaryPorts.mem_req_valid}
    , mem_req_we{vlSymsp->vlInst.TOP.__VprimaryPorts.mem_req_we}
    , mem_req_addr{vlSymsp->vlInst.TOP.__VprimaryPorts.mem_req_addr}
    , mem_req_wdata{vlSymsp->vlInst.TOP.__VprimaryPorts.mem_req_wdata}
    , mem_req_ready{vlSymsp->vlInst.TOP.__VprimaryPorts.mem_req_ready}
    , mem_rsp_valid{vlSymsp->vlInst.TOP.__VprimaryPorts.mem_rsp_valid}
    , mem_rsp_rdata{vlSymsp->vlInst.TOP.__VprimaryPorts.mem_rsp_rdata}
    , mmio_req_valid{vlSymsp->vlInst.TOP.__VprimaryPorts.mmio_req_valid}
    , mmio_req_we{vlSymsp->vlInst.TOP.__VprimaryPorts.mmio_req_we}
    , mmio_req_addr0{vlSymsp->vlInst.TOP.__VprimaryPorts.mmio_req_addr0}
    , mmio_req_addr1{vlSymsp->vlInst.TOP.__VprimaryPorts.mmio_req_addr1}
    , mmio_req_addr2{vlSymsp->vlInst.TOP.__VprimaryPorts.mmio_req_addr2}
    , mmio_req_addr3{vlSymsp->vlInst.TOP.__VprimaryPorts.mmio_req_addr3}
    , mmio_req_wdata0{vlSymsp->vlInst.TOP.__VprimaryPorts.mmio_req_wdata0}
    , mmio_req_wdata1{vlSymsp->vlInst.TOP.__VprimaryPorts.mmio_req_wdata1}
    , mmio_req_wdata2{vlSymsp->vlInst.TOP.__VprimaryPorts.mmio_req_wdata2}
    , mmio_req_wdata3{vlSymsp->vlInst.TOP.__VprimaryPorts.mmio_req_wdata3}
    , mmio_rsp_valid{vlSymsp->vlInst.TOP.__VprimaryPorts.mmio_rsp_valid}
    , mmio_rsp_rdata0{vlSymsp->vlInst.TOP.__VprimaryPorts.mmio_rsp_rdata0}
    , mmio_rsp_rdata1{vlSymsp->vlInst.TOP.__VprimaryPorts.mmio_rsp_rdata1}
    , mmio_rsp_rdata2{vlSymsp->vlInst.TOP.__VprimaryPorts.mmio_rsp_rdata2}
    , mmio_rsp_rdata3{vlSymsp->vlInst.TOP.__VprimaryPorts.mmio_rsp_rdata3}
    , halted_o{vlSymsp->vlInst.TOP.__VprimaryPorts.halted_o}
    , perf_l1d_hit_o{vlSymsp->vlInst.TOP.__VprimaryPorts.perf_l1d_hit_o}
    , perf_l1d_miss_o{vlSymsp->vlInst.TOP.__VprimaryPorts.perf_l1d_miss_o}
    , perf_l1d_wb_o{vlSymsp->vlInst.TOP.__VprimaryPorts.perf_l1d_wb_o}
    , perf_l2_hit_o{vlSymsp->vlInst.TOP.__VprimaryPorts.perf_l2_hit_o}
    , perf_l2_miss_o{vlSymsp->vlInst.TOP.__VprimaryPorts.perf_l2_miss_o}
    , perf_l2_evict_o{vlSymsp->vlInst.TOP.__VprimaryPorts.perf_l2_evict_o}
    , sva_error_count{vlSymsp->vlInst.TOP.__VprimaryPorts.sva_error_count}
    , rvfi_valid{vlSymsp->vlInst.TOP.__VprimaryPorts.rvfi_valid}
    , rvfi_pc0{vlSymsp->vlInst.TOP.__VprimaryPorts.rvfi_pc0}
    , rvfi_insn0{vlSymsp->vlInst.TOP.__VprimaryPorts.rvfi_insn0}
    , rvfi_rd_we{vlSymsp->vlInst.TOP.__VprimaryPorts.rvfi_rd_we}
    , rvfi_rd_addr0{vlSymsp->vlInst.TOP.__VprimaryPorts.rvfi_rd_addr0}
    , rvfi_rd_wdata0{vlSymsp->vlInst.TOP.__VprimaryPorts.rvfi_rd_wdata0}
    , rvfi_mem_we{vlSymsp->vlInst.TOP.__VprimaryPorts.rvfi_mem_we}
    , rvfi_mem_re{vlSymsp->vlInst.TOP.__VprimaryPorts.rvfi_mem_re}
    , rvfi_mem_addr0{vlSymsp->vlInst.TOP.__VprimaryPorts.rvfi_mem_addr0}
    , rvfi_mem_wdata0{vlSymsp->vlInst.TOP.__VprimaryPorts.rvfi_mem_wdata0}
    , rvfi_mem_be0{vlSymsp->vlInst.TOP.__VprimaryPorts.rvfi_mem_be0}
    , rvfi_trap{vlSymsp->vlInst.TOP.__VprimaryPorts.rvfi_trap}
    , rootp{&(vlSymsp->vlInst.TOP)}
{
    // Initialize RTMD
    VlRtmd* const rtmdp = new VlRtmd;
    rtmdp->m_modelp = this;
    rtmdp->m_symsp = vlSymsp;
    rtmdp->m_activityFlagsp = vlSymsp->vlInst.TOP.__Vactivity.data();
    rtmdp->m_actSetsTabp = Vtb_top__RtmdActSetTable[0];
    rtmdp->m_opt.m_trace = true;
    rtmdp->m_opt.m_traceParallel = false;
    rtmdp->m_opt.m_traceStructs = false;
    rtmdp->m_opt.m_traceUnderscore = false;
    rtmdp->m_opt.m_traceMaxArray = 32;
    rtmdp->m_opt.m_traceMaxWidth = 4096;
    rtmdp->m_chunkShift = 14;
    rtmdp->m_dataTypesTabpp = Vtb_top__RtmdDataTypeTable;
    rtmdp->m_globalSymsTabpp = Vtb_top__RtmdGlobalTable;
    rtmdp->m_hierTabpp = Vtb_top__RtmdHierTable;
    rtmdp->m_varTypesTabpp = Vtb_top__RtmdVarTypeTable;
    m_rtmdp = rtmdp;
    // Register model with the context
    contextp()->addModel(this);
}

Vtb_top::Vtb_top(const char* _vcname__)
    : Vtb_top(Verilated::threadContextp(), _vcname__)
{
}

//============================================================
// Destructor

Vtb_top::~Vtb_top() {
    delete vlSymsp;
}

//============================================================
// Evaluation function

#ifdef VL_DEBUG
void Vtb_top___024root___eval_debug_assertions(Vtb_top___024root* vlSelf);
#endif  // VL_DEBUG
VL_ATTR_COLD void Vtb_top___024root___eval_static(Vtb_top___024root* vlSelf);
VL_ATTR_COLD void Vtb_top___024root___eval_initial(Vtb_top___024root* vlSelf);
VL_ATTR_COLD bool Vtb_top___024root___eval_stl(Vtb_top___024root* vlSelf, ::CData/*0:0*/ firstIteration);
void Vtb_top___024root___eval_sample(Vtb_top___024root* vlSelf);
bool Vtb_top___024root___eval_ico(Vtb_top___024root* vlSelf, ::CData/*0:0*/ firstIteration);
bool Vtb_top___024root___eval_act(Vtb_top___024root* vlSelf);
bool Vtb_top___024root___eval_inact(Vtb_top___024root* vlSelf);
bool Vtb_top___024root___eval_nba(Vtb_top___024root* vlSelf);
bool Vtb_top___024root___eval_obs(Vtb_top___024root* vlSelf);
bool Vtb_top___024root___eval_react(Vtb_top___024root* vlSelf);
void Vtb_top___024root___eval_postponed(Vtb_top___024root* vlSelf);
void Vtb_top___024root___eval_rtmdcomb(Vtb_top___024root* vlSelf);
VL_ATTR_COLD void Vtb_top___024root___eval_final(Vtb_top___024root* vlSelf);
VL_ATTR_COLD void Vtb_top___024root___eval_dump_triggers__stl(Vtb_top___024root* vlSelf);
VL_ATTR_COLD void Vtb_top___024root___eval_dump_triggers__ico(Vtb_top___024root* vlSelf);
VL_ATTR_COLD void Vtb_top___024root___eval_dump_triggers__act(Vtb_top___024root* vlSelf);
VL_ATTR_COLD void Vtb_top___024root___eval_dump_triggers__nba(Vtb_top___024root* vlSelf);
VL_ATTR_COLD void Vtb_top___024root___eval_dump_triggers__obs(Vtb_top___024root* vlSelf);
VL_ATTR_COLD void Vtb_top___024root___eval_dump_triggers__react(Vtb_top___024root* vlSelf);

void Vtb_top::eval_step() {
    VL_DEBUG_IF(VL_DBG_MSGF("+++++TOP Evaluate Vtb_top::eval_step\n"); );
    m_evalLoop.eval();
}

void Vtb_top::evalBegin() {
#ifdef VL_DEBUG
    // Debug assertions
    Vtb_top___024root___eval_debug_assertions(&(vlSymsp->vlInst.TOP));
#endif  // VL_DEBUG
    if (m_didDump) {
        m_didDump = false;
        vlSymsp->vlInst.TOP.__Vactivity.fill(0);
    }
    vlSymsp->vlInst.TOP.__Vactivity[0] = 1;
    vlSymsp->__Vm_deleter.deleteAll();
}

void Vtb_top::evalEnd() {
    // Evaluate cleanup
    Verilated::endOfEval(vlSymsp->__Vm_evalMsgQp);
}

void Vtb_top::evalStatic() {
    Vtb_top___024root___eval_static(&(vlSymsp->vlInst.TOP));
}

void Vtb_top::evalInitial() {
    Vtb_top___024root___eval_initial(&(vlSymsp->vlInst.TOP));
}

bool Vtb_top::evalStl(bool firstIteration) {
    return Vtb_top___024root___eval_stl(&(vlSymsp->vlInst.TOP), firstIteration);
}

void Vtb_top::evalSample() {
    Vtb_top___024root___eval_sample(&(vlSymsp->vlInst.TOP));
}

bool Vtb_top::evalIco(bool firstIteration) {
    return Vtb_top___024root___eval_ico(&(vlSymsp->vlInst.TOP), firstIteration);
}

bool Vtb_top::evalAct() {
    return Vtb_top___024root___eval_act(&(vlSymsp->vlInst.TOP));
}

bool Vtb_top::evalInact() {
    return Vtb_top___024root___eval_inact(&(vlSymsp->vlInst.TOP));
}

bool Vtb_top::evalNba() {
    return Vtb_top___024root___eval_nba(&(vlSymsp->vlInst.TOP));
}

bool Vtb_top::evalObs() {
    return Vtb_top___024root___eval_obs(&(vlSymsp->vlInst.TOP));
}

bool Vtb_top::evalReact() {
    return Vtb_top___024root___eval_react(&(vlSymsp->vlInst.TOP));
}

void Vtb_top::evalPostponed() {
    Vtb_top___024root___eval_postponed(&(vlSymsp->vlInst.TOP));
}

void Vtb_top::evalRtmdcomb() {
    Vtb_top___024root___eval_rtmdcomb(&(vlSymsp->vlInst.TOP));
}

void Vtb_top::evalFinal() {
    Vtb_top___024root___eval_final(&(vlSymsp->vlInst.TOP));
}

VL_ATTR_COLD void Vtb_top::dumpTriggersStl() {
    Vtb_top___024root___eval_dump_triggers__stl(&(vlSymsp->vlInst.TOP));
}

VL_ATTR_COLD void Vtb_top::dumpTriggersIco() {
    Vtb_top___024root___eval_dump_triggers__ico(&(vlSymsp->vlInst.TOP));
}

VL_ATTR_COLD void Vtb_top::dumpTriggersAct() {
    Vtb_top___024root___eval_dump_triggers__act(&(vlSymsp->vlInst.TOP));
}

VL_ATTR_COLD void Vtb_top::dumpTriggersNba() {
    Vtb_top___024root___eval_dump_triggers__nba(&(vlSymsp->vlInst.TOP));
}

VL_ATTR_COLD void Vtb_top::dumpTriggersObs() {
    Vtb_top___024root___eval_dump_triggers__obs(&(vlSymsp->vlInst.TOP));
}

VL_ATTR_COLD void Vtb_top::dumpTriggersReact() {
    Vtb_top___024root___eval_dump_triggers__react(&(vlSymsp->vlInst.TOP));
}

//============================================================
// Events and timing

bool Vtb_top::eventsPending() { return false; }

uint64_t Vtb_top::nextTimeSlot() {
    VL_FATAL_MT(__FILE__, __LINE__, "", "No delays in the design");
    return 0;
}

//============================================================
// Utilities

const char* Vtb_top::name() const {
    return vlSymsp->name();
}

//============================================================
// Invoke final blocks

VL_ATTR_COLD void Vtb_top::final() {
    contextp()->executingFinal(true);
    evalFinal();
    contextp()->executingFinal(false);
}

//============================================================
// Implementations of abstract methods from VerilatedModel


const char* Vtb_top::hierName() const { return vlSymsp->name(); }
const char* Vtb_top::modelName() const { return "Vtb_top"; }
unsigned Vtb_top::threads() const { return 1; }
void Vtb_top::prepareClone() const { contextp()->prepareClone(); }
void Vtb_top::atClone() const {
    contextp()->threadPoolpOnClone();
}
