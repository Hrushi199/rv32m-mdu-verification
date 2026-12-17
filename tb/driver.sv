// ============================================================================
// driver : turns transactions into pin activity on the interface
//
//   Timing rule: every interface write is NON-BLOCKING and
//   happens right after a posedge, so the DUT sees the new value at the NEXT
//   posedge. That removes any race between the testbench and the DUT flops.
//
//   For each transaction:
//     1. wait idle_cycles clock edges
//     2. drive start=1 with op/rs1/rs2
//     3. one edge later (the accepting edge) drop start
//     4. watch every edge until done is seen; at edge 'inject_at', if the
//        DUT is still busy (a fast-path op never is):
//          - error injection: pulse start with junk inputs, or
//          - reset mid-operation: assert rst for one cycle, then leave the
//            DUT idle for QUIET_CYCLES edges (no done may appear)
//     5. tell the generator (drvnext)
// ============================================================================
class driver;

  virtual mdu_if.DRV vif;
  mailbox #(mdu_txn) mbx;      // from generator
  event              drvnext;  // to generator
  bit                verbose = 0;
  int                num_injected = 0;
  int                num_resets   = 0;

  localparam int TIMEOUT_CYCLES = 100;   // same limit as the monitor
  localparam int QUIET_CYCLES   = 40;    // same window as the monitor; > 34, so a
                                         // DUT that ignored the reset would pulse done

  function new(mailbox #(mdu_txn) mbx);
    this.mbx = mbx;
  endfunction

  // Hold reset for 5 cycles with all inputs at a known value
  task reset();
    vif.rst   <= 1'b1;
    vif.start <= 1'b0;
    vif.op    <= 3'd0;
    vif.rs1   <= 32'd0;
    vif.rs2   <= 32'd0;
    repeat (5) @(posedge vif.clk);
    vif.rst   <= 1'b0;
    @(posedge vif.clk);
    $display("[DRV] reset done at %0t", $time);
  endtask

  task run();
    mdu_txn tr;
    int     edge_cnt;
    forever begin
      mbx.get(tr);

      repeat (tr.idle_cycles) @(posedge vif.clk);

      // DUT is idle here: either just out of reset or done was just seen
      vif.start <= 1'b1;
      vif.op    <= tr.op;
      vif.rs1   <= tr.rs1;
      vif.rs2   <= tr.rs2;
      @(posedge vif.clk);              // accepting edge
      vif.start <= 1'b0;

      // done is a one-cycle pulse: check it at every edge after acceptance
      edge_cnt = 0;
      forever begin
        @(posedge vif.clk);
        edge_cnt++;
        vif.start <= 1'b0;             // ends an injected pulse after one cycle
        if (vif.done === 1'b1)
          break;
        if (edge_cnt >= TIMEOUT_CYCLES) begin
          // a broken DUT must not hang the run: the monitor reports the
          // missing done to the scoreboard, the driver just moves on
          $display("[DRV] no done %0d edges after start at %0t, moving on", edge_cnt, $time);
          break;
        end
        if (tr.inject_busy_start && edge_cnt == tr.inject_at && vif.busy === 1'b1) begin
          vif.start <= 1'b1;           // must be ignored by the DUT
          vif.op    <= tr.junk_op;
          vif.rs1   <= tr.junk_rs1;
          vif.rs2   <= tr.junk_rs2;
          num_injected++;
        end
        if (tr.reset_mid_op && edge_cnt == tr.inject_at && vif.busy === 1'b1) begin
          vif.rst <= 1'b1;             // the DUT samples it at the next edge
          @(posedge vif.clk);
          vif.rst <= 1'b0;
          repeat (QUIET_CYCLES) @(posedge vif.clk);
          num_resets++;
          break;                       // this operation will never finish
        end
      end

      if (verbose) tr.display("DRV");
      -> drvnext;
    end
  endtask

endclass
