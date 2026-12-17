// ============================================================================
// mdu_if : interface between the class-based testbench and rv32m_mdu
//   - All signals are 'logic', so they can be driven from classes and from the DUT
//   - DRV modport: what the driver may drive / read
//   - MON modport: the monitor only reads (passive)
// ============================================================================
interface mdu_if;

  logic        clk;
  logic        rst;
  logic        start;
  logic [2:0]  op;
  logic [31:0] rs1;
  logic [31:0] rs2;
  logic        busy;
  logic        done;
  logic [31:0] result;

  int          sva_fails;   // assertion failures, driven by mdu_sva (tb_top)

  modport DRV (input  clk, busy, done, result,
               output rst, start, op, rs1, rs2);

  modport MON (input  clk, rst, start, op, rs1, rs2, busy, done, result);

endinterface
