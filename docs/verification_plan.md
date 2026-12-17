# Verification plan: `rv32m_mdu`

## 1. DUT specification

### 1.1 Ports

| Port | Dir | Width | Meaning |
|---|---|---|---|
| `clk` | in | 1 | Clock |
| `rst` | in | 1 | Synchronous, active-high reset |
| `start` | in | 1 | Request a new operation (accepted only when `busy == 0`) |
| `op` | in | 3 | Operation select (= RISC-V `funct3`) |
| `rs1` | in | 32 | Operand 1 (multiplicand / dividend) |
| `rs2` | in | 32 | Operand 2 (multiplier / divisor) |
| `busy` | out | 1 | High while an operation is in progress |
| `done` | out | 1 | One-cycle pulse when `result` is valid |
| `result` | out | 32 | Result; held stable until the next accepted `start` |

### 1.2 Operations

| `op` | Name | Result |
|---|---|---|
| 000 | `MUL` | low 32 bits of rs1 × rs2 |
| 001 | `MULH` | high 32 bits, signed × signed |
| 010 | `MULHSU` | high 32 bits, signed rs1 × unsigned rs2 |
| 011 | `MULHU` | high 32 bits, unsigned × unsigned |
| 100 | `DIV` | signed quotient, rounded toward zero |
| 101 | `DIVU` | unsigned quotient |
| 110 | `REM` | signed remainder (sign follows the dividend) |
| 111 | `REMU` | unsigned remainder |

### 1.3 Special cases (RISC-V spec)

| Case | `DIV` / `DIVU` | `REM` / `REMU` |
|---|---|---|
| Divide by zero (`rs2 == 0`) | `32'hFFFF_FFFF` | `rs1` (the dividend) |
| Signed overflow (`rs1 == 32'h8000_0000`, `rs2 == 32'hFFFF_FFFF`, DIV/REM only) | `32'h8000_0000` | `0` |

### 1.4 Micro-architecture

- **Multiply:** magnitudes of the signed operands, 32 iterations of shift-and-add to a
  64-bit product, then negate if the operand signs differ. `MULHSU` treats only `rs1`
  as signed.
- **Divide:** magnitudes, 32 iterations of restoring division (one quotient bit per
  cycle, 33-bit partial remainder), then the quotient is negated if the signs differ
  and the remainder takes the sign of the dividend.
- **Fast path:** divide-by-zero and signed overflow skip the iterations.
- **Latency** (clock edges from the accepting edge to the edge that sets `done`):
  34 for normal operations (1 accept + 32 iterations + 1 sign fix), 1 for the fast
  path. Because latency varies, the testbench waits on `done` instead of counting cycles.
- **Protocol:** `start` while `busy` is ignored. `rst` is synchronous and active-high; a reset
  in the middle of an operation abandons it (`busy` drops, no `done` follows).

---

## 2. Features to verify

| ID | Feature | How it is checked |
|---|---|---|
| F1 | All 8 operations compute correctly for normal operands | Scoreboard vs reference model |
| F2 | Signed/unsigned handling in the high-word multiplies | Operands with the top bit set |
| F3 | Divide-by-zero results | Weighted `rs2 == 0` |
| F4 | Signed overflow `INT_MIN / -1` | Weighted `rs1 = INT_MIN`, `rs2 = -1` |
| F5 | Remainder sign follows the dividend | Mixed-sign operands |
| F6 | Latency: 1 cycle on the fast path, 34 otherwise | Monitor measures, scoreboard checks |
| F7 | `start` while `busy` is ignored | Error-injection test |
| F8 | Back-to-back operations (no idle cycles) | Idle gap weighted toward 0; T5 forces it |
| F9 | Reset brings the DUT to idle, including in the middle of an operation | Reset at the start of every test; T7 resets mid-operation |

## 3. Tests

| Test | Class | Stimulus | Features |
|---|---|---|---|
| T0 `directed` | `directed_txn` | 32 hand-computed vectors from a table, applied in `post_randomize()` | F1, F3, F4, F5 |
| T1 `uniform` | `uniform_txn` | All weight on "fully random" operands (the baseline) | F1, F2 |
| T2 `corner` | `mdu_txn` | Weighted operand kinds: 0, 1, -1, `INT_MIN`, `INT_MAX`, random ±  | F1–F5, F8 |
| T3 `div_special` | `div_txn` | Divide ops only; weights favour `rs1 = INT_MIN`, `rs2 ∈ {0, -1}` | F3, F4, F5, F6 |
| T4 `mul_sign` | `mul_txn` | Multiply ops only; weights favour negative / top-bit-set operands | F2 |
| T5 `back_to_back` | `b2b_txn` | `post_randomize()` extended to force `idle_cycles = 0` | F8 |
| T6 `start_while_busy` | `busy_err_txn` | `constraint_mode(0)` frees the injection bit; the driver pulses `start` with junk inputs mid-operation in about half the operations | F7 |
| T7 `reset_mid_op` | `reset_txn` | A new rand bit, copied to `reset_mid_op` in `post_randomize()`; the driver asserts `rst` for one cycle mid-operation in about half the operations, then keeps the DUT idle for 40 cycles | F9 |

Random tests run 1000 transactions by default (`NUM_TXN`).

## 4. Functional coverage (`tb/coverage.sv`)

Sampled once per observed transaction, from values seen on the pins (via the monitor).

**`cg_stim`: what was computed**

| Item | Bins |
|---|---|
| `cp_op` | one per operation (8) |
| `cp_rs1`, `cp_rs2` | operand class: 0, 1, -1, `INT_MIN`, `INT_MAX`, other positive, other negative (7 each) |
| `cp_special` | normal, divide by zero, signed overflow (3) |
| `cx_mul_signs` | each multiply × sign pair of `{rs1[31], rs2[31]}` (16). MULHSU × neg/neg is the case where reading `rs2` as signed goes wrong |
| `cx_div_signs` | each divide × sign pair (16) |
| `cx_div_special` | each divide × normal / divide by zero / overflow, with `ignore_bins` for `DIVU`/`REMU` × overflow, which cannot happen (10) |

**`cg_proto`: how it was driven**

| Item | Bins |
|---|---|
| `cp_b2b` | an operation accepted on the edge right after the previous `done` |
| `cx_op_busy_start` | each operation × a `start` pulse seen while busy (8) |
| `cx_op_reset` | each operation × a reset in the middle of it (8) |

Helper coverpoints that only feed the crosses have `option.weight = 0`, so they do not
count toward a covergroup's total.

**Merged coverage.** Each clean run writes its own coverage database (`xsim -cov_db_dir
cov -cov_db_name t<T>_s<S>`); `regress.py` merges them with `xcrg` and reports one
regression-wide score. Result: 100% (86 of 86 bins). A sanity check of the merge:
merging only the uniform test's databases reproduces its own 61.5% stimulus coverage, and
leaving out T6 and T7 drops protocol coverage to 20%.

**Per-test goals** (`mdu_coverage::check_goals`): each test names the items it must close.
A test prints `TEST PASSED` only if there are no mismatches, every generated transaction
was checked, and every goal is at 100%.

| Test | Goals |
|---|---|
| T0 | `cp_op`, `cp_special`, `cx_div_special` |
| T1 | `cp_op`, `cx_mul_signs`, `cx_div_signs` |
| T2 | `cp_op`, `cp_rs1`, `cp_rs2`, `cp_special`, `cx_mul_signs`, `cx_div_signs`, `cp_b2b` |
| T3 | `cx_div_special`, `cx_div_signs` |
| T4 | `cp_rs1`, `cp_rs2`, `cx_mul_signs` |
| T5 | `cp_op`, `cp_b2b` |
| T6 | `cx_op_busy_start` |
| T7 | `cx_op_reset` |

## 5. Testbench architecture

```
 tb_top (module)
 ├── clock + reset
 ├── mdu_if  interface (DRV and MON modports)
 ├── rv32m_mdu DUT
 ├── mdu_sva     assertion checker on the same pins
 └── environment (class)
      ├── generator ──mailbox──► driver ──► vif ──► DUT
      │      ▲  event drvnext   │
      │      └──────────────────┘
      └── monitor ◄── vif ──── DUT
             │
           mailbox
             ▼
          scoreboard (reference model + checks) ──► coverage (covergroups)
```

| File | Responsibility |
|---|---|
| `tb/mdu_if.sv` | Interface with `logic` signals; DRV and MON modports |
| `tb/mdu_txn.sv` | Base transaction: `randc op`, weighted operand kinds, error-injection fields, `post_randomize()`, deep `copy()` |
| `tb/mdu_txn_variants.sv` | One derived class per test |
| `tb/generator.sv` | Randomizes (checked with `assert`), sends copies through a mailbox, waits for `drvnext` |
| `tb/driver.sv` | Reset, idle gap, `start` pulse, optional junk `start` or reset while busy, waits for `done` (with timeout) |
| `tb/monitor.sv` | Passive: records accepted requests (`start && !busy`), measures latency, captures `result`; after a mid-operation reset, checks the DUT stays idle |
| `tb/scoreboard.sv` | Reference model, result and latency checks, final report |
| `tb/coverage.sv` | Covergroups, crosses and per-test coverage goals |
| `tb/mdu_sva.sv` | Concurrent assertions on the handshake (module next to the DUT in `tb_top`) |
| `tb/environment.sv` | Builds and connects components; `pre_test` → `test` (`fork … join_any`) → `post_test` |
| `tb/tb_top.sv` | Clock, interface, DUT, test selection, watchdog |
| `tb/stim_dist_check.sv` | Randomizes 10,000 transactions without the DUT and prints the measured stimulus mix |
| `tb/mdu_directed_tb.sv` | First, module-level directed testbench (32 vectors) |

Timing without clocking blocks: the driver writes the interface with non-blocking
assignments right after a rising edge, so the DUT samples the new values at the next
edge; the monitor reads at the rising edge, seeing the same values the DUT's flops sample.

## 5a. Assertions (`tb/mdu_sva.sv`)

Concurrent assertions check timing and protocol at every clock edge; the scoreboard
checks values. `accept_fast` / `accept_norm` mean `start && !busy`, split by whether the
operands are a divide-by-zero or signed-overflow case.

| Assertion | Property | Rule |
|---|---|---|
| `a_done_pulse` | `done \|=> !done` | `done` is a one-cycle pulse |
| `a_busy_done_excl` | `!(busy && done)` | never both high |
| `a_fast_latency` | `accept_fast \|=> (done && !busy)` | special cases finish one edge later, `busy` never rises |
| `a_norm_latency` | `accept_norm \|=> busy[*33] ##1 (done && !busy)` | `busy` for exactly 33 edges, `done` 34 edges after acceptance |
| `a_reset_idle` | `rst \|=> (!busy && !done)` | one edge after reset the DUT is idle |
| `a_done_has_cause` | `done \|-> $past(accept_fast,1) \|\| $past(accept_norm,34)` | every `done` belongs to an accepted operation |

All except `a_reset_idle` use `disable iff (rst)`, so a reset in the middle of an
operation (T7) abandons the check instead of failing it. A failure increments a counter
that the scoreboard report includes in the verdict.

Vivado 2022.2 xsim does not support `cover property` (it warns and ignores the
statement), so the assertion triggers (fast and normal acceptances, start while busy,
reset while busy) are counted with plain counters and printed at the end, to show that
no assertion passes vacuously. Every assertion has been seen failing: B7, B8 and B9 fire
the latency and `a_done_has_cause` checks, and three throwaway RTL mutants (`done` held
high, `busy` and `done` high together, reset not clearing `busy`) fired the other three.

## 6. Stimulus design

```systemverilog
randc bit [2:0]  op;                   // all 8 ops before any repeat
rand  bit [2:0]  rs1_kind, rs2_kind;   // operand category (weighted)
rand  bit [30:0] rs1_low,  rs2_low;    // 31 random bits
rand  bit        rs1_top,  rs2_top;    // separate random top bit
bit   [31:0]     rs1, rs2;             // built in post_randomize()

//                      kind:   0   1  -1 MIN MAX pos neg rand
int unsigned w_rs1 [8] = '{ 10,  5, 10, 10,  5, 30, 30,  0 };   // each test loads its own
int unsigned w_rs2 [8] = '{ 15,  5, 15,  5,  5, 25, 30,  0 };

constraint c_rs1_kind { rs1_kind dist { 0 := w_rs1[0], ..., 7 := w_rs1[7] }; }
```

### 6.1 Why this shape: constraint-solver behaviour measured in Vivado 2022.2 xsim

Every test's stimulus mix was measured with `tb/stim_dist_check.sv` (10,000
randomizations) and compared with the intended weights. The first designs did not
match, and four behaviours were isolated:

| # | What was tried | What was measured | Fix |
|---|---|---|---|
| 1 | `dist` with `:/` over huge 32-bit ranges directly on `rs1`/`rs2` | Weights ignored: negative operands never appeared, `0x7FFF_FFFF` at 37% instead of 5% | `dist` only on the small `kind` values; operands built in `post_randomize()` |
| 2 | A derived class overriding a weighted constraint by name, disabling it with `constraint_mode(0)`, or overriding an extern weighted constraint | That constraint's weights were lost for every object of the base class, in every test | Weights are class variables that each test loads in its constructor; no derived class touches a weighted constraint |
| 3 | A plain `rand bit [31:0]` | Top bit set 75% of the time (a 31-bit variable is fair) | 31 random bits plus a separate random top bit |
| 4 | Implication / if-else constraints linking `op` and the operand kinds | `randc op` skewed (DIV 41%, MULHSU 70% instead of 25%) and other tests' weights changed | Tests bias stimulus only through their weight tables |

After these changes every test's measured mix matches its intended weights within
about 1%. These are observations from Vivado 2022.2 xsim only; other versions and
simulators were not checked.

## 7. Reference model

Plain SystemVerilog arithmetic, deliberately a different method from the DUT's
shift-and-add / restoring division:

```systemverilog
case (op)
  3'b000: begin p = {32'b0, a} * {32'b0, b};               return p[31:0];  end // MUL
  3'b001: begin p = {{32{a[31]}}, a} * {{32{b[31]}}, b};   return p[63:32]; end // MULH
  3'b010: begin p = {{32{a[31]}}, a} * {32'b0, b};         return p[63:32]; end // MULHSU
  3'b011: begin p = {32'b0, a} * {32'b0, b};               return p[63:32]; end // MULHU
  3'b100: if (b == 0) return '1;
          else if (a == 32'h8000_0000 && b == '1) return 32'h8000_0000;
          else return $signed(a) / $signed(b);                                  // DIV
  3'b101: return (b == 0) ? '1 : a / b;                                         // DIVU
  3'b110: if (b == 0) return a;
          else if (a == 32'h8000_0000 && b == '1) return 0;
          else return $signed(a) % $signed(b);                                  // REM
  3'b111: return (b == 0) ? a : a % b;                                          // REMU
endcase
```

The high-word multiplies sign- or zero-extend to 64 bits and multiply as unsigned:
two's-complement multiplication modulo 2^64 is the same for signed and unsigned values,
so the top 32 bits come out right.

## 8. Planted bugs

Each bug is in `rtl/rv32m_mdu.sv` behind its own `` `ifdef BUG_n ``; with none defined
the design is correct.

| ID | Bug | Why it is interesting |
|---|---|---|
| B1 | `DIV`/`DIVU` by zero returns `0` | Needs `rs2 == 0` (probability 2⁻³² with uniform operands) |
| B2 | `REM`/`REMU` by zero returns `0` | Same |
| B3 | Overflow `INT_MIN / -1` returns `32'h7FFF_FFFF` | Needs one exact operand pair |
| B4 | Remainder sign follows the divisor | Triggered by any mixed-sign `REM` |
| B5 | `MULHSU` treats `rs2` as signed | Triggered when `rs2`'s top bit is set |
| B6 | `MULHU` treats operands as signed | Triggered when either top bit is set |
| B7 | `start` while `busy` restarts the operation | Needs error injection |
| B8 | `DIVU` by zero skips the fast path | Correct value, wrong latency: only the latency check sees it |
| B9 | Reset does not clear the FSM state | `busy` drops but the FSM keeps running and pulses `done` later; needs a reset mid-operation. Power-on still works, because the X state falls into the `case` default and goes to IDLE |

Results: see the detection matrix in the [README](../README.md) and
[`results/regression_report.md`](../results/regression_report.md).
