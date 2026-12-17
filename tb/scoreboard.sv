// ============================================================================
// scoreboard : checks every observed transaction against a reference model
//
//   - ref_model() uses plain SystemVerilog arithmetic, NOT the DUT's
//     shift-and-add / restoring-division algorithm, so one shared mistake
//     cannot hide a bug.
//   - Checks both the result and the latency (fast path 1, normal 34).
//   - An operation cut off by a reset (aborted) has no result to check;
//     instead the DUT must have stayed idle and silent afterwards.
//   - Functional coverage lives in mdu_coverage (tb/coverage.sv); each test
//     names the coverpoints it must close, and only PASSES if all reach 100%.
//   - A test also fails if any handshake assertion (tb/mdu_sva.sv) failed.
// ============================================================================
class scoreboard;

  mailbox #(mdu_txn) mbx;      // from monitor
  bit                verbose = 0;
  mdu_coverage       cov;

  localparam bit [31:0] INT_MIN  = 32'h8000_0000;
  localparam bit [31:0] NEG_ONE  = 32'hFFFF_FFFF;
  localparam int        LAT_FAST = 1;
  localparam int        LAT_NORM = 34;
  localparam int        MAX_ERR_PRINT = 10;

  int num_checked = 0;
  int num_errors  = 0;
  int num_fast    = 0;         // completed on the fast path
  int num_aborted = 0;         // cut off by a reset

  function new(mailbox #(mdu_txn) mbx);
    this.mbx = mbx;
    cov      = new();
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

  task run();
    mdu_txn    tr;
    bit [31:0] exp_result;
    int        exp_latency;
    forever begin
      mbx.get(tr);
      cov.sample(tr);

      if (tr.aborted) begin
        // reset mid-operation: busy must drop and done must never come
        num_aborted++;
        if (tr.quiet_errs != 0) begin
          num_errors++;
          if (num_errors <= MAX_ERR_PRINT)
            $display("[SCB] MISMATCH #%0d at %0t: %0s rs1=%h rs2=%h -> reset mid-operation, but busy/done high on %0d edges after it",
                     num_errors, $time, tr.op_name(), tr.rs1, tr.rs2, tr.quiet_errs);
        end
        else if (verbose)
          $display("[SCB] OK %0s reset mid-operation, DUT stayed idle", tr.op_name());
      end
      else begin
        exp_result  = ref_model(tr.op, tr.rs1, tr.rs2);
        exp_latency = is_fast_path(tr.op, tr.rs1, tr.rs2) ? LAT_FAST : LAT_NORM;
        if (exp_latency == LAT_FAST) num_fast++;

        if (tr.result !== exp_result || tr.latency != exp_latency) begin
          num_errors++;
          if (num_errors <= MAX_ERR_PRINT)
            $display("[SCB] MISMATCH #%0d at %0t: %0s rs1=%h rs2=%h -> result=%h (exp %h) latency=%0d (exp %0d)",
                     num_errors, $time, tr.op_name(), tr.rs1, tr.rs2,
                     tr.result, exp_result, tr.latency, exp_latency);
        end
        else if (verbose)
          $display("[SCB] OK %0s rs1=%h rs2=%h -> %h", tr.op_name(), tr.rs1, tr.rs2, tr.result);
      end

      num_checked++;
    end
  endtask

  // sva_fails: assertion failures counted by mdu_sva (passed in by the environment)
  function void report(int expected_count, int test_id, int sva_fails);
    $display("==================================================");
    $display(" SCOREBOARD REPORT");
    $display("--------------------------------------------------");
    $display(" transactions checked : %0d (expected %0d)", num_checked, expected_count);
    $display(" mismatches           : %0d", num_errors);
    $display(" assertion failures   : %0d", sva_fails);
    $display(" fast path %0d | aborted by reset %0d", num_fast, num_aborted);
    $display("--------------------------------------------------");
    cov.report();
    $display("--------------------------------------------------");
    cov.check_goals(test_id);
    if (num_errors == 0 && sva_fails == 0 && num_checked == expected_count &&
        cov.goals_missed == 0)
      $display(" TEST PASSED");
    else
      $display(" TEST FAILED");
    $display("==================================================");
  endfunction

endclass
