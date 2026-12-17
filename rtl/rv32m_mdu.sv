// ============================================================================
// rv32m_mdu : RISC-V M-extension multiply/divide unit (standalone, multi-cycle)
//
//   op (= RISC-V funct3)
//     000 MUL     low  32 bits of rs1*rs2
//     001 MULH    high 32 bits, signed   x signed
//     010 MULHSU  high 32 bits, signed   x unsigned
//     011 MULHU   high 32 bits, unsigned x unsigned
//     100 DIV     signed quotient   (rounded toward zero)
//     101 DIVU    unsigned quotient
//     110 REM     signed remainder  (sign follows the dividend)
//     111 REMU    unsigned remainder
//
//   Handshake
//     - start is accepted only when busy == 0
//     - done is a one-cycle pulse; result is held until the next accepted start
//     - start while busy is ignored
//
//   Latency (clock edges from the accepting edge up to the edge that sets done)
//     - fast path  (divide by zero, signed overflow) : 1
//     - normal path (everything else)                : 34
//         1 accept edge + 32 iteration edges + 1 sign-fix edge
//
//   Algorithm
//     - Operands are converted to magnitudes (absolute values) first.
//     - Multiply : 32-step shift-and-add on the magnitudes -> 64-bit product.
//     - Divide   : 32-step restoring division on the magnitudes.
//     - Sign fix : product/quotient negated if operand signs differ,
//                  remainder takes the sign of the dividend.
//
//   Planted bugs (for checking the testbench, Milestone 4)
//     Compiling with `define BUG_1 .. BUG_9 switches ONE deliberate bug on.
//     With none defined (the default) the design is correct.
//       BUG_1  DIV/DIVU by zero returns 0
//       BUG_2  REM/REMU by zero returns 0
//       BUG_3  DIV overflow (INT_MIN / -1) returns 0x7FFF_FFFF
//       BUG_4  remainder sign follows the divisor
//       BUG_5  MULHSU reads rs2 as signed
//       BUG_6  MULHU reads both operands as signed
//       BUG_7  start while busy restarts the operation
//       BUG_8  DIVU by zero skips the fast path (right value, wrong latency)
//       BUG_9  reset does not clear the FSM state: a reset in the middle of
//              an operation drops busy, but the FSM keeps running and later
//              pulses done. Power-on still works, because the X state falls
//              into the case statement's default branch and goes to IDLE.
// ============================================================================
`timescale 1ns/1ps

module rv32m_mdu (
  input  logic        clk,
  input  logic        rst,      // synchronous, active-high
  input  logic        start,
  input  logic [2:0]  op,
  input  logic [31:0] rs1,
  input  logic [31:0] rs2,
  output logic        busy,
  output logic        done,
  output logic [31:0] result
);

  // --------------------------------------------------------------------------
  // Operation encodings
  // --------------------------------------------------------------------------
  localparam logic [2:0] OP_MUL    = 3'b000;
  localparam logic [2:0] OP_MULH   = 3'b001;
  localparam logic [2:0] OP_MULHSU = 3'b010;
  localparam logic [2:0] OP_MULHU  = 3'b011;
  localparam logic [2:0] OP_DIV    = 3'b100;
  localparam logic [2:0] OP_DIVU   = 3'b101;
  localparam logic [2:0] OP_REM    = 3'b110;
  localparam logic [2:0] OP_REMU   = 3'b111;

  localparam logic [31:0] INT_MIN = 32'h8000_0000;
  localparam logic [31:0] NEG_ONE = 32'hFFFF_FFFF;

  // --------------------------------------------------------------------------
  // States
  // --------------------------------------------------------------------------
  localparam logic [1:0] S_IDLE   = 2'd0;
  localparam logic [1:0] S_RUN    = 2'd1;
  localparam logic [1:0] S_FINISH = 2'd2;

  logic [1:0]  state;
  logic [4:0]  cnt;          // iteration counter 0..31
  logic [2:0]  op_r;         // latched operation
  logic        neg_r;        // negate the final result?

  // multiply datapath
  logic [63:0] acc;          // running product
  logic [63:0] mcand;        // multiplicand, shifted left each step
  logic [31:0] mplier;       // multiplier, shifted right each step

  // divide datapath
  logic [31:0] rem;          // partial remainder
  logic [31:0] quo;          // dividend shifts out of the top, quotient bits shift in
  logic [31:0] divisor;

  // --------------------------------------------------------------------------
  // Input decode (only used on the accepting edge)
  // --------------------------------------------------------------------------
  logic        a_signed, b_signed;
  logic        a_neg, b_neg;
  logic [31:0] a_mag, b_mag;
  logic        neg_in;
  logic        div_by_zero, overflow;
  logic [31:0] fast_result;

  always_comb begin
    // Which operands are interpreted as signed?
    // MUL (low word) is the same for signed and unsigned, so treat it unsigned.
    a_signed = (op == OP_MULH) || (op == OP_MULHSU) || (op == OP_DIV) || (op == OP_REM);
    b_signed = (op == OP_MULH) || (op == OP_DIV)    || (op == OP_REM);
`ifdef BUG_5
    b_signed = b_signed || (op == OP_MULHSU);     // PLANTED BUG 5: MULHSU reads rs2 as signed
`endif
`ifdef BUG_6
    a_signed = a_signed || (op == OP_MULHU);      // PLANTED BUG 6: MULHU reads both as signed
    b_signed = b_signed || (op == OP_MULHU);
`endif

    a_neg = a_signed & rs1[31];
    b_neg = b_signed & rs2[31];

    // Magnitudes. -INT_MIN = 32'h8000_0000, which is the correct unsigned magnitude 2^31.
    a_mag = a_neg ? -rs1 : rs1;
    b_mag = b_neg ? -rs2 : rs2;

    // Remainder follows the dividend's sign; everything else is negative if signs differ.
    neg_in = (op == OP_REM) ? a_neg : (a_neg ^ b_neg);
`ifdef BUG_4
    if (op == OP_REM) neg_in = b_neg;             // PLANTED BUG 4: remainder sign follows the divisor
`endif

    // Fast-path cases from the RISC-V spec
    div_by_zero = op[2] && (rs2 == 32'd0);
    overflow    = ((op == OP_DIV) || (op == OP_REM)) && (rs1 == INT_MIN) && (rs2 == NEG_ONE);
`ifdef BUG_8
    div_by_zero = div_by_zero && (op != OP_DIVU); // PLANTED BUG 8: DIVU by zero skips the fast path
`endif

    if (div_by_zero)
      fast_result = op[1] ? rs1 : NEG_ONE;     // REM/REMU -> dividend, DIV/DIVU -> all ones
    else
      fast_result = op[1] ? 32'd0 : INT_MIN;   // overflow: REM -> 0, DIV -> INT_MIN
`ifdef BUG_1
    if (div_by_zero && !op[1]) fast_result = 32'd0;          // PLANTED BUG 1: DIV/DIVU by 0 -> 0
`endif
`ifdef BUG_2
    if (div_by_zero &&  op[1]) fast_result = 32'd0;          // PLANTED BUG 2: REM/REMU by 0 -> 0
`endif
`ifdef BUG_3
    if (!div_by_zero && !op[1]) fast_result = 32'h7FFF_FFFF; // PLANTED BUG 3: DIV overflow saturates
`endif
  end

  // --------------------------------------------------------------------------
  // One restoring-division step
  // --------------------------------------------------------------------------
  logic [32:0] rem_shift;    // 33 bits: partial remainder can reach 2*divisor-1
  logic [32:0] rem_sub;

  always_comb begin
    rem_shift = {rem, quo[31]};                 // bring down the next dividend bit
    rem_sub   = rem_shift - {1'b0, divisor};    // trial subtraction
  end

  // --------------------------------------------------------------------------
  // Final sign correction
  // --------------------------------------------------------------------------
  logic [63:0] prod_fixed;
  logic [31:0] quo_fixed, rem_fixed;
  logic [31:0] final_result;

  always_comb begin
    prod_fixed = neg_r ? -acc : acc;
    quo_fixed  = neg_r ? -quo : quo;
    rem_fixed  = neg_r ? -rem : rem;

    case (op_r)
      OP_MUL                       : final_result = prod_fixed[31:0];
      OP_MULH, OP_MULHSU, OP_MULHU : final_result = prod_fixed[63:32];
      OP_DIV,  OP_DIVU             : final_result = quo_fixed;
      default                      : final_result = rem_fixed;    // REM, REMU
    endcase
  end

  // --------------------------------------------------------------------------
  // Control + datapath registers
  // --------------------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (rst) begin
      state   <= S_IDLE;
`ifdef BUG_9
      state   <= state;    // PLANTED BUG 9: reset does not clear the FSM state
`endif
      busy    <= 1'b0;
      done    <= 1'b0;
      result  <= 32'd0;
      cnt     <= 5'd0;
      op_r    <= 3'd0;
      neg_r   <= 1'b0;
      acc     <= 64'd0;
      mcand   <= 64'd0;
      mplier  <= 32'd0;
      rem     <= 32'd0;
      quo     <= 32'd0;
      divisor <= 32'd0;
    end
    else begin
      done <= 1'b0;                              // done is a one-cycle pulse

      case (state)
        // ------------------------------------------------------------------
        S_IDLE: begin
          if (start) begin
            op_r  <= op;
            neg_r <= neg_in;

            if (div_by_zero || overflow) begin
              // fast path: answer immediately, never go busy
              result <= fast_result;
              done   <= 1'b1;
            end
            else begin
              busy    <= 1'b1;
              state   <= S_RUN;
              cnt     <= 5'd0;
              acc     <= 64'd0;
              mcand   <= {32'd0, a_mag};
              mplier  <= b_mag;
              rem     <= 32'd0;
              quo     <= a_mag;
              divisor <= b_mag;
            end
          end
        end

        // ------------------------------------------------------------------
        S_RUN: begin
          if (op_r[2] == 1'b0) begin
            // shift-and-add multiply step
            if (mplier[0])
              acc <= acc + mcand;
            mcand  <= mcand << 1;
            mplier <= mplier >> 1;
          end
          else begin
            // restoring divide step
            if (rem_sub[32] == 1'b0) begin       // rem_shift >= divisor
              rem <= rem_sub[31:0];
              quo <= {quo[30:0], 1'b1};
            end
            else begin                            // too small: restore
              rem <= rem_shift[31:0];
              quo <= {quo[30:0], 1'b0};
            end
          end

          cnt <= cnt + 5'd1;
          if (cnt == 5'd31)
            state <= S_FINISH;
`ifdef BUG_7
          // PLANTED BUG 7: start while busy restarts the operation with the new
          // inputs (these later non-blocking assignments override the step above)
          if (start) begin
            op_r    <= op;
            neg_r   <= neg_in;
            state   <= S_RUN;
            cnt     <= 5'd0;
            acc     <= 64'd0;
            mcand   <= {32'd0, a_mag};
            mplier  <= b_mag;
            rem     <= 32'd0;
            quo     <= a_mag;
            divisor <= b_mag;
          end
`endif
        end

        // ------------------------------------------------------------------
        S_FINISH: begin
          result <= final_result;
          done   <= 1'b1;
          busy   <= 1'b0;
          state  <= S_IDLE;
        end

        default: state <= S_IDLE;
      endcase
    end
  end

endmodule
