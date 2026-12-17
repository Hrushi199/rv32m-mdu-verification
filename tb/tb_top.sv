// ============================================================================
// tb_top : top-level module for the class-based testbench
//   - generates the clock
//   - instantiates the interface and the DUT
//   - picks the test: points the generator's base-class handle at the
//     matching derived transaction object (polymorphism)
//   - builds the environment and runs it
//   - watchdog stops a hung simulation
//
//   Compile-time selection (see scripts/run_xsim.ps1):
//     TEST    0 directed | 1 uniform | 2 corner (default) | 3 div_special
//             4 mul_sign | 5 back_to_back | 6 start_while_busy
//     NUM_TXN number of transactions for the random tests (default 1000)
// ============================================================================
`timescale 1ns/1ps

`include "mdu_if.sv"
`include "mdu_txn.sv"
`include "mdu_txn_variants.sv"
`include "generator.sv"
`include "driver.sv"
`include "monitor.sv"
`include "scoreboard.sv"
`include "environment.sv"

`ifndef TEST
  `define TEST 2
`endif
`ifndef NUM_TXN
  `define NUM_TXN 1000
`endif

module tb_top;

  mdu_if vif ();

  rv32m_mdu dut (
    .clk    (vif.clk),
    .rst    (vif.rst),
    .start  (vif.start),
    .op     (vif.op),
    .rs1    (vif.rs1),
    .rs2    (vif.rs2),
    .busy   (vif.busy),
    .done   (vif.done),
    .result (vif.result)
  );

  // 100 MHz clock
  initial vif.clk = 1'b0;
  always #5 vif.clk = ~vif.clk;

  environment  env;

  directed_txn t_dir;
  uniform_txn  t_uni;
  div_txn      t_div;
  mul_txn      t_mul;
  b2b_txn      t_b2b;
  busy_err_txn t_err;

  string test_name [7] = '{"directed", "uniform", "corner", "div_special",
                           "mul_sign", "back_to_back", "start_while_busy"};

  initial begin
    env = new(vif);
    env.test_id   = `TEST;
    env.gen.count = `NUM_TXN;

    case (`TEST)
      0: begin t_dir = new(); env.gen.tr = t_dir; env.gen.count = t_dir.num_vec; end
      1: begin t_uni = new(); env.gen.tr = t_uni; end
      2: ;    // base mdu_txn, already created by the generator
      3: begin t_div = new(); env.gen.tr = t_div; end
      4: begin t_mul = new(); env.gen.tr = t_mul; end
      5: begin t_b2b = new(); env.gen.tr = t_b2b; end
      6: begin t_err = new(); env.gen.tr = t_err; end
      default: $fatal(1, "[TB] unknown TEST %0d", `TEST);
    endcase

    $display("[TB] test %0d (%0s): %0d transactions", `TEST, test_name[`TEST], env.gen.count);
    env.run();
  end

  // Watchdog: a working DUT needs ~40 cycles per transaction; a broken one can
  // take up to the driver/monitor timeout (100 cycles). Allow 120 per transaction.
  initial begin
    #(`NUM_TXN * 120 * 10 + 10000);
    $display("[TB] TIMEOUT: simulation did not finish");
    $display(" TEST FAILED");
    $finish;
  end

endmodule
