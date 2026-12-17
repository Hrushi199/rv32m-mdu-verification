// ============================================================================
// mdu_directed_tb : Milestone 1 sanity testbench (module-level, directed)
//
//   - 32 hand-computed vectors stored in fixed-size arrays
//   - Each vector checks the result AND the latency (fast path = 1, normal = 34)
//   - Inputs are driven and outputs sampled on the NEGEDGE, so the testbench
//     never races with the DUT's posedge flops.
//   - Vectors run back-to-back: the next start is driven in the same cycle
//     that done is seen.
// ============================================================================
`timescale 1ns/1ps

module mdu_directed_tb;

  localparam int NUM_VEC  = 32;
  localparam int LAT_FAST = 1;
  localparam int LAT_NORM = 34;

  // --------------------------------------------------------------------------
  // DUT signals
  // --------------------------------------------------------------------------
  logic        clk = 0;
  logic        rst;
  logic        start;
  logic [2:0]  op;
  logic [31:0] rs1, rs2;
  logic        busy, done;
  logic [31:0] result;

  rv32m_mdu dut (
    .clk(clk), .rst(rst), .start(start), .op(op),
    .rs1(rs1), .rs2(rs2), .busy(busy), .done(done), .result(result)
  );

  always #5 clk = ~clk;     // 100 MHz

  // --------------------------------------------------------------------------
  // Vector table (fixed-size arrays)
  // --------------------------------------------------------------------------
  bit [2:0]  v_op  [NUM_VEC];
  bit [31:0] v_rs1 [NUM_VEC];
  bit [31:0] v_rs2 [NUM_VEC];
  bit [31:0] v_exp [NUM_VEC];
  int        v_lat [NUM_VEC];

  int pass_count = 0;
  int fail_count = 0;

  task automatic set_vec(int i, bit [2:0] o, bit [31:0] a, bit [31:0] b,
                         bit [31:0] e, int lat);
    v_op[i]  = o;
    v_rs1[i] = a;
    v_rs2[i] = b;
    v_exp[i] = e;
    v_lat[i] = lat;
  endtask

  initial begin
    //        idx  op      rs1            rs2            expected       latency
    // ---------------------------------- MUL (low word)
    set_vec( 0, 3'b000, 32'd7,         32'd3,         32'd21,        LAT_NORM);  //  7 * 3
    set_vec( 1, 3'b000, 32'hFFFF_FFF9, 32'd3,         32'hFFFF_FFEB, LAT_NORM);  // -7 * 3 = -21
    set_vec( 2, 3'b000, 32'h8000_0000, 32'd2,         32'h0000_0000, LAT_NORM);  // low word wraps
    set_vec( 3, 3'b000, 32'hFFFF_FFFF, 32'hFFFF_FFFF, 32'h0000_0001, LAT_NORM);  // (-1)*(-1)
    // ---------------------------------- MULH (signed x signed)
    set_vec( 4, 3'b001, 32'hFFFF_FFFF, 32'hFFFF_FFFF, 32'h0000_0000, LAT_NORM);  // 1 -> high 0
    set_vec( 5, 3'b001, 32'h8000_0000, 32'h8000_0000, 32'h4000_0000, LAT_NORM);  // 2^62
    set_vec( 6, 3'b001, 32'hFFFF_FFF9, 32'd3,         32'hFFFF_FFFF, LAT_NORM);  // -21 -> high all ones
    set_vec( 7, 3'b001, 32'h7FFF_FFFF, 32'h7FFF_FFFF, 32'h3FFF_FFFF, LAT_NORM);  // (2^31-1)^2
    // ---------------------------------- MULHSU (signed x unsigned)
    set_vec( 8, 3'b010, 32'hFFFF_FFFF, 32'hFFFF_FFFF, 32'hFFFF_FFFF, LAT_NORM);  // -1 * (2^32-1)
    set_vec( 9, 3'b010, 32'd2,         32'h8000_0000, 32'h0000_0001, LAT_NORM);  // 2 * 2^31 = 2^32
    set_vec(10, 3'b010, 32'h8000_0000, 32'hFFFF_FFFF, 32'h8000_0000, LAT_NORM);  // -2^31 * (2^32-1)
    // ---------------------------------- MULHU (unsigned x unsigned)
    set_vec(11, 3'b011, 32'hFFFF_FFFF, 32'hFFFF_FFFF, 32'hFFFF_FFFE, LAT_NORM);
    set_vec(12, 3'b011, 32'h8000_0000, 32'd2,         32'h0000_0001, LAT_NORM);
    // ---------------------------------- DIV (signed)
    set_vec(13, 3'b100, 32'hFFFF_FFF9, 32'd2,         32'hFFFF_FFFD, LAT_NORM);  // -7 /  2 = -3
    set_vec(14, 3'b100, 32'd7,         32'hFFFF_FFFE, 32'hFFFF_FFFD, LAT_NORM);  //  7 / -2 = -3
    set_vec(15, 3'b100, 32'hFFFF_FFF9, 32'hFFFF_FFFE, 32'd3,         LAT_NORM);  // -7 / -2 =  3
    set_vec(16, 3'b100, 32'd20,        32'd3,         32'd6,         LAT_NORM);  // 20 /  3 =  6
    set_vec(17, 3'b100, 32'd5,         32'd0,         32'hFFFF_FFFF, LAT_FAST);  // divide by zero
    set_vec(18, 3'b100, 32'h8000_0000, 32'hFFFF_FFFF, 32'h8000_0000, LAT_FAST);  // overflow
    set_vec(19, 3'b100, 32'h8000_0000, 32'd1,         32'h8000_0000, LAT_NORM);  // INT_MIN / 1
    // ---------------------------------- DIVU (unsigned)
    set_vec(20, 3'b101, 32'hFFFF_FFFF, 32'd2,         32'h7FFF_FFFF, LAT_NORM);
    set_vec(21, 3'b101, 32'd7,         32'd0,         32'hFFFF_FFFF, LAT_FAST);  // divide by zero
    set_vec(22, 3'b101, 32'h8000_0000, 32'hFFFF_FFFF, 32'd0,         LAT_NORM);  // no overflow when unsigned
    // ---------------------------------- REM (signed, sign follows dividend)
    set_vec(23, 3'b110, 32'hFFFF_FFF9, 32'd2,         32'hFFFF_FFFF, LAT_NORM);  // -7 %  2 = -1
    set_vec(24, 3'b110, 32'd7,         32'hFFFF_FFFE, 32'd1,         LAT_NORM);  //  7 % -2 =  1
    set_vec(25, 3'b110, 32'hFFFF_FFF9, 32'hFFFF_FFFE, 32'hFFFF_FFFF, LAT_NORM);  // -7 % -2 = -1
    set_vec(26, 3'b110, 32'd5,         32'd0,         32'd5,         LAT_FAST);  // rem by zero -> dividend
    set_vec(27, 3'b110, 32'hFFFF_FFFB, 32'd0,         32'hFFFF_FFFB, LAT_FAST);  // -5 % 0 = -5
    set_vec(28, 3'b110, 32'h8000_0000, 32'hFFFF_FFFF, 32'd0,         LAT_FAST);  // overflow -> 0
    // ---------------------------------- REMU (unsigned)
    set_vec(29, 3'b111, 32'hFFFF_FFFF, 32'd10,        32'd5,         LAT_NORM);  // 4294967295 % 10
    set_vec(30, 3'b111, 32'd7,         32'd0,         32'd7,         LAT_FAST);  // rem by zero -> dividend
    set_vec(31, 3'b111, 32'h8000_0000, 32'd3,         32'd2,         LAT_NORM);  // 2^31 % 3
  end

  // --------------------------------------------------------------------------
  // Run one vector: drive on negedge, count edges until done, check
  // --------------------------------------------------------------------------
  task automatic run_vec(int i);
    int cycles;

    // drive (we are at a negedge here)
    start = 1'b1;
    op    = v_op[i];
    rs1   = v_rs1[i];
    rs2   = v_rs2[i];

    @(negedge clk);           // the accepting posedge happened in between
    start  = 1'b0;
    op     = 3'bxxx;          // garbage after acceptance must not matter
    rs1    = 32'hxxxx_xxxx;
    rs2    = 32'hxxxx_xxxx;
    cycles = 1;

    while (done !== 1'b1) begin
      @(negedge clk);
      cycles++;
      if (cycles > 100) begin
        $display("[FAIL] vec %0d : timeout waiting for done", i);
        fail_count++;
        return;
      end
    end

    if (result === v_exp[i] && cycles == v_lat[i]) begin
      pass_count++;
      $display("[PASS] vec %2d op=%b rs1=%h rs2=%h -> result=%h latency=%0d",
               i, v_op[i], v_rs1[i], v_rs2[i], result, cycles);
    end
    else begin
      fail_count++;
      $display("[FAIL] vec %2d op=%b rs1=%h rs2=%h -> result=%h (exp %h) latency=%0d (exp %0d)",
               i, v_op[i], v_rs1[i], v_rs2[i], result, v_exp[i], cycles, v_lat[i]);
    end
  endtask

  // --------------------------------------------------------------------------
  // Main sequence
  // --------------------------------------------------------------------------
  initial begin
    rst   = 1'b1;
    start = 1'b0;
    op    = 3'd0;
    rs1   = 32'd0;
    rs2   = 32'd0;

    repeat (3) @(negedge clk);
    rst = 1'b0;
    @(negedge clk);

    if (busy !== 1'b0 || done !== 1'b0)
      $display("[FAIL] DUT not idle after reset (busy=%b done=%b)", busy, done);

    for (int i = 0; i < NUM_VEC; i++)
      run_vec(i);           // back-to-back: next start driven on the done cycle

    $display("--------------------------------------------------");
    $display(" Directed sanity: %0d passed, %0d failed (of %0d)", pass_count, fail_count, NUM_VEC);
    if (fail_count == 0 && pass_count == NUM_VEC)
      $display(" TEST PASSED");
    else
      $display(" TEST FAILED");
    $display("--------------------------------------------------");
    $finish;
  end

endmodule
