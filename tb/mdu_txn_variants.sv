// ============================================================================
// mdu_txn_variants : one derived transaction class per test
//
// The generator holds a BASE-class handle (mdu_txn tr). tb_top points it at
// one of these derived objects, so tr.randomize() and tr.post_randomize() use
// the derived class's constraints and code (polymorphism).
//
// Tests change the operand mix by loading their own weight tables (w_rs1,
// w_rs2) in their constructors, after super.new(), and add
// new constraints with NEW names (e.g. c_div_ops). Measured on Vivado 2022.2
// with tb/stim_dist_check.sv: when derived classes override a weighted base
// constraint by name, switch it off with constraint_mode(0), or override an
// external constraint, its dist weights are lost for EVERY object of the base
// class too. So no derived class touches a weighted constraint.
//
//   T0 directed_txn  - fixed hand-picked vectors
//   T1 uniform_txn   - plain uniform operands (no corner bias)
//   T2 mdu_txn       - corner-weighted (base class, no derived class needed)
//   T3 div_txn       - divide ops only, aimed at div-by-zero and overflow
//   T4 mul_txn       - multiply ops only, aimed at sign handling
//   T5 b2b_txn       - every operation back-to-back (no idle cycles)
//   T6 busy_err_txn  - start pulsed with junk inputs while the DUT is busy
//   T7 reset_txn     - reset asserted in the middle of an operation
// ============================================================================


// ----------------------------------------------------------------------------
// T0 : directed. randomize() still runs (so the flow is identical), then
// post_randomize() overwrites op/rs1/rs2 with the next vector from the table.
// ----------------------------------------------------------------------------
class directed_txn extends mdu_txn;

  int        num_vec = 32;
  bit [2:0]  d_op  [32];
  bit [31:0] d_rs1 [32];
  bit [31:0] d_rs2 [32];
  int        idx = 0;

  function new();
    super.new();
    //      idx  op      rs1            rs2
    set_vec( 0, 3'b000, 32'd7,         32'd3);          // MUL     7 * 3
    set_vec( 1, 3'b000, 32'hFFFF_FFF9, 32'd3);          //        -7 * 3
    set_vec( 2, 3'b000, 32'h8000_0000, 32'd2);          //        low word wraps
    set_vec( 3, 3'b000, 32'hFFFF_FFFF, 32'hFFFF_FFFF);  //        -1 * -1
    set_vec( 4, 3'b001, 32'hFFFF_FFFF, 32'hFFFF_FFFF);  // MULH   -1 * -1
    set_vec( 5, 3'b001, 32'h8000_0000, 32'h8000_0000);  //        INT_MIN^2
    set_vec( 6, 3'b001, 32'hFFFF_FFF9, 32'd3);          //        -21 -> high all ones
    set_vec( 7, 3'b001, 32'h7FFF_FFFF, 32'h7FFF_FFFF);  //        INT_MAX^2
    set_vec( 8, 3'b010, 32'hFFFF_FFFF, 32'hFFFF_FFFF);  // MULHSU -1 * (2^32-1)
    set_vec( 9, 3'b010, 32'd2,         32'h8000_0000);  //        2 * 2^31
    set_vec(10, 3'b010, 32'h8000_0000, 32'hFFFF_FFFF);  //        INT_MIN * (2^32-1)
    set_vec(11, 3'b011, 32'hFFFF_FFFF, 32'hFFFF_FFFF);  // MULHU
    set_vec(12, 3'b011, 32'h8000_0000, 32'd2);
    set_vec(13, 3'b100, 32'hFFFF_FFF9, 32'd2);          // DIV    -7 /  2
    set_vec(14, 3'b100, 32'd7,         32'hFFFF_FFFE);  //         7 / -2
    set_vec(15, 3'b100, 32'hFFFF_FFF9, 32'hFFFF_FFFE);  //        -7 / -2
    set_vec(16, 3'b100, 32'd20,        32'd3);          //        20 /  3
    set_vec(17, 3'b100, 32'd5,         32'd0);          //        divide by zero
    set_vec(18, 3'b100, 32'h8000_0000, 32'hFFFF_FFFF);  //        overflow
    set_vec(19, 3'b100, 32'h8000_0000, 32'd1);          //        INT_MIN / 1
    set_vec(20, 3'b101, 32'hFFFF_FFFF, 32'd2);          // DIVU
    set_vec(21, 3'b101, 32'd7,         32'd0);          //        divide by zero
    set_vec(22, 3'b101, 32'h8000_0000, 32'hFFFF_FFFF);  //        no overflow when unsigned
    set_vec(23, 3'b110, 32'hFFFF_FFF9, 32'd2);          // REM    -7 %  2
    set_vec(24, 3'b110, 32'd7,         32'hFFFF_FFFE);  //         7 % -2
    set_vec(25, 3'b110, 32'hFFFF_FFF9, 32'hFFFF_FFFE);  //        -7 % -2
    set_vec(26, 3'b110, 32'd5,         32'd0);          //        rem by zero
    set_vec(27, 3'b110, 32'hFFFF_FFFB, 32'd0);          //        -5 % 0
    set_vec(28, 3'b110, 32'h8000_0000, 32'hFFFF_FFFF);  //        overflow
    set_vec(29, 3'b111, 32'hFFFF_FFFF, 32'd10);         // REMU
    set_vec(30, 3'b111, 32'd7,         32'd0);          //        rem by zero
    set_vec(31, 3'b111, 32'h8000_0000, 32'd3);
  endfunction

  function void set_vec(int i, bit [2:0] o, bit [31:0] a, bit [31:0] b);
    d_op[i]  = o;
    d_rs1[i] = a;
    d_rs2[i] = b;
  endfunction

  function void post_randomize();
    super.post_randomize();
    op  = d_op[idx];
    rs1 = d_rs1[idx];
    rs2 = d_rs2[idx];
    idx = (idx + 1) % num_vec;
  endfunction

endclass


// ----------------------------------------------------------------------------
// T1 : uniform operands. Only kind 7 (raw uniform word) gets any weight.
//
// The first version switched the base dists off with constraint_mode(0) and
// added a new constraint. Measured on Vivado 2022.2, that flattened the kind
// weights for EVERY object, including plain mdu_txn objects in other tests.
// ----------------------------------------------------------------------------
class uniform_txn extends mdu_txn;

  function new();
    super.new();
    //        kind:   0  1 -1 MIN MAX pos neg raw
    w_rs1 = '{ 0, 0, 0,  0,  0,  0,  0,  1 };
    w_rs2 = '{ 0, 0, 0,  0,  0,  0,  0,  1 };
  endfunction

endclass


// ----------------------------------------------------------------------------
// T3 : divide operations only, aimed at the RISC-V special cases.
//   - op restricted to DIV/DIVU/REM/REMU (op[2] == 1); randc still cycles
//     through those four
//   - operand dists overridden: more INT_MIN dividends, more 0 and -1
//     divisors. Expected: div-by-zero ~30% of ops, overflow
//     (INT_MIN / -1 on DIV/REM) ~0.3 x 0.3 x 0.5 = ~4.5% of ops
//
//   The overflow pair is reached through independent weights rather than an
//   implication such as 'force_ovf -> (rs1_kind == 3 && rs2_kind == 2)':
//   measured on Vivado 2022.2, that implication skewed the randc op sequence
//   (DIV 41% instead of 25%), ignored the force_ovf weight (overflow 66%
//   instead of ~10%), and even changed the operand mix of the OTHER tests.
// ----------------------------------------------------------------------------
class div_txn extends mdu_txn;

  constraint c_div_ops {
    op[2] == 1'b1;
  }

  function new();
    super.new();
    //        kind:   0  1 -1 MIN MAX pos neg raw
    w_rs1 = '{ 5,  5, 10, 30, 10, 20, 20,  0 };
    w_rs2 = '{30,  5, 30,  5,  5, 10, 15,  0 };
  endfunction

endclass


// ----------------------------------------------------------------------------
// T4 : multiply operations only, aimed at signed/unsigned handling.
//   Operand dists overridden toward negative values / top bit set. For MULHSU
//   that gives the case where reading rs2 as signed (a classic bug) changes
//   the upper word: about 0.7 x 0.7 = ~50% of MULHSU operations.
//
//   An if-else constraint keyed on op ('if (op == MULHSU) ...') was tried
//   first; measured on Vivado 2022.2 it broke randc (MULHSU came out 70% of
//   the time instead of 25%) and changed the operand mix of the other tests,
//   so the bias lives in the weights instead.
// ----------------------------------------------------------------------------
class mul_txn extends mdu_txn;

  constraint c_mul_ops {
    op[2] == 1'b0;
  }

  function new();
    super.new();
    //        kind:   0  1 -1 MIN MAX pos neg raw
    w_rs1 = '{ 5,  5, 20, 20, 10, 10, 30,  0 };
    w_rs2 = '{ 5,  5, 20, 20, 10, 10, 30,  0 };
  endfunction

endclass


// ----------------------------------------------------------------------------
// T5 : every operation starts as soon as the previous one is done.
//   post_randomize() is extended: super does the normal work, then the idle
//   gap is forced to 0.
//
// Overriding the external constraint c_idle by name was tried first; measured
// on Vivado 2022.2, it flattened the base class's c_idle weights for every
// object.
// ----------------------------------------------------------------------------
class b2b_txn extends mdu_txn;

  function void post_randomize();
    super.post_randomize();
    idle_cycles = 3'd0;
  endfunction

endclass


// ----------------------------------------------------------------------------
// T6 : error injection. The base class's "no injection" constraint
// (inject_busy_start == 0) is switched OFF with constraint_mode(0)
//, so inject_busy_start becomes a free random bit: about half
// of the operations get a start pulse with junk op/rs1/rs2 while the DUT is
// busy. The DUT must ignore it; if it restarted, the result and the latency
// would both be wrong.
//
// c_inject_mode is a plain equality with no weights, so switching it off does
// not hit the Vivado 2022.2 issue that flattens dist weights.
// ----------------------------------------------------------------------------
class busy_err_txn extends mdu_txn;

  function new();
    super.new();
    c_inject_mode.constraint_mode(0);
  endfunction

endclass


// ----------------------------------------------------------------------------
// T7 : reset in the middle of an operation. do_reset is a new, unconstrained
// rand bit (about 50%); post_randomize() copies it into the base field
// reset_mid_op, which the driver reads through its base-class handle. The
// driver asserts reset for one cycle at edge inject_at (1..30) while the DUT
// is busy, then leaves the DUT alone for 40 cycles. The DUT must drop busy at
// once and must not pulse done for the operation that was cut off.
//
// The flag is set in post_randomize() instead of with a new constraint in the
// base class: measured with tb/stim_dist_check.sv, every other test's stimulus
// mix is unchanged by this class.
// ----------------------------------------------------------------------------
class reset_txn extends mdu_txn;

  rand bit do_reset;

  function void post_randomize();
    super.post_randomize();
    reset_mid_op = do_reset;
  endfunction

endclass
