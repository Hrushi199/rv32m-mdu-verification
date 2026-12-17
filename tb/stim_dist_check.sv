// ============================================================================
// stim_dist_check : randomizes one test's transaction class 10,000 times
// (no DUT) and prints what the solver actually produced, so the constraint
// weights can be compared with what was intended.
//   run: scripts\run_xsim.ps1 -Tb dist -Test <0..7>
//
// The base-class handle 't' points at the test's derived class, exactly as in
// tb_top, so the numbers describe the real stimulus of that test.
// ============================================================================
`timescale 1ns/1ps
`include "mdu_txn.sv"
`include "mdu_txn_variants.sv"

`ifndef TEST
  `define TEST 2
`endif

module stim_dist_check;

  localparam int N = 10000;

  // category counters: 0, 1, -1, INT_MIN, INT_MAX, other positive, other negative
  int rs1_cat [7];
  int rs2_cat [7];
  int op_cnt  [8];
  int idle0, injects, resets, inject_min = 99, inject_max = 0;
  int div_zero, overflow, mulhsu_trap;

  mdu_txn      t;
  directed_txn t_dir;
  uniform_txn  t_uni;
  div_txn      t_div;
  mul_txn      t_mul;
  b2b_txn      t_b2b;
  busy_err_txn t_err;
  reset_txn    t_rst;

  function automatic int category(bit [31:0] v);
    if      (v == 32'h0000_0000) return 0;
    else if (v == 32'h0000_0001) return 1;
    else if (v == 32'hFFFF_FFFF) return 2;
    else if (v == 32'h8000_0000) return 3;
    else if (v == 32'h7FFF_FFFF) return 4;
    else if (v[31] == 1'b0)      return 5;
    else                         return 6;
  endfunction

  function automatic real pct(int count);
    return count * 100.0 / N;
  endfunction

  initial begin
    case (`TEST)
      0: begin t_dir = new(); t = t_dir; end
      1: begin t_uni = new(); t = t_uni; end
      2:       t = new();
      3: begin t_div = new(); t = t_div; end
      4: begin t_mul = new(); t = t_mul; end
      5: begin t_b2b = new(); t = t_b2b; end
      6: begin t_err = new(); t = t_err; end
      7: begin t_rst = new(); t = t_rst; end
      default: $fatal(1, "unknown TEST");
    endcase

    for (int i = 0; i < N; i++) begin
      assert (t.randomize()) else $fatal(1, "randomization failed");
      rs1_cat[category(t.rs1)]++;
      rs2_cat[category(t.rs2)]++;
      op_cnt[t.op]++;
      if (t.idle_cycles == 0) idle0++;
      if (t.inject_busy_start) injects++;
      if (t.reset_mid_op)      resets++;
      if (t.inject_busy_start || t.reset_mid_op) begin   // both use inject_at
        if (t.inject_at < inject_min) inject_min = t.inject_at;
        if (t.inject_at > inject_max) inject_max = t.inject_at;
      end
      if (t.op[2] && t.rs2 == 0) div_zero++;
      if ((t.op == 3'b100 || t.op == 3'b110) && t.rs1 == 32'h8000_0000 && t.rs2 == 32'hFFFF_FFFF)
        overflow++;
      if (t.op == 3'b010 && t.rs1[31] && t.rs2[31]) mulhsu_trap++;
    end

    $display("TEST %0d, %0d randomizations (percent)", `TEST, N);
    $display("category           0      1     -1  INT_MIN INT_MAX   pos    neg");
    $display("rs1           %6.1f %6.1f %6.1f %6.1f  %6.1f %6.1f %6.1f",
             pct(rs1_cat[0]), pct(rs1_cat[1]), pct(rs1_cat[2]), pct(rs1_cat[3]),
             pct(rs1_cat[4]), pct(rs1_cat[5]), pct(rs1_cat[6]));
    $display("rs2           %6.1f %6.1f %6.1f %6.1f  %6.1f %6.1f %6.1f",
             pct(rs2_cat[0]), pct(rs2_cat[1]), pct(rs2_cat[2]), pct(rs2_cat[3]),
             pct(rs2_cat[4]), pct(rs2_cat[5]), pct(rs2_cat[6]));
    $display("ops           %0d %0d %0d %0d %0d %0d %0d %0d", op_cnt[0], op_cnt[1], op_cnt[2],
             op_cnt[3], op_cnt[4], op_cnt[5], op_cnt[6], op_cnt[7]);
    $display("idle == 0     %6.1f", pct(idle0));
    $display("inject        %6.1f", pct(injects));
    $display("reset mid-op  %6.1f", pct(resets));
    $display("inject_at     %0d..%0d", inject_min, inject_max);
    $display("div-by-zero   %6.1f", pct(div_zero));
    $display("overflow      %6.1f", pct(overflow));
    $display("MULHSU trap   %6.1f", pct(mulhsu_trap));
    $finish;
  end

endmodule
