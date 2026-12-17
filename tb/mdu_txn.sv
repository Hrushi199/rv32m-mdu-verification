// ============================================================================
// mdu_txn : one multiply/divide operation (base transaction class)
//
//   Stimulus fields:
//     op          - randc, so all 8 operations appear before any repeats
//     rs1, rs2    - built from a weighted 'kind' + raw random word, so they
//                   are biased toward the corner values that matter for RV32M
//     idle_cycles - gap before this operation starts (0 = back-to-back)
//     inject_*    - error injection: pulse start (with junk inputs) while the
//                   DUT is busy. Always OFF here; busy_err_txn turns it on.
//     reset_mid_op- assert reset while the DUT is busy (at edge inject_at).
//                   Always 0 here; reset_txn sets it for about half the ops.
//
//   Response fields (filled in by the monitor):
//     result, latency, gap, busy_starts, aborted, quiet_errs
//
//   Derived classes in mdu_txn_variants.sv build the other tests by loading
//   their own weight tables, adding constraints with NEW names, or extending
//   post_randomize() (inheritance + polymorphism).
// ============================================================================
class mdu_txn;

  randc bit [2:0]  op;
  rand  bit [2:0]  idle_cycles;

  // error injection
  rand  bit        inject_busy_start;
  rand  bit [7:0]  inject_raw;
  bit   [4:0]      inject_at;          // edge after acceptance at which to inject (1..30)
  rand  bit [2:0]  junk_op;
  rand  bit [31:0] junk_rs1;           // junk: its bit distribution does not matter
  rand  bit [31:0] junk_rs2;

  // reset in the middle of an operation. NOT rand here: adding constraints to
  // the base class risks the solver issues below, so reset_txn sets it in
  // post_randomize() from a rand bit of its own.
  bit              reset_mid_op;

  // response
  bit   [31:0]     result;
  int              latency;            // edges from accepting edge to done
  int              gap;                // edges from previous done to this accept
  int              busy_starts;        // start pulses seen while busy
  bit              aborted;            // reset arrived before done
  int              quiet_errs;         // after that reset: edges with busy or done high

  // --------------------------------------------------------------------------
  // Corner-weighted operands
  //
  // The solver only picks small 'kind' selectors (weighted with dist) and raw
  // random bits; post_randomize() then BUILDS rs1/rs2 from them.
  //
  // Vivado 2022.2 solver issues found with tb/stim_dist_check.sv, and how this
  // class avoids them:
  //   1. dist with ':/' over huge 32-bit ranges ignored the weights (negative
  //      operands never appeared)       -> dists only on small 'kind' values
  //   2. a derived class that overrides a weighted constraint by name,
  //      switches it off with constraint_mode(0), or overrides an extern
  //      constraint, loses that constraint's weights for EVERY object of the
  //      base class too                  -> weights are class variables that
  //                                         each test loads; nobody overrides
  //   3. a 32-bit rand variable has its top bit set 75% of the time (a 31-bit
  //      one is fair)                    -> 31 random bits + a separate sign bit
  //   4. implication / if-else constraints that link op and the kinds (tried
  //      in div_txn and mul_txn) skewed randc op and changed the weights of
  //      every test                      -> tests bias the stimulus only with
  //                                         their own weight tables
  //
  //   kind : 0 -> 0          1 -> 1          2 -> -1 (all ones)
  //          3 -> INT_MIN    4 -> INT_MAX    5 -> random positive
  //          6 -> random negative            7 -> fully random (used by uniform_txn)
  // --------------------------------------------------------------------------
  rand  bit [2:0]  rs1_kind;
  rand  bit [2:0]  rs2_kind;
  rand  bit [30:0] rs1_low;            // low 31 bits of a random operand
  rand  bit [30:0] rs2_low;
  rand  bit        rs1_top;            // top bit, used by kind 7 only
  rand  bit        rs2_top;

  // built in post_randomize(), or filled in by the monitor
  bit   [31:0]     rs1;
  bit   [31:0]     rs2;

  // weighted distribution.
  // The weights are class VARIABLES, one per kind. Each test's derived class
  // just loads its own weight table in its constructor; no derived class
  // overrides or switches off these constraints (on Vivado 2022.2 that broke
  // the weights for every object of the base class too).
  //                    kind:   0   1   -1  MIN MAX pos neg raw
  int unsigned w_rs1 [8] = '{ 10,  5, 10, 10,  5, 30, 30,  0 };
  int unsigned w_rs2 [8] = '{ 15,  5, 15,  5,  5, 25, 30,  0 };

  constraint c_rs1_kind {
    rs1_kind dist { 0 := w_rs1[0], 1 := w_rs1[1], 2 := w_rs1[2], 3 := w_rs1[3],
                    4 := w_rs1[4], 5 := w_rs1[5], 6 := w_rs1[6], 7 := w_rs1[7] };
  }
  constraint c_rs2_kind {
    rs2_kind dist { 0 := w_rs2[0], 1 := w_rs2[1], 2 := w_rs2[2], 3 := w_rs2[3],
                    4 := w_rs2[4], 5 := w_rs2[5], 6 := w_rs2[6], 7 := w_rs2[7] };
  }

  // No injection in the base class (busy_err_txn switches this off)
  constraint c_inject_mode {
    inject_busy_start == 1'b0;
  }

  // post_randomize runs automatically after every randomize()
  function void post_randomize();
    rs1 = build_operand(rs1_kind, rs1_top, rs1_low);
    rs2 = build_operand(rs2_kind, rs2_top, rs2_low);
    // Inject early enough that the DUT is still busy when the pulse is sampled
    // (busy covers edges 1..33 after acceptance; the pulse is sampled one edge
    // later), so inject_at is mapped into 1..30.
    inject_at = 5'd1 + (inject_raw % 30);
  endfunction

  function bit [31:0] build_operand(bit [2:0] kind, bit top, bit [30:0] low);
    case (kind)
      3'd0   : return 32'h0000_0000;
      3'd1   : return 32'h0000_0001;
      3'd2   : return 32'hFFFF_FFFF;
      3'd3   : return 32'h8000_0000;
      3'd4   : return 32'h7FFF_FFFF;
      3'd5   : return {1'b0, low};          // positive
      3'd6   : return {1'b1, low};          // negative
      default: return {top,  low};          // fully random
    endcase
  endfunction

  // Declared here, defined outside the class (external constraint)
  extern constraint c_idle;

  // --------------------------------------------------------------------------
  // Deep copy. Every field lives in this base class, so one
  // copy() serves all derived classes too.
  // --------------------------------------------------------------------------
  virtual function mdu_txn copy();
    copy                   = new();
    copy.op                = op;
    copy.idle_cycles       = idle_cycles;
    copy.inject_busy_start = inject_busy_start;
    copy.inject_raw        = inject_raw;
    copy.inject_at         = inject_at;
    copy.junk_op           = junk_op;
    copy.junk_rs1          = junk_rs1;
    copy.junk_rs2          = junk_rs2;
    copy.reset_mid_op      = reset_mid_op;
    copy.rs1_kind          = rs1_kind;
    copy.rs2_kind          = rs2_kind;
    copy.rs1_low           = rs1_low;
    copy.rs2_low           = rs2_low;
    copy.rs1_top           = rs1_top;
    copy.rs2_top           = rs2_top;
    copy.rs1               = rs1;
    copy.rs2               = rs2;
    copy.result            = result;
    copy.latency           = latency;
    copy.gap               = gap;
    copy.busy_starts       = busy_starts;
    copy.aborted           = aborted;
    copy.quiet_errs        = quiet_errs;
  endfunction

  function string op_name();
    case (op)
      3'b000 : return "MUL   ";
      3'b001 : return "MULH  ";
      3'b010 : return "MULHSU";
      3'b011 : return "MULHU ";
      3'b100 : return "DIV   ";
      3'b101 : return "DIVU  ";
      3'b110 : return "REM   ";
      default: return "REMU  ";
    endcase
  endfunction

  function void display(string tag);
    $display("[%0s] %0s rs1=%h rs2=%h idle=%0d inject=%0d reset=%0d @%0d result=%h latency=%0d aborted=%0d",
             tag, op_name(), rs1, rs2, idle_cycles, inject_busy_start, reset_mid_op, inject_at,
             result, latency, aborted);
  endfunction

endclass

// Mostly back-to-back, sometimes a short gap (70% zero, 6% each for 1..5).
// Written with single values only: see the note above c_rs1_kind.
constraint mdu_txn::c_idle {
  idle_cycles dist { 0 := 70, 1 := 6, 2 := 6, 3 := 6, 4 := 6, 5 := 6 };
}
