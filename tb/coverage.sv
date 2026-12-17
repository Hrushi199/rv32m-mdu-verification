// ============================================================================
// mdu_coverage : functional coverage for the MDU (owned by the scoreboard)
//
//   Sampled once per observed transaction, from values seen on the pins (via
//   the monitor), never from the generator's intentions.
//
//   cg_stim  - WHAT was computed: operations, operand classes, special cases,
//              and the sign combinations that matter for each operation
//   cg_proto - HOW it was driven: back-to-back starts, start while busy,
//              reset in the middle of an operation
//
//   Each test names the coverpoints/crosses it is meant to close
//   (check_goals). A test only PASSES if every one of them reaches 100%, so a
//   test that silently stops reaching its target fails.
//
//   Helper coverpoints that exist only to build crosses have option.weight = 0,
//   so they do not count toward the covergroup's total.
// ============================================================================
class mdu_coverage;

  // values of the transaction being sampled (set in sample())
  bit [2:0] op;
  int       rs1_cls, rs2_cls;    // operand class, see classify()
  int       special;             // 0 normal, 1 divide by zero, 2 signed overflow
  bit [1:0] signs;               // {rs1[31], rs2[31]}
  int       gap;                 // edges since the previous done
  int       busy_starts;         // start pulses seen while busy
  bit       aborted;             // reset arrived before done

  // --------------------------------------------------------------------------
  covergroup cg_stim;
    cp_op : coverpoint op { bins op[] = {[0:7]}; }       // one bin per operation

    cp_rs1 : coverpoint rs1_cls {
      bins zero = {0}; bins one = {1}; bins neg_one = {2};
      bins int_min = {3}; bins int_max = {4};
      bins pos = {5}; bins neg = {6};
    }
    cp_rs2 : coverpoint rs2_cls {
      bins zero = {0}; bins one = {1}; bins neg_one = {2};
      bins int_min = {3}; bins int_max = {4};
      bins pos = {5}; bins neg = {6};
    }

    cp_special : coverpoint special {
      bins normal = {0}; bins div_by_zero = {1}; bins overflow = {2};
    }

    // helpers for the crosses (weight 0: not counted on their own)
    cp_mul_op : coverpoint op     { option.weight = 0; bins mul[] = {[0:3]}; }
    cp_div_op : coverpoint op     { option.weight = 0; bins div[] = {[4:7]}; }
    cp_signs  : coverpoint signs  { option.weight = 0;
      bins pos_pos = {2'b00}; bins pos_neg = {2'b01};
      bins neg_pos = {2'b10}; bins neg_neg = {2'b11};
    }

    // every multiply with every sign combination (MULHSU x neg_neg is the
    // case where reading rs2 as signed gives the wrong upper word)
    cx_mul_signs : cross cp_mul_op, cp_signs;

    // every divide with every sign combination (quotient / remainder signs)
    cx_div_signs : cross cp_div_op, cp_signs;

    // every divide with each RISC-V special case. Overflow only exists for
    // the signed ops, so DIVU/REMU x overflow is ignored: 10 bins, not 12.
    cx_div_special : cross cp_div_op, cp_special {
      ignore_bins no_unsigned_overflow =
        binsof(cp_div_op) intersect {5, 7} && binsof(cp_special.overflow);
    }
  endgroup

  // --------------------------------------------------------------------------
  covergroup cg_proto;
    cp_op_p       : coverpoint op          { option.weight = 0; bins op[] = {[0:7]}; }
    cp_b2b        : coverpoint gap         { bins back_to_back = {1}; }
    cp_busy_start : coverpoint busy_starts { bins injected = {[1:$]}; }
    cp_reset      : coverpoint aborted     { bins aborted = {1}; }

    cx_op_busy_start : cross cp_op_p, cp_busy_start;   // start while busy, every op
    cx_op_reset      : cross cp_op_p, cp_reset;        // reset mid-op, every op
  endgroup

  function new();
    cg_stim  = new();
    cg_proto = new();
  endfunction

  // operand classes: 0, 1, -1, INT_MIN, INT_MAX, other positive, other negative
  function int classify(bit [31:0] v);
    if      (v == 32'h0000_0000) return 0;
    else if (v == 32'h0000_0001) return 1;
    else if (v == 32'hFFFF_FFFF) return 2;
    else if (v == 32'h8000_0000) return 3;
    else if (v == 32'h7FFF_FFFF) return 4;
    else if (v[31] == 1'b0)      return 5;
    else                         return 6;
  endfunction

  function void sample(mdu_txn tr);
    op          = tr.op;
    rs1_cls     = classify(tr.rs1);
    rs2_cls     = classify(tr.rs2);
    signs       = {tr.rs1[31], tr.rs2[31]};
    gap         = tr.gap;
    busy_starts = tr.busy_starts;
    aborted     = tr.aborted;

    if (tr.op[2] && tr.rs2 == 0)
      special = 1;
    else if ((tr.op == 3'b100 || tr.op == 3'b110) &&
             tr.rs1 == 32'h8000_0000 && tr.rs2 == 32'hFFFF_FFFF)
      special = 2;
    else
      special = 0;

    if (!tr.aborted)
      cg_stim.sample();          // an aborted op computed nothing
    cg_proto.sample();
  endfunction

  // --------------------------------------------------------------------------
  // Report and per-test goals
  // --------------------------------------------------------------------------
  int goals_missed;

  function void goal(string name, real value);
    if (value < 100.0) begin
      goals_missed++;
      $display(" COVERAGE GOAL MISSED: %0s at %0.1f%%", name, value);
    end
  endfunction

  function void check_goals(int test_id);
    goals_missed = 0;
    case (test_id)
      0: begin   // directed
           goal("cp_op",          cg_stim.cp_op.get_coverage());
           goal("cp_special",     cg_stim.cp_special.get_coverage());
           goal("cx_div_special", cg_stim.cx_div_special.get_coverage());
         end
      1: begin   // uniform
           goal("cp_op",          cg_stim.cp_op.get_coverage());
           goal("cx_mul_signs",   cg_stim.cx_mul_signs.get_coverage());
           goal("cx_div_signs",   cg_stim.cx_div_signs.get_coverage());
         end
      2: begin   // corner-weighted
           goal("cp_op",          cg_stim.cp_op.get_coverage());
           goal("cp_rs1",         cg_stim.cp_rs1.get_coverage());
           goal("cp_rs2",         cg_stim.cp_rs2.get_coverage());
           goal("cp_special",     cg_stim.cp_special.get_coverage());
           goal("cx_mul_signs",   cg_stim.cx_mul_signs.get_coverage());
           goal("cx_div_signs",   cg_stim.cx_div_signs.get_coverage());
           goal("cp_b2b",         cg_proto.cp_b2b.get_coverage());
         end
      3: begin   // divide special cases
           goal("cx_div_special", cg_stim.cx_div_special.get_coverage());
           goal("cx_div_signs",   cg_stim.cx_div_signs.get_coverage());
         end
      4: begin   // multiply signs
           goal("cp_rs1",         cg_stim.cp_rs1.get_coverage());
           goal("cp_rs2",         cg_stim.cp_rs2.get_coverage());
           goal("cx_mul_signs",   cg_stim.cx_mul_signs.get_coverage());
         end
      5: begin   // back-to-back
           goal("cp_op",          cg_stim.cp_op.get_coverage());
           goal("cp_b2b",         cg_proto.cp_b2b.get_coverage());
         end
      6: begin   // start while busy
           goal("cx_op_busy_start", cg_proto.cx_op_busy_start.get_coverage());
         end
      7: begin   // reset mid-operation
           goal("cx_op_reset",    cg_proto.cx_op_reset.get_coverage());
         end
      default: begin
           goals_missed++;
           $display(" COVERAGE GOAL MISSED: unknown test id %0d", test_id);
         end
    endcase
  endfunction

  function void report();
    $display(" stimulus coverage  (cg_stim)  : %5.1f%%", cg_stim.get_coverage());
    $display("   cp_op            %5.1f%%", cg_stim.cp_op.get_coverage());
    $display("   cp_rs1           %5.1f%%", cg_stim.cp_rs1.get_coverage());
    $display("   cp_rs2           %5.1f%%", cg_stim.cp_rs2.get_coverage());
    $display("   cp_special       %5.1f%%", cg_stim.cp_special.get_coverage());
    $display("   cx_mul_signs     %5.1f%%", cg_stim.cx_mul_signs.get_coverage());
    $display("   cx_div_signs     %5.1f%%", cg_stim.cx_div_signs.get_coverage());
    $display("   cx_div_special   %5.1f%%", cg_stim.cx_div_special.get_coverage());
    $display(" protocol coverage  (cg_proto) : %5.1f%%", cg_proto.get_coverage());
    $display("   cp_b2b           %5.1f%%", cg_proto.cp_b2b.get_coverage());
    $display("   cx_op_busy_start %5.1f%%", cg_proto.cx_op_busy_start.get_coverage());
    $display("   cx_op_reset      %5.1f%%", cg_proto.cx_op_reset.get_coverage());
  endfunction

endclass
