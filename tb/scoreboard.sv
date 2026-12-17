// ============================================================================
// scoreboard : checks every observed transaction against a reference model
//
//   - ref_model() uses plain SystemVerilog arithmetic, NOT the DUT's
//     shift-and-add / restoring-division algorithm, so one shared mistake
//     cannot hide a bug.
//   - Checks both the result and the latency (fast path 1, normal 34).
//   - Keeps scenario counters (in place of covergroups). Each test names the
//     counters it is meant to hit; a test only PASSES if every one of them is
//     non-zero, so a test that silently stops reaching its target fails.
//   - All counters come from values seen on the pins (via the monitor), never
//     from the generator's intentions.
// ============================================================================
class scoreboard;

  mailbox #(mdu_txn) mbx;      // from monitor
  bit                verbose = 0;

  localparam bit [31:0] INT_MIN  = 32'h8000_0000;
  localparam bit [31:0] NEG_ONE  = 32'hFFFF_FFFF;
  localparam int        LAT_FAST = 1;
  localparam int        LAT_NORM = 34;
  localparam int        MAX_ERR_PRINT = 10;

  int num_checked = 0;
  int num_errors  = 0;

  // scenario counters
  int op_count [8];
  int fast_count         = 0;   // fast-path operations
  int div_zero_count     = 0;   // DIV/DIVU/REM/REMU with rs2 == 0
  int overflow_count     = 0;   // DIV/REM with INT_MIN / -1
  int mixed_sign_count   = 0;   // MULH/DIV/REM with operands of opposite sign
  int int_min_count      = 0;   // an operand equal to INT_MIN
  int mulhsu_trap_count  = 0;   // MULHSU with rs1 < 0 and rs2 top bit set
  int back_to_back_count = 0;   // accepted the edge right after the previous done
  int busy_start_count   = 0;   // start pulses seen while busy

  function new(mailbox #(mdu_txn) mbx);
    this.mbx = mbx;
  endfunction

  // --------------------------------------------------------------------------
  // Reference model (RISC-V spec behaviour)
  //   High-word multiplies: sign-extend (or zero-extend) to 64 bits, then do a
  //   64-bit multiply. Two's-complement multiply modulo 2^64 is the same for
  //   signed and unsigned numbers, so the upper word comes out right.
  // --------------------------------------------------------------------------
  function bit [31:0] ref_model(bit [2:0] op, bit [31:0] a, bit [31:0] b);
    bit [63:0] p;
    case (op)
      3'b000: begin p = {32'b0, a} * {32'b0, b};             return p[31:0];  end // MUL
      3'b001: begin p = {{32{a[31]}}, a} * {{32{b[31]}}, b}; return p[63:32]; end // MULH
      3'b010: begin p = {{32{a[31]}}, a} * {32'b0, b};       return p[63:32]; end // MULHSU
      3'b011: begin p = {32'b0, a} * {32'b0, b};             return p[63:32]; end // MULHU
      3'b100: begin                                                               // DIV
                if (b == 0)                            return NEG_ONE;
                else if (a == INT_MIN && b == NEG_ONE) return INT_MIN;
                else                                   return $signed(a) / $signed(b);
              end
      3'b101: return (b == 0) ? NEG_ONE : a / b;                                  // DIVU
      3'b110: begin                                                               // REM
                if (b == 0)                            return a;
                else if (a == INT_MIN && b == NEG_ONE) return 32'd0;
                else                                   return $signed(a) % $signed(b);
              end
      default: return (b == 0) ? a : a % b;                                       // REMU
    endcase
  endfunction

  function bit is_fast_path(bit [2:0] op, bit [31:0] a, bit [31:0] b);
    bit div_zero = op[2] && (b == 0);
    bit overflow = (op == 3'b100 || op == 3'b110) && (a == INT_MIN) && (b == NEG_ONE);
    return div_zero || overflow;
  endfunction

  function void count_scenarios(mdu_txn tr, int exp_latency);
    op_count[tr.op]++;
    if (exp_latency == LAT_FAST) fast_count++;
    if (tr.op[2] && tr.rs2 == 0) div_zero_count++;
    if ((tr.op == 3'b100 || tr.op == 3'b110) && tr.rs1 == INT_MIN && tr.rs2 == NEG_ONE)
      overflow_count++;
    if ((tr.op == 3'b001 || tr.op == 3'b100 || tr.op == 3'b110) &&
        tr.rs1 != 0 && tr.rs2 != 0 && tr.rs1[31] != tr.rs2[31])
      mixed_sign_count++;
    if (tr.rs1 == INT_MIN || tr.rs2 == INT_MIN) int_min_count++;
    if (tr.op == 3'b010 && tr.rs1[31] && tr.rs2[31]) mulhsu_trap_count++;
    if (tr.gap == 1) back_to_back_count++;
    busy_start_count += tr.busy_starts;
  endfunction

  task run();
    mdu_txn    tr;
    bit [31:0] exp_result;
    int        exp_latency;
    forever begin
      mbx.get(tr);

      exp_result  = ref_model(tr.op, tr.rs1, tr.rs2);
      exp_latency = is_fast_path(tr.op, tr.rs1, tr.rs2) ? LAT_FAST : LAT_NORM;

      count_scenarios(tr, exp_latency);

      if (tr.result !== exp_result || tr.latency != exp_latency) begin
        num_errors++;
        if (num_errors <= MAX_ERR_PRINT)
          $display("[SCB] MISMATCH #%0d at %0t: %0s rs1=%h rs2=%h -> result=%h (exp %h) latency=%0d (exp %0d)",
                   num_errors, $time, tr.op_name(), tr.rs1, tr.rs2,
                   tr.result, exp_result, tr.latency, exp_latency);
      end
      else if (verbose)
        $display("[SCB] OK %0s rs1=%h rs2=%h -> %h", tr.op_name(), tr.rs1, tr.rs2, tr.result);

      num_checked++;
    end
  endtask

  // --------------------------------------------------------------------------
  // Scenario targets per test
  // --------------------------------------------------------------------------
  int targets_missed;

  function void need(string name, int value);
    if (value == 0) begin
      targets_missed++;
      $display(" TARGET MISSED: %0s was never exercised", name);
    end
  endfunction

  function void need_ops(int first, int last);
    for (int i = first; i <= last; i++)
      need($sformatf("op %0d", i), op_count[i]);
  endfunction

  function void check_targets(int test_id);
    targets_missed = 0;
    case (test_id)
      0: begin   // directed
           need_ops(0, 7);
           need("divide-by-zero", div_zero_count);
           need("overflow", overflow_count);
           need("mixed-sign", mixed_sign_count);
           need("INT_MIN operand", int_min_count);
           need("MULHSU sign trap", mulhsu_trap_count);
         end
      1: begin   // uniform
           need_ops(0, 7);
           need("mixed-sign", mixed_sign_count);
         end
      2: begin   // corner-weighted
           need_ops(0, 7);
           need("divide-by-zero", div_zero_count);
           need("overflow", overflow_count);
           need("mixed-sign", mixed_sign_count);
           need("INT_MIN operand", int_min_count);
           need("MULHSU sign trap", mulhsu_trap_count);
           need("back-to-back", back_to_back_count);
         end
      3: begin   // divide special cases
           need_ops(4, 7);
           need("divide-by-zero", div_zero_count);
           need("overflow", overflow_count);
           need("mixed-sign", mixed_sign_count);
         end
      4: begin   // multiply signs
           need_ops(0, 3);
           need("INT_MIN operand", int_min_count);
           need("MULHSU sign trap", mulhsu_trap_count);
           need("mixed-sign", mixed_sign_count);
         end
      5: begin   // back-to-back
           need_ops(0, 7);
           need("back-to-back", back_to_back_count);
         end
      6: begin   // start while busy
           need_ops(0, 7);
           need("start while busy", busy_start_count);
         end
      default: begin
           targets_missed++;
           $display(" TARGET MISSED: unknown test id %0d", test_id);
         end
    endcase
  endfunction

  function void report(int expected_count, int test_id);
    $display("==================================================");
    $display(" SCOREBOARD REPORT");
    $display("--------------------------------------------------");
    $display(" transactions checked : %0d (expected %0d)", num_checked, expected_count);
    $display(" mismatches           : %0d", num_errors);
    $display("--------------------------------------------------");
    $display(" MUL %0d | MULH %0d | MULHSU %0d | MULHU %0d",
             op_count[0], op_count[1], op_count[2], op_count[3]);
    $display(" DIV %0d | DIVU %0d | REM %0d | REMU %0d",
             op_count[4], op_count[5], op_count[6], op_count[7]);
    $display(" fast path %0d | divide-by-zero %0d | overflow %0d",
             fast_count, div_zero_count, overflow_count);
    $display(" mixed-sign %0d | INT_MIN operand %0d | MULHSU sign trap %0d",
             mixed_sign_count, int_min_count, mulhsu_trap_count);
    $display(" back-to-back %0d | start while busy %0d",
             back_to_back_count, busy_start_count);
    $display("--------------------------------------------------");
    check_targets(test_id);
    if (num_errors == 0 && num_checked == expected_count && targets_missed == 0)
      $display(" TEST PASSED");
    else
      $display(" TEST FAILED");
    $display("==================================================");
  endfunction

endclass
