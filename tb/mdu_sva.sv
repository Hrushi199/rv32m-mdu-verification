// ============================================================================
// mdu_sva : concurrent assertions (SVA) for the MDU handshake
//
//   A module, instantiated in tb_top next to the DUT, that watches the same
//   pins as the monitor. It checks TIMING and PROTOCOL rules every clock; the
//   scoreboard checks VALUES. So the assertions catch the protocol bugs
//   (B7, B8, B9) at the exact cycle they happen, while the data bugs (B1-B6)
//   are the scoreboard's job.
//
//   How a concurrent assertion is evaluated:
//     - Signals are SAMPLED just before the clock edge (preponed region), so
//       at each edge they hold the same values the DUT's flops sample.
//     - A |-> B : if A holds at this edge, B must hold starting at this edge.
//       A |=> B : if A holds at this edge, B must hold starting at the NEXT edge.
//     - ##n waits n clock edges; x[*n] means x holds for n edges in a row.
//     - disable iff (rst) abandons a check while reset is high (a reset in
//       the middle of an operation must not count as a latency failure).
//     - $past(x, n) is the value x had n edges earlier.
//
//   Every failure increments 'fails'; tb_top connects it to the interface,
//   and the scoreboard report fails the test if it is not zero.
//   Trigger counters (bottom of the file) show how often each checked
//   situation really happened, so an assertion cannot "pass" only because its
//   trigger never occurred (a vacuous pass).
// ============================================================================
module mdu_sva (
  input  logic        clk,
  input  logic        rst,
  input  logic        start,
  input  logic [2:0]  op,
  input  logic [31:0] rs1,
  input  logic [31:0] rs2,
  input  logic        busy,
  input  logic        done,
  output int          fails
);

  localparam int MAX_PRINT = 10;

  // An operation is accepted at an edge where start is high and busy is low.
  // fast_in: the RISC-V special cases that must finish in 1 cycle.
  logic fast_in, accept_fast, accept_norm;
  assign fast_in     = (op[2] && rs2 == 32'd0) ||
                       ((op == 3'b100 || op == 3'b110) &&
                        rs1 == 32'h8000_0000 && rs2 == 32'hFFFF_FFFF);
  assign accept_fast = start && !busy &&  fast_in;
  assign accept_norm = start && !busy && !fast_in;

  initial fails = 0;

  function void fail(string name);
    fails++;
    if (fails <= MAX_PRINT)
      $display("[SVA] FAIL %0s at %0t", name, $time);
  endfunction

  // --------------------------------------------------------------------------
  // Assertions
  // --------------------------------------------------------------------------

  // done is a one-cycle pulse
  a_done_pulse : assert property (@(posedge clk) disable iff (rst)
    done |=> !done)
    else fail("a_done_pulse");

  // busy and done are never high together
  a_busy_done_excl : assert property (@(posedge clk) disable iff (rst)
    !(busy && done))
    else fail("a_busy_done_excl");

  // fast path: done one edge after acceptance, and busy never rises
  a_fast_latency : assert property (@(posedge clk) disable iff (rst)
    accept_fast |=> (done && !busy))
    else fail("a_fast_latency");

  // normal path: busy for exactly 33 edges, then done with busy low
  // (done is seen 34 edges after the accepting edge)
  a_norm_latency : assert property (@(posedge clk) disable iff (rst)
    accept_norm |=> busy [*33] ##1 (done && !busy))
    else fail("a_norm_latency");

  // reset (synchronous): one edge later the DUT is idle and silent
  a_reset_idle : assert property (@(posedge clk)
    rst |=> (!busy && !done))
    else fail("a_reset_idle");

  // every done belongs to an accepted operation: 1 edge after a fast one,
  // or 34 edges after a normal one. A restarted, abandoned or late operation
  // produces a done with no matching acceptance.
  a_done_has_cause : assert property (@(posedge clk) disable iff (rst)
    done |-> ($past(accept_fast, 1) || $past(accept_norm, 34)))
    else fail("a_done_has_cause");

  // --------------------------------------------------------------------------
  // Trigger counts: did each checked situation actually happen?
  //   An implication whose left side never occurs "passes" without checking
  //   anything (vacuous pass). 'cover property' would count the real
  //   occurrences, but Vivado 2022.2 xsim does not support it (it warns and
  //   ignores the statement), so the triggers are counted with plain counters.
  // --------------------------------------------------------------------------
  int n_fast, n_norm, n_busy_start, n_reset_mid;

  always @(posedge clk) begin
    if (!rst && accept_fast)  n_fast++;        // a_fast_latency was checked
    if (!rst && accept_norm)  n_norm++;        // a_norm_latency was checked
    if (!rst && start && busy) n_busy_start++; // a junk start had to be ignored
    if (rst && busy)          n_reset_mid++;   // a_reset_idle checked a busy DUT
  end

  final begin
    $display("[SVA] triggers: fast-path accepts %0d | normal accepts %0d | start while busy %0d | reset while busy %0d",
             n_fast, n_norm, n_busy_start, n_reset_mid);
  end

endmodule
