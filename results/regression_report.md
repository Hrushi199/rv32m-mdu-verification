# Regression report (2026-12-17 18:42)

- Builds: 10 (clean, BUG_1, BUG_2, BUG_3, BUG_4, BUG_5, BUG_6, BUG_7, BUG_8, BUG_9)
- Tests: 8, seeds: 1 2 3, transactions per random test: 1000
- Simulations run: 240, wall time: 4.5 min

## Detection matrix

Clean row: seeds passed. Bug rows: seeds on which the test caught the bug (total mismatches). `-` = never caught.

| Build | T0 directed | T1 uniform | T2 corner | T3 div_special | T4 mul_sign | T5 back_to_back | T6 start_while_busy | T7 reset_mid_op |
|---|---|---|---|---|---|---|---|---|
| clean | 3/3 pass | 3/3 pass | 3/3 pass | 3/3 pass | 3/3 pass | 3/3 pass | 3/3 pass | 3/3 pass |
| B1 DIV/DIVU by zero returns 0 | **3/3** (6) | - | **3/3** (131) | **3/3** (434) | - | **3/3** (102) | **3/3** (104) | **3/3** (104) |
| B2 REM/REMU by zero returns 0 | **3/3** (9) | - | **3/3** (97) | **3/3** (411) | - | **3/3** (93) | **3/3** (109) | **3/3** (91) |
| B3 DIV overflow returns 0x7FFF_FFFF | **3/3** (3) | - | **3/3** (5) | **3/3** (62) | - | **3/3** (8) | **2/3** (5) | **1/3** (1) |
| B4 remainder sign follows divisor | **3/3** (6) | **3/3** (183) | **3/3** (107) | **3/3** (140) | - | **3/3** (128) | **3/3** (120) | **3/3** (61) |
| B5 MULHSU reads rs2 as signed | **3/3** (9) | **3/3** (175) | **3/3** (164) | - | **3/3** (515) | **3/3** (170) | **3/3** (164) | **3/3** (76) |
| B6 MULHU reads operands as signed | **3/3** (6) | **3/3** (293) | **3/3** (217) | - | **3/3** (603) | **3/3** (224) | **3/3** (227) | **3/3** (115) |
| B7 start while busy restarts | - | - | - | - | - | - | **3/3** (1402) | - |
| B8 DIVU by zero skips fast path | **3/3** (3) | - | **3/3** (67) | **3/3** (221) | - | **3/3** (49) | **3/3** (51) | **3/3** (27) |
| B9 reset does not clear FSM state | - | - | - | - | - | - | - | **3/3** (1397) |

## Verdict

**PASSED**: the clean design passes every test on every seed, and every planted bug is caught by at least one test on every seed.

## Assertions

Which handshake assertions (tb/mdu_sva.sv) fired for each build, over all tests and seeds, and the total number of assertion failures. The assertions check timing and protocol; the scoreboard checks values.

| Build | Assertion failures | Assertions that fired |
|---|---|---|
| clean | 0 | - |
| B1 DIV/DIVU by zero returns 0 | 0 | - |
| B2 REM/REMU by zero returns 0 | 0 | - |
| B3 DIV overflow returns 0x7FFF_FFFF | 0 | - |
| B4 remainder sign follows divisor | 0 | - |
| B5 MULHSU reads rs2 as signed | 0 | - |
| B6 MULHU reads operands as signed | 0 | - |
| B7 start while busy restarts | 2801 | a_done_has_cause, a_norm_latency |
| B8 DIVU by zero skips fast path | 860 | a_done_has_cause, a_fast_latency |
| B9 reset does not clear FSM state | 1397 | a_done_has_cause |

## Merged functional coverage (clean design, all tests and seeds)

xcrg merged 24 coverage databases (one per clean run). **Overall score: 100.0%** (cg_stim 100.0%, cg_proto 100.0%). Helper coverpoints with weight 0 are left out.

| Item | Bins | Covered | Percent |
|---|---|---|---|
| cp_op | 8 | 8 | 100% |
| cp_rs1 | 7 | 7 | 100% |
| cp_rs2 | 7 | 7 | 100% |
| cp_special | 3 | 3 | 100% |
| cx_mul_signs | 16 | 16 | 100% |
| cx_div_signs | 16 | 16 | 100% |
| cx_div_special | 10 | 10 | 100% |
| cp_b2b | 1 | 1 | 100% |
| cp_busy_start | 1 | 1 | 100% |
| cp_reset | 1 | 1 | 100% |
| cx_op_busy_start | 8 | 8 | 100% |
| cx_op_reset | 8 | 8 | 100% |

Full xcrg text report: `sim/regress/merged_cov/report/xcrg_func_cov_report.txt` (not committed).

## Functional coverage (clean design)

Lowest value over the seeds, in percent. Each test must close its own goals (marked **bold**); other cells show what the test reaches without aiming for it.

| Test | cg_stim | cg_proto | cp_op | cp_rs1 | cp_rs2 | cp_special | cx_mul_signs | cx_div_signs | cx_div_special | cp_b2b | cx_op_busy_start | cx_op_reset |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| T0 directed | 87.9 | 20.0 | **100** | 71 | 100 | **100** | 62 | 81 | **100** | 100 | 0 | 0 |
| T1 uniform | 61.5 | 20.0 | **100** | 29 | 29 | 33 | **100** | **100** | 40 | 100 | 0 | 0 |
| T2 corner | 98.6 | 20.0 | **100** | **100** | **100** | **100** | **100** | **100** | 90 | **100** | 0 | 0 |
| T3 div_special | 78.6 | 20.0 | 50 | 100 | 100 | 100 | 0 | **100** | **100** | 100 | 0 | 0 |
| T4 mul_sign | 54.8 | 20.0 | 50 | **100** | **100** | 33 | **100** | 0 | 0 | 100 | 0 | 0 |
| T5 back_to_back | 100.0 | 20.0 | **100** | 100 | 100 | 100 | 100 | 100 | 100 | **100** | 0 | 0 |
| T6 start_while_busy | 98.6 | 60.0 | 100 | 100 | 100 | 100 | 100 | 100 | 90 | 100 | **100** | 0 |
| T7 reset_mid_op | 98.6 | 60.0 | 100 | 100 | 100 | 100 | 100 | 100 | 90 | 100 | 0 | **100** |

## Uniform random vs targeted stimulus

Uniform random (T1) never caught 6 of 9 planted bugs, on any seed: B1, B2, B3, B7, B8, B9.

## Triage

The mismatches printed by each failing run (up to 10 per run) are reduced to a failure kind and grouped; the operations involved and the latencies seen are listed per kind.

**B1 DIV/DIVU by zero returns 0**

- wrong result, correct latency: 156 mismatches; ops DIV, DIVU

**B2 REM/REMU by zero returns 0**

- wrong result, correct latency: 159 mismatches; ops REM, REMU

**B3 DIV overflow returns 0x7FFF_FFFF**

- wrong result, correct latency: 52 mismatches; ops DIV

**B4 remainder sign follows divisor**

- wrong result, correct latency: 186 mismatches; ops REM

**B5 MULHSU reads rs2 as signed**

- wrong result, correct latency: 189 mismatches; ops MULHSU

**B6 MULHU reads operands as signed**

- wrong result, correct latency: 186 mismatches; ops MULHU

**B7 start while busy restarts**

- wrong result, done late: 30 mismatches; ops DIV, DIVU, MUL, MULH, MULHSU, MULHU, REM, REMU; latency 37..65 (expected 34)
- assertion a_norm_latency failed: 15 times
- assertion a_done_has_cause failed: 15 times

**B8 DIVU by zero skips fast path**

- correct result, done late: 148 mismatches; ops DIVU; latency 34 (expected 1)
- assertion a_fast_latency failed: 81 times
- assertion a_done_has_cause failed: 75 times

**B9 reset does not clear FSM state**

- assertion a_done_has_cause failed: 30 times
- busy/done after a mid-operation reset: 30 mismatches; ops DIV, DIVU, MUL, MULH, MULHSU, MULHU, REM, REMU

