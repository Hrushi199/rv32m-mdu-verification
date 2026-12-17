// ============================================================================
// monitor : passive. Watches the pins only, never the driver.
//
//   - An operation is ACCEPTED at a posedge where start==1 and busy==0.
//     Values read right at a posedge are the values the DUT flops sample at
//     that same edge, because the DUT's own updates are non-blocking.
//   - It then counts edges until done is seen; that count is the latency
//     (1 for the fast path, 34 for normal operations).
//   - It also records:
//       gap         - edges since the previous done (1 = back-to-back)
//       busy_starts - start pulses seen while the DUT was busy
//   - If rst is seen before done, the operation was cut off (aborted). The
//     monitor then watches the next QUIET_CYCLES edges and counts every edge
//     on which busy or done is high (quiet_errs); a correct DUT stays silent.
//   - It sends the completed (or aborted) transaction to the scoreboard.
// ============================================================================
class monitor;

  virtual mdu_if.MON vif;
  mailbox #(mdu_txn) mbx;      // to scoreboard
  bit                verbose = 0;

  localparam int TIMEOUT_CYCLES = 100;
  localparam int QUIET_CYCLES   = 40;   // same window as the driver

  int edges_since_done = 1000; // large until the first operation finishes

  function new(mailbox #(mdu_txn) mbx);
    this.mbx = mbx;
  endfunction

  task run();
    mdu_txn tr;
    int     cycles;
    forever begin
      @(posedge vif.clk);
      edges_since_done++;
      if (vif.rst !== 1'b0) continue;

      if (vif.start === 1'b1 && vif.busy === 1'b0) begin
        tr             = new();
        tr.op          = vif.op;
        tr.rs1         = vif.rs1;
        tr.rs2         = vif.rs2;
        tr.gap         = edges_since_done;
        tr.busy_starts = 0;
        tr.aborted     = 0;
        tr.quiet_errs  = 0;

        cycles = 0;
        do begin
          @(posedge vif.clk);
          cycles++;
          if (vif.rst === 1'b1) begin
            tr.aborted = 1;             // reset sampled at this edge
            break;
          end
          if (vif.start === 1'b1 && vif.busy === 1'b1)
            tr.busy_starts++;
        end while (vif.done !== 1'b1 && cycles < TIMEOUT_CYCLES);

        if (tr.aborted) begin
          // the DUT has just been reset: it must stay idle and never pulse done
          repeat (QUIET_CYCLES) begin
            @(posedge vif.clk);
            if (vif.busy !== 1'b0 || vif.done !== 1'b0)
              tr.quiet_errs++;
          end
          tr.result        = vif.result;
          tr.latency       = -1;
          edges_since_done = 1000;      // no done: the next op is not back-to-back
        end
        else begin
          tr.result  = vif.result;
          tr.latency = (vif.done === 1'b1) ? cycles : -1;  // -1 = never finished
          edges_since_done = 0;
        end
        if (verbose) tr.display("MON");
        mbx.put(tr);
      end
    end
  endtask

endclass
