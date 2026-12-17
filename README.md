# RV32M Multiply/Divide Unit: Design and Constrained-Random Verification

A multi-cycle RISC-V M-extension unit (all 8 `MUL*`/`DIV*`/`REM*` operations), verified
with a layered, class-based SystemVerilog testbench with functional coverage and
handshake assertions in Vivado xsim, plus a Python regression and triage flow.

To check that the testbench actually finds bugs, nine bugs were planted in the RTL.
**All nine are caught on every seed. A uniform-random test with the same number of
transactions misses six of them and reaches only 62% of the stimulus coverage, while
the merged coverage of the whole regression is 100% (86 of 86 bins).** One of
the bugs produces the right value at the wrong time, and only the testbench's latency
check sees it.

---

## The design under test

| `op` | Instruction | Result |
|---|---|---|
| 000 | `MUL` | low 32 bits of rs1 × rs2 |
| 001 | `MULH` | high 32 bits, signed × signed |
| 010 | `MULHSU` | high 32 bits, signed × unsigned |
| 011 | `MULHU` | high 32 bits, unsigned × unsigned |
| 100 | `DIV` | signed quotient (rounds toward zero) |
| 101 | `DIVU` | unsigned quotient |
| 110 | `REM` | signed remainder (sign of the dividend) |
| 111 | `REMU` | unsigned remainder |

- 32-step **shift-and-add** multiplier and **restoring divider** on operand magnitudes,
  followed by a sign-fix cycle.
- RISC-V special cases on a **1-cycle fast path**: divide by zero (quotient all ones,
  remainder = dividend) and signed overflow `INT_MIN / -1` (quotient `INT_MIN`,
  remainder 0). Normal operations take **34 cycles**.
- `start` / `busy` / `done` handshake; `done` is a one-cycle pulse; `start` while
  `busy` is ignored; a synchronous reset in the middle of an operation abandons it.

## The testbench

```
 tb_top
 ├── clock, mdu_if interface (DRV / MON modports), rv32m_mdu
 ├── mdu_sva: 6 concurrent assertions on the handshake (same pins)
 └── environment
      ├── generator ──mailbox──► driver ──► interface ──► DUT
      │      ▲   event          │
      │      └──────────────────┘
      └── monitor ◄── interface ◄── DUT
             │ mailbox
             ▼
          scoreboard: reference model, result + latency check
             │
             ▼
          coverage: 2 covergroups, crosses, per-test goals
```

- **Transaction** with `randc op` and weighted operand "kinds" (0, 1, -1, `INT_MIN`,
  `INT_MAX`, random positive, random negative, fully random); operands are built in
  `post_randomize()`. Each test is a derived class that loads its own weight table.
- **Passive monitor** records only what the DUT accepted (`start && !busy`), measures the
  latency of every operation, and after a mid-operation reset checks that the DUT stays
  idle and never pulses `done`.
- **Scoreboard** checks every result against an independent reference model (plain
  64-bit arithmetic, not the DUT's algorithm) and every latency against 1 or 34 cycles.
- **Functional coverage** sampled from the pins: operations, operand classes, special
  cases, operation × sign-pair and operation × special-case crosses (with `ignore_bins`
  for impossible combinations), back-to-back starts, start-while-busy and reset per
  operation. Each test names the coverage items it must close and only passes at 100%.
- **Assertions** (SVA) check the handshake every clock: one-cycle `done`, never `busy`
  and `done` together, exact 1- or 34-cycle latency, idle after reset, and no `done`
  without an accepted operation. A failure fails the test.
- **Timeouts** in the driver and monitor turn a hung DUT into a reported failure instead
  of a hung simulation.

### Tests

| Test | Stimulus | Coverage goals |
|---|---|---|
| T0 `directed` | 32 hand-computed vectors | ops, special cases, divide × special |
| T1 `uniform` | Fully random operands: the baseline | ops, multiply/divide × signs |
| T2 `corner` | Weighted operand kinds, all ops | ops, operand classes, special cases, signs, back-to-back |
| T3 `div_special` | Divide ops; weights favour `rs2 ∈ {0, -1}`, `rs1 = INT_MIN` | divide × special, divide × signs |
| T4 `mul_sign` | Multiply ops; weights favour negative and top-bit-set operands | operand classes, multiply × signs |
| T5 `back_to_back` | No idle cycles between operations | ops, back-to-back |
| T6 `start_while_busy` | Error injection: a junk `start` pulse mid-operation | every op × start while busy |
| T7 `reset_mid_op` | One-cycle reset mid-operation, then 40 quiet cycles | every op × reset |

## Results

Every test was run against the clean design and against each planted bug, on seeds 1, 2
and 3: 240 simulations, about 5 minutes with 4 parallel jobs.

### Planted-bug detection matrix

A cell shows the seeds on which the test caught the bug, with the total mismatches in
brackets; `-` means never caught.

| Build | T0 dir | T1 uniform | T2 corner | T3 div | T4 mul | T5 b2b | T6 busy | T7 reset |
|---|---|---|---|---|---|---|---|---|
| clean design | pass | pass | pass | pass | pass | pass | pass | pass |
| B1 `DIV`/`DIVU` by 0 returns 0 | 3/3 (6) | **-** | 3/3 (131) | 3/3 (434) | - | 3/3 (102) | 3/3 (104) | 3/3 (104) |
| B2 `REM`/`REMU` by 0 returns 0 | 3/3 (9) | **-** | 3/3 (97) | 3/3 (411) | - | 3/3 (93) | 3/3 (109) | 3/3 (91) |
| B3 overflow returns `0x7FFF_FFFF` | 3/3 (3) | **-** | 3/3 (5) | 3/3 (62) | - | 3/3 (8) | 2/3 (5) | 1/3 (1) |
| B4 remainder sign follows divisor | 3/3 (6) | 3/3 (183) | 3/3 (107) | 3/3 (140) | - | 3/3 (128) | 3/3 (120) | 3/3 (61) |
| B5 `MULHSU` reads rs2 as signed | 3/3 (9) | 3/3 (175) | 3/3 (164) | - | 3/3 (515) | 3/3 (170) | 3/3 (164) | 3/3 (76) |
| B6 `MULHU` reads operands as signed | 3/3 (6) | 3/3 (293) | 3/3 (217) | - | 3/3 (603) | 3/3 (224) | 3/3 (227) | 3/3 (115) |
| B7 `start` while busy restarts | - | **-** | - | - | - | - | 3/3 (1402) | - |
| B8 `DIVU` by 0 skips fast path | 3/3 (3) | **-** | 3/3 (67) | 3/3 (221) | - | 3/3 (49) | 3/3 (51) | 3/3 (27) |
| B9 reset does not clear FSM state | - | **-** | - | - | - | - | - | 3/3 (1397) |

(Blank-by-design cells: T3 runs only divide ops and T4 only multiply ops.)

### Which checker caught what

| Bug kind | Bugs | Scoreboard (values) | Assertions (timing / protocol) |
|---|---|---|---|
| Wrong value, right timing | B1–B6 | caught | none fire (correct: timing is fine) |
| Restart while busy | B7 | caught | `a_norm_latency`, `a_done_has_cause` |
| Right value, wrong latency | B8 | caught (latency check) | `a_fast_latency`, `a_done_has_cause` |
| `done` after a mid-op reset | B9 | caught (monitor quiet window) | `a_done_has_cause` |

The clean design has zero assertion failures in all 240 runs. The other three assertions
(`a_done_pulse`, `a_busy_done_excl`, `a_reset_idle`) were shown to fire on throwaway RTL
mutants, so every assertion is known to be able to fail.

### Functional coverage

**Merged over the whole regression: 100% (86 of 86 bins).** Vivado's `xcrg` merges the
24 clean runs' coverage databases (8 tests × 3 seeds) into one: every operation, operand
class, special case, sign combination, back-to-back start, start while busy and reset
mid-operation was exercised by at least one test.

Per test (clean design, lowest over the three seeds):

| Test | Stimulus coverage (`cg_stim`) | Operand classes rs1 / rs2 | Special cases | Divide × special |
|---|---|---|---|---|
| T1 uniform | **61.5%** | 29% / 29% | 33% | 40% |
| T2 corner | **98.6%** | 100% / 100% | 100% | 90% |

Every test closed all of its own goals on every seed (T2's goals do not include the
divide × special-case cross, which needs a rare per-operation overflow; T3 closes it).
The full per-item table is in the report.

### What the results show

- **Uniform random (T1) never catches B1, B2, B3, B7, B8 or B9**, and the coverage says
  why before any bug is planted: it never produces 0, ±1, `INT_MIN` or `INT_MAX` operands
  or a divide special case (a random 32-bit divisor is zero with probability 2⁻³²). It
  only catches the sign bugs, which half of all random operands trigger.
- **Overflow (B3) is rare even with weighting:** the general corner test hits it 1–2
  times per 1000 transactions; the targeted divide test hits it 62 times over the same
  seeds. A single lucky hit is not a dependable check.
- **B7 and B9 need their own tests.** Normal stimulus never sends `start` while `busy`
  (T6) and never resets in the middle of an operation (T7).
- **B8 returns the correct value.** The restoring divider naturally produces an
  all-ones quotient for `DIVU` by zero, so only the latency check (34 cycles instead
  of 1) catches it.
- **B9 hides behind a `case` default.** Reset does not clear the FSM state, yet power-on
  works because the X state falls into the default branch and goes to IDLE. After a
  mid-operation reset, `busy` drops but the FSM keeps running and pulses `done` later.

Full report with coverage per item and failure triage:
[`results/regression_report.md`](results/regression_report.md).

## Stimulus measured, not assumed

The first stimulus designs passed their tests, but planted bugs were caught far less
often than expected. `tb/stim_dist_check.sv` randomizes 10,000 transactions without the
DUT and prints the measured mix against the intended weights. It showed four
constraint-solver behaviours in Vivado 2022.2 xsim:

1. `dist` with `:/` over full 32-bit ranges ignored the weights;
2. a derived class overriding or disabling a weighted constraint lost those weights for
   every object of the base class;
3. a plain `rand bit [31:0]` had its top bit set 75% of the time;
4. implication / if-else constraints linking `op` and the operands skewed `randc`.

The final design keeps `dist` on small values only, builds operands in
`post_randomize()`, and lets each test bias stimulus only through its own weight table.
Every test's measured mix matches its intended weights within about 1%. Details are in
[`docs/verification_plan.md`](docs/verification_plan.md).

## Running it

Requires Vivado xsim (tested with 2022.2) on `PATH` and Python 3.8+ (standard library only).

```
# one test (Windows PowerShell): -Test 0..7, -Seed n, -Define BUG_n
powershell -ExecutionPolicy Bypass -File scripts\run_xsim.ps1 -Test 3 -Seed 7
powershell -ExecutionPolicy Bypass -File scripts\run_xsim.ps1 -Test 7 -Define BUG_9

# stimulus mix of a test, no DUT
powershell -ExecutionPolicy Bypass -File scripts\run_xsim.ps1 -Tb dist -Test 3

# first module-level directed testbench
powershell -ExecutionPolicy Bypass -File scripts\run_xsim.ps1 -Tb directed

# full regression: clean + 9 bugs, 8 tests, 3 seeds, in parallel (Windows or Linux)
python scripts/regress.py --vivado-bin C:/Xilinx/Vivado/2022.2/bin
python scripts/regress.py --bugs 0 --seeds 1 2 3 4 5     # clean design only
```

`regress.py` compiles each (bug, test) build once, runs every seed, parses the logs,
collects the coverage and assertion failures, merges the clean runs' coverage databases
with `xcrg`, groups failures into signatures (for example "correct result,
done late"), writes [`results/regression_report.md`](results/regression_report.md), and
exits non-zero if the clean design fails or any bug escapes.

## Repository layout

```
rtl/rv32m_mdu.sv              DUT; planted bugs behind `ifdef BUG_1 .. BUG_9
tb/mdu_if.sv                  interface + modports
tb/mdu_txn.sv                 base transaction (constraints, post_randomize, copy)
tb/mdu_txn_variants.sv        one derived transaction class per test
tb/generator.sv, driver.sv, monitor.sv, scoreboard.sv, environment.sv
tb/coverage.sv                covergroups, crosses, per-test coverage goals
tb/mdu_sva.sv                 handshake assertions (SVA)
tb/tb_top.sv                  top module, test selection, watchdog
tb/stim_dist_check.sv         stimulus distribution checker (no DUT)
tb/mdu_directed_tb.sv         first module-level directed testbench
scripts/run_xsim.ps1          compile + run one test
scripts/regress.py            parallel regression, detection matrix, coverage, triage
docs/verification_plan.md     spec, features, tests, coverage, assertions, stimulus, bug list
results/regression_report.md  latest full regression
```

## Scope

The testbench deliberately uses plain SystemVerilog classes, mailboxes, events,
interfaces, covergroups and concurrent assertions: no UVM or clocking blocks. Vivado
2022.2 xsim ignores `cover property`, so assertion triggers are counted with plain
counters to rule out vacuous passes.

Natural next steps: code coverage alongside the functional coverage, `cover property`
on a simulator that supports it, and confirming the solver observations on another
simulator.
