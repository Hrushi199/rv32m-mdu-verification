// ============================================================================
// environment : builds and connects every component
//
//   generator --gen2drv--> driver --> DUT --> monitor --mon2scb--> scoreboard
//       ^                    |
//       +----- drvnext ------+
//
//   run() = pre_test (reset) -> test (all components in parallel) -> post_test
// ============================================================================
class environment;

  generator          gen;
  driver             drv;
  monitor            mon;
  scoreboard         scb;

  mailbox #(mdu_txn) gen2drv;
  mailbox #(mdu_txn) mon2scb;
  event              drvnext;

  virtual mdu_if     vif;
  int                test_id = 2;

  function new(virtual mdu_if vif);
    this.vif = vif;

    gen2drv = new();
    mon2scb = new();

    gen = new(gen2drv);
    drv = new(gen2drv);
    mon = new(mon2scb);
    scb = new(mon2scb);

    drv.vif = vif;               // full interface handle -> modport handles
    mon.vif = vif;

    gen.drvnext = drvnext;       // generator and driver share one event
    drv.drvnext = drvnext;
  endfunction

  task pre_test();
    drv.reset();
  endtask

  // Driver, monitor and scoreboard run forever; join_any returns once the
  // generator has sent (and the driver has finished) every transaction.
  task test();
    fork
      gen.run();
      drv.run();
      mon.run();
      scb.run();
    join_any
  endtask

  task post_test();
    wait (gen.done.triggered);
    wait (scb.num_checked == gen.count);    // last result has been checked
    $display("[ENV] start pulses injected by driver: %0d, mid-operation resets: %0d",
             drv.num_injected, drv.num_resets);
    scb.report(gen.count, test_id, vif.sva_fails);
    $finish;
  endtask

  task run();
    pre_test();
    test();
    post_test();
  endtask

endclass
