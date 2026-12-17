// ============================================================================
// generator : creates 'count' randomized transactions
//
//   - ONE transaction object is randomized repeatedly and a deep COPY is sent
//     each time.
//     Re-using one object is also what makes 'randc op' cycle through all 8 ops.
//   - Waits on 'drvnext' so it never runs ahead of the driver.
//   - Triggers 'done' after the last transaction.
// ============================================================================
class generator;

  mdu_txn            tr;       // can be swapped for a derived class (polymorphism)
  mailbox #(mdu_txn) mbx;      // to driver
  event              drvnext;  // driver finished one transaction
  event              done;     // all transactions sent
  int                count = 0;
  bit                verbose = 0;

  function new(mailbox #(mdu_txn) mbx);
    this.mbx = mbx;
    tr = new();
  endfunction

  task run();
    repeat (count) begin
      assert (tr.randomize()) else $fatal(1, "[GEN] randomization failed");
      mbx.put(tr.copy());
      if (verbose) tr.display("GEN");
      @(drvnext);
    end
    -> done;
  endtask

endclass
