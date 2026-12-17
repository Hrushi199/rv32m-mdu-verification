# Regression report (2026-12-17 13:29)

- Builds: 9 (clean, BUG_1, BUG_2, BUG_3, BUG_4, BUG_5, BUG_6, BUG_7, BUG_8)
- Tests: 7, seeds: 1 2 3, transactions per random test: 1000
- Simulations run: 189, wall time: 3.7 min

## Detection matrix

Clean row: seeds passed. Bug rows: seeds on which the test caught the bug (total mismatches). `-` = never caught.

| Build | T0 directed | T1 uniform | T2 corner | T3 div_special | T4 mul_sign | T5 back_to_back | T6 start_while_busy |
|---|---|---|---|---|---|---|---|
| clean | 3/3 pass | 3/3 pass | 3/3 pass | 3/3 pass | 3/3 pass | 3/3 pass | 3/3 pass |
| B1 DIV/DIVU by zero returns 0 | **3/3** (6) | - | **3/3** (118) | **3/3** (445) | - | **3/3** (122) | **3/3** (111) |
| B2 REM/REMU by zero returns 0 | **3/3** (9) | - | **3/3** (101) | **3/3** (428) | - | **3/3** (94) | **3/3** (77) |
| B3 DIV overflow returns 0x7FFF_FFFF | **3/3** (3) | - | **3/3** (5) | **3/3** (68) | - | **3/3** (5) | **2/3** (4) |
| B4 remainder sign follows divisor | **3/3** (6) | **3/3** (185) | **3/3** (113) | **3/3** (131) | - | **3/3** (101) | **3/3** (101) |
| B5 MULHSU reads rs2 as signed | **3/3** (9) | **3/3** (182) | **3/3** (161) | - | **3/3** (499) | **3/3** (162) | **3/3** (175) |
| B6 MULHU reads operands as signed | **3/3** (6) | **3/3** (277) | **3/3** (230) | - | **3/3** (613) | **3/3** (253) | **3/3** (245) |
| B7 start while busy restarts | - | - | - | - | - | - | **3/3** (1413) |
| B8 DIVU by zero skips fast path | **3/3** (3) | - | **3/3** (51) | **3/3** (214) | - | **3/3** (62) | **3/3** (43) |

## Verdict

**PASSED**: the clean design passes every test on every seed, and every planted bug is caught by at least one test on every seed.

## Uniform random vs targeted stimulus

Uniform random (T1) never caught 5 of 8 planted bugs, on any seed: B1, B2, B3, B7, B8.

## Triage

The mismatches printed by each failing run (up to 10 per run) are reduced to a failure kind and grouped; the operations involved and the latencies seen are listed per kind.

**B1 DIV/DIVU by zero returns 0**

- wrong result, correct latency: 126 mismatches; ops DIV, DIVU

**B2 REM/REMU by zero returns 0**

- wrong result, correct latency: 129 mismatches; ops REM, REMU

**B3 DIV overflow returns 0x7FFF_FFFF**

- wrong result, correct latency: 47 mismatches; ops DIV

**B4 remainder sign follows divisor**

- wrong result, correct latency: 156 mismatches; ops REM

**B5 MULHSU reads rs2 as signed**

- wrong result, correct latency: 159 mismatches; ops MULHSU

**B6 MULHU reads operands as signed**

- wrong result, correct latency: 156 mismatches; ops MULHU

**B7 start while busy restarts**

- wrong result, done late: 28 mismatches; ops DIV, DIVU, MUL, MULH, MULHSU, MULHU, REM, REMU; latency 42..61 (expected 34)
- correct result, done late: 2 mismatches; ops DIV, DIVU; latency 48..56 (expected 34)

**B8 DIVU by zero skips fast path**

- correct result, done late: 123 mismatches; ops DIVU; latency 34 (expected 1)

