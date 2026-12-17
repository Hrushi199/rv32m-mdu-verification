#!/usr/bin/env python3
"""
regress.py - parallel regression and failure triage for the RV32M MDU testbench
(Vivado xsim). Standard library only.

For every (build, test) pair it compiles once, then runs each seed from the same
snapshot. A "build" is the clean design (bug 0) or the design with one planted
bug (BUG_1 .. BUG_9) switched on. Jobs run in parallel, each in its own work
directory, so compiles never collide.

Every run's log is parsed and classified:
    PASS          no mismatches, no assertion failures, every transaction checked,
                  every coverage goal met
    FAIL          mismatches, assertion failures, missed coverage goals, or a timeout
    ERROR         compile/elaboration failure or no verdict in the log
Failing runs are then triaged: each printed mismatch is reduced to a failure
kind such as "correct result, done late" or "wrong result, correct latency",
and mismatches of the same kind are grouped with the operations involved and
the latencies seen.

Verdict (exit code 0 only if both hold):
    - the clean design passes every test on every seed
    - every planted bug is caught by at least one test on every seed

Outputs:
    results/regression_report.md   matrix, assertions, coverage (per test and
                                   merged with xcrg), triage, verdict
    results/regression_runs.csv    one row per run
    sim/regress/b<B>_t<T>/         work directories and logs

Examples:
    python scripts/regress.py                              # everything, seeds 1 2 3
    python scripts/regress.py --bugs 0 --seeds 1 2 3 4 5   # clean design only
    python scripts/regress.py --bugs 3 --tests 2 3 --seeds 1 2 3 4 5 6 7 8
    python scripts/regress.py --vivado-bin C:/Xilinx/Vivado/2022.2/bin --jobs 6
"""

import argparse
import concurrent.futures
import csv
import datetime
import os
import re
import shutil
import subprocess
import sys
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

TESTS = {
    0: "directed",
    1: "uniform",
    2: "corner",
    3: "div_special",
    4: "mul_sign",
    5: "back_to_back",
    6: "start_while_busy",
    7: "reset_mid_op",
}

BUGS = {
    0: "clean design",
    1: "DIV/DIVU by zero returns 0",
    2: "REM/REMU by zero returns 0",
    3: "DIV overflow returns 0x7FFF_FFFF",
    4: "remainder sign follows divisor",
    5: "MULHSU reads rs2 as signed",
    6: "MULHU reads operands as signed",
    7: "start while busy restarts",
    8: "DIVU by zero skips fast path",
    9: "reset does not clear FSM state",
}

MISMATCH_RE = re.compile(
    r"\[SCB\] MISMATCH #\d+ at \d+: (\w+)\s+rs1=(\w+) rs2=(\w+) -> "
    r"result=(\w+) \(exp (\w+)\) latency=(-?\d+) \(exp (\d+)\)"
)
# Coverage goals per test: must match mdu_coverage::check_goals() in tb/coverage.sv.
# Only used to mark the goals in the report; the pass/fail decision is the testbench's.
GOALS = {
    0: ("cp_op", "cp_special", "cx_div_special"),
    1: ("cp_op", "cx_mul_signs", "cx_div_signs"),
    2: ("cp_op", "cp_rs1", "cp_rs2", "cp_special", "cx_mul_signs", "cx_div_signs", "cp_b2b"),
    3: ("cx_div_special", "cx_div_signs"),
    4: ("cp_rs1", "cp_rs2", "cx_mul_signs"),
    5: ("cp_op", "cp_b2b"),
    6: ("cx_op_busy_start",),
    7: ("cx_op_reset",),
}

RESET_MISMATCH_RE = re.compile(
    r"\[SCB\] MISMATCH #\d+ at \d+: (\w+)\s+rs1=\w+ rs2=\w+ -> reset mid-operation"
)
SVA_FAIL_RE = re.compile(r"\[SVA\] FAIL (\w+)")
COV_RE = re.compile(r"^\s+(c[px]_\w+)\s+([\d.]+)%", re.M)

print_lock = threading.Lock()


def log(msg):
    with print_lock:
        print(msg, flush=True)


# ----------------------------------------------------------------------------
# Tools
# ----------------------------------------------------------------------------
def find_tools(vivado_bin):
    if vivado_bin:
        os.environ["PATH"] = str(Path(vivado_bin)) + os.pathsep + os.environ["PATH"]
    tools = {}
    for name in ("xvlog", "xelab", "xsim"):
        path = shutil.which(name)
        if path is None:
            sys.exit(f"error: '{name}' not found on PATH. Add Vivado's bin directory "
                     f"to PATH or pass --vivado-bin.")
        tools[name] = path
    # xcrg (coverage report generator) is optional: without it the merged
    # coverage section is skipped
    tools["xcrg"] = shutil.which("xcrg")
    return tools


def run_tool(cmd, cwd, timeout):
    """Run one tool; return (exit_code, combined_output)."""
    try:
        proc = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True,
                              timeout=timeout, errors="replace")
        return proc.returncode, proc.stdout + proc.stderr
    except subprocess.TimeoutExpired as exc:
        out = (exc.stdout or "") if isinstance(exc.stdout, str) else ""
        return -1, out + f"\n[regress] TIMEOUT after {timeout}s\n"


# ----------------------------------------------------------------------------
# One job = compile (bug, test) once, then run every seed
# ----------------------------------------------------------------------------
def compile_build(tools, bug, test, num_txn, workdir):
    workdir.mkdir(parents=True, exist_ok=True)
    # Defines go into a header compiled first (Windows' xvlog.bat splits
    # command-line arguments at '=', so "-d TEST=3" cannot be passed directly).
    defines = [f"`define TEST {test}", f"`define NUM_TXN {num_txn}"]
    if bug:
        defines.append(f"`define BUG_{bug}")
    (workdir / "defines.svh").write_text("\n".join(defines) + "\n")

    cmd = [tools["xvlog"], "-sv", "-i", str(ROOT / "tb"),
           str(workdir / "defines.svh"),
           str(ROOT / "rtl" / "rv32m_mdu.sv"),
           str(ROOT / "tb" / "tb_top.sv")]
    code, out = run_tool(cmd, workdir, timeout=300)
    if code != 0:
        return False, out
    code, out2 = run_tool([tools["xelab"], "tb_top", "-s", "snap"], workdir, timeout=300)
    return code == 0, out + out2


def parse_log(text):
    r = {
        "status": "ERROR",
        "checked": None,
        "mismatches": None,
        "goals_missed": len(re.findall(r"COVERAGE GOAL MISSED", text)),
        "sva_fails": None,
        "sva_names": sorted(set(SVA_FAIL_RE.findall(text))),
        "stim_cov": None,
        "proto_cov": None,
        "coverage": {},
        "timeout": "TIMEOUT" in text,
        "signatures": [],
    }
    m = re.search(r"transactions checked : (\d+)", text)
    if m:
        r["checked"] = int(m.group(1))
    m = re.search(r"mismatches\s+: (\d+)", text)
    if m:
        r["mismatches"] = int(m.group(1))
    m = re.search(r"assertion failures\s+: (\d+)", text)
    if m:
        r["sva_fails"] = int(m.group(1))
    m = re.search(r"stimulus coverage\s+\(cg_stim\)\s+:\s+([\d.]+)%", text)
    if m:
        r["stim_cov"] = float(m.group(1))
    m = re.search(r"protocol coverage\s+\(cg_proto\)\s+:\s+([\d.]+)%", text)
    if m:
        r["proto_cov"] = float(m.group(1))
    r["coverage"] = {name: float(v) for name, v in COV_RE.findall(text)}
    if "TEST PASSED" in text:
        r["status"] = "PASS"
    elif "TEST FAILED" in text:
        r["status"] = "FAIL"

    for op, _rs1, _rs2, res, exp_res, lat, exp_lat in MISMATCH_RE.findall(text):
        r["signatures"].append(signature(op, res, exp_res, int(lat), int(exp_lat)))
    for name in SVA_FAIL_RE.findall(text):
        r["signatures"].append((f"assertion {name} failed", None, None, None))
    for op in RESET_MISMATCH_RE.findall(text):
        r["signatures"].append(("busy/done after a mid-operation reset", op, None, None))
    if r["timeout"]:
        r["signatures"].append(("simulation timeout", None, None, None))
    for t in re.findall(r"COVERAGE GOAL MISSED: (\S+)", text):
        r["signatures"].append((f"coverage goal missed: {t}", None, None, None))
    return r


def signature(op, res, exp_res, lat, exp_lat):
    """Reduce one mismatch to (failure kind, op, latency, expected latency).
    Mismatches are grouped by kind, so the kind holds no operand values."""
    if lat == -1:
        return ("never finished (no done)", op, None, exp_lat)
    wrong_result = res.lower() != exp_res.lower()
    timing = "" if lat == exp_lat else ("done late" if lat > exp_lat else "done early")
    if wrong_result and timing:
        kind = f"wrong result, {timing}"
    elif wrong_result:
        kind = "wrong result, correct latency"
    else:
        kind = f"correct result, {timing}"
    return (kind, op, lat, exp_lat)


def sig_text(sig):
    return sig[0] if sig[1] is None else f"{sig[1]}: {sig[0]}"


def run_job(tools, bug, test, seeds, num_txn):
    workdir = ROOT / "sim" / "regress" / f"b{bug}_t{test}"
    start = time.time()
    ok, clog = compile_build(tools, bug, test, num_txn, workdir)
    (workdir / "compile.log").write_text(clog, errors="replace")
    results = []
    if not ok:
        log(f"  bug {bug} test {test}: COMPILE ERROR (see {rel(workdir / 'compile.log')})")
        for s in seeds:
            results.append({"bug": bug, "test": test, "seed": s, "status": "ERROR",
                            "checked": None, "mismatches": None, "goals_missed": 0,
                            "timeout": False, "stim_cov": None, "proto_cov": None,
                            "sva_fails": None, "sva_names": [],
                            "coverage": {},
                            "signatures": [("compile error", None, None, None)],
                            "log": str(workdir / "compile.log")})
        return results

    for s in seeds:
        logfile = workdir / f"seed{s}.log"
        cmd = [tools["xsim"], "snap", "-R", "-sv_seed", str(s), "-log", logfile.name]
        if bug == 0:
            # one functional-coverage database per clean run, merged later by xcrg
            # (a relative directory: absolute Windows paths were silently ignored)
            cmd += ["-cov_db_dir", "cov", "-cov_db_name", f"t{test}_s{s}"]
        code, out = run_tool(cmd, workdir, timeout=900)
        text = logfile.read_text(errors="replace") if logfile.exists() else out
        r = parse_log(text)
        r.update({"bug": bug, "test": test, "seed": s, "log": str(logfile)})
        results.append(r)
    dt = time.time() - start
    summary = ", ".join(f"s{r['seed']}={r['status']}" for r in results)
    log(f"  bug {bug} test {test} ({TESTS[test]}): {summary}  [{dt:.0f}s]")
    return results


# ----------------------------------------------------------------------------
# Report
# ----------------------------------------------------------------------------
def merge_coverage(tools, tests, seeds):
    """Merge the clean runs' coverage databases with xcrg. Returns a dict with
    the overall score, per-covergroup scores and per-item bins, or None."""
    if not tools.get("xcrg"):
        return None
    mdir = ROOT / "sim" / "regress" / "merged_cov"
    shutil.rmtree(mdir, ignore_errors=True)
    (mdir / "xsim.covdb").mkdir(parents=True)
    n = 0
    for t in tests:
        for s in seeds:
            src = ROOT / "sim" / "regress" / f"b0_t{t}" / "cov" / "xsim.covdb" / f"t{t}_s{s}"
            if src.is_dir():
                shutil.copytree(src, mdir / "xsim.covdb" / src.name)
                n += 1
    if n == 0:
        return None
    code, out = run_tool([tools["xcrg"], "-dir", "xsim.covdb", "-report_format", "text",
                          "-report_dir", "report", "-nolog"], mdir, timeout=300)
    rpt = mdir / "report" / "xcrg_func_cov_report.txt"
    if code != 0 or not rpt.exists():
        return {"error": out[-500:], "databases": n}
    text = rpt.read_text(errors="replace")
    m = re.search(r"Coverage Score\s*:,\s*([\d.]+)", text)
    groups = {}
    for name, score in re.findall(r"::(cg_\w+),\s*([\d.]+)", text):
        groups.setdefault(name, float(score))
    items = {}
    # name, tag, expected, uncovered, covered, percent, goal, weight
    for name, exp, unc, cov, pct, weight in re.findall(
            r"^\s+(c[px]_\w+)\s*,[^,]*,\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*([\d.]+)\s*,\s*[\d.]+\s*,\s*(\d+)",
            text, re.M):
        items.setdefault(name, {"bins": int(exp), "covered": int(cov),
                                "pct": float(pct), "weight": int(weight)})
    return {"score": float(m.group(1)) if m else None, "groups": groups,
            "items": items, "databases": n, "report": rel(rpt)}


def build_report(results, bugs, tests, seeds, num_txn, elapsed, merged=None):
    by = {}
    for r in results:
        by.setdefault((r["bug"], r["test"]), []).append(r)

    lines = []
    now = datetime.datetime.now().strftime("%Y-%m-%d %H:%M")
    lines += [f"# Regression report ({now})", "",
              f"- Builds: {len(bugs)} ({', '.join('clean' if b == 0 else f'BUG_{b}' for b in bugs)})",
              f"- Tests: {len(tests)}, seeds: {' '.join(map(str, seeds))}, "
              f"transactions per random test: {num_txn}",
              f"- Simulations run: {len(results)}, wall time: {elapsed / 60:.1f} min", ""]

    # ---- matrix
    lines += ["## Detection matrix", "",
              "Clean row: seeds passed. Bug rows: seeds on which the test caught the bug "
              "(total mismatches). `-` = never caught.", ""]
    head = "| Build | " + " | ".join(f"T{t} {TESTS[t]}" for t in tests) + " |"
    lines += [head, "|---|" + "---|" * len(tests)]
    for b in bugs:
        cells = []
        for t in tests:
            runs = by.get((b, t), [])
            if not runs:
                cells.append("")
                continue
            if any(r["status"] == "ERROR" for r in runs):
                cells.append("ERROR")
            elif b == 0:
                npass = sum(r["status"] == "PASS" for r in runs)
                cells.append(f"{npass}/{len(runs)} pass")
            else:
                caught = [r for r in runs if r["status"] == "FAIL"]
                if caught:
                    total = sum(r["mismatches"] or 0 for r in caught)
                    cells.append(f"**{len(caught)}/{len(runs)}** ({total})")
                else:
                    cells.append("-")
        name = "clean" if b == 0 else f"B{b} {BUGS[b]}"
        lines.append(f"| {name} | " + " | ".join(cells) + " |")
    lines.append("")

    # ---- verdict
    problems = []
    for t in tests:
        for r in by.get((0, t), []):
            if r["status"] != "PASS":
                problems.append(f"clean design failed T{t} {TESTS[t]} seed {r['seed']}")
    for b in bugs:
        if b == 0:
            continue
        for s in seeds:
            caught_by = [t for t in tests
                         if any(r["seed"] == s and r["status"] == "FAIL" for r in by.get((b, t), []))]
            if not caught_by:
                problems.append(f"B{b} ({BUGS[b]}) not caught by any test on seed {s}")

    lines += ["## Verdict", ""]
    if problems:
        lines += ["**FAILED**", ""] + [f"- {p}" for p in problems]
    else:
        lines += ["**PASSED**: the clean design passes every test on every seed, and every "
                  "planted bug is caught by at least one test on every seed."]
    lines.append("")

    # ---- assertions
    lines += ["## Assertions", "",
              "Which handshake assertions (tb/mdu_sva.sv) fired for each build, over all "
              "tests and seeds, and the total number of assertion failures. The assertions "
              "check timing and protocol; the scoreboard checks values.", "",
              "| Build | Assertion failures | Assertions that fired |", "|---|---|---|"]
    for b in bugs:
        runs = [r for t in tests for r in by.get((b, t), [])]
        total = sum(r["sva_fails"] or 0 for r in runs)
        names = sorted({n for r in runs for n in r["sva_names"]})
        name = "clean" if b == 0 else f"B{b} {BUGS[b]}"
        lines.append(f"| {name} | {total} | {', '.join(names) if names else '-'} |")
    lines.append("")

    # ---- merged coverage (xcrg)
    if merged:
        lines += ["## Merged functional coverage (clean design, all tests and seeds)", ""]
        if "error" in merged:
            lines += [f"xcrg failed on {merged['databases']} databases:", "", "```",
                      merged["error"], "```", ""]
        else:
            lines += [f"xcrg merged {merged['databases']} coverage databases (one per clean "
                      f"run). **Overall score: {merged['score']:.1f}%** ("
                      + ", ".join(f"{g} {v:.1f}%" for g, v in merged["groups"].items())
                      + "). Helper coverpoints with weight 0 are left out.", "",
                      "| Item | Bins | Covered | Percent |", "|---|---|---|---|"]
            for name, it in merged["items"].items():
                if it["weight"] == 0:
                    continue
                lines.append(f"| {name} | {it['bins']} | {it['covered']} | {it['pct']:.0f}% |")
            lines += ["", f"Full xcrg text report: `{merged['report']}` (not committed).", ""]

    # ---- functional coverage (clean design only)
    if 0 in bugs:
        lines += ["## Functional coverage (clean design)", "",
                  "Lowest value over the seeds, in percent. Each test must close its own "
                  "goals (marked **bold**); other cells show what the test reaches "
                  "without aiming for it.", ""]
        items = []
        for t in tests:
            for r in by.get((0, t), []):
                for name in r["coverage"]:
                    if name not in items:
                        items.append(name)
        lines += ["| Test | cg_stim | cg_proto | " + " | ".join(items) + " |",
                  "|---|---|---|" + "---|" * len(items)]
        for t in tests:
            runs = [r for r in by.get((0, t), []) if r["stim_cov"] is not None]
            if not runs:
                continue
            def low(key):
                return min(r[key] for r in runs)
            cells = []
            for name in items:
                vals = [r["coverage"].get(name) for r in runs if name in r["coverage"]]
                v = f"{min(vals):.0f}" if vals else ""
                cells.append(f"**{v}**" if name in GOALS.get(t, ()) else v)
            lines.append(f"| T{t} {TESTS[t]} | {low('stim_cov'):.1f} | {low('proto_cov'):.1f} | "
                         + " | ".join(cells) + " |")
        lines.append("")

    # ---- uniform vs targeted
    if 1 in tests and len(bugs) > 1:
        missed = [b for b in bugs if b != 0 and
                  not any(r["status"] == "FAIL" for r in by.get((b, 1), []))]
        lines += ["## Uniform random vs targeted stimulus", "",
                  f"Uniform random (T1) never caught {len(missed)} of {len(bugs) - (0 in bugs)} "
                  f"planted bugs, on any seed: "
                  + (", ".join(f"B{b}" for b in missed) if missed else "none") + ".", ""]

    # ---- triage
    lines += ["## Triage", "",
              "The mismatches printed by each failing run (up to 10 per run) are reduced "
              "to a failure kind and grouped; the operations involved and the latencies "
              "seen are listed per kind.", ""]
    for b in bugs:
        groups = {}
        for t in tests:
            for r in by.get((b, t), []):
                if r["status"] == "PASS":
                    continue
                for kind, op, lat, exp_lat in r["signatures"]:
                    g = groups.setdefault(kind, {"n": 0, "ops": set(), "lat": set(), "exp": set()})
                    g["n"] += 1
                    if op:
                        g["ops"].add(op)
                    if lat is not None:
                        g["lat"].add(lat)
                    if exp_lat is not None:
                        g["exp"].add(exp_lat)
        if not groups:
            continue
        name = "clean" if b == 0 else f"B{b} {BUGS[b]}"
        lines += [f"**{name}**", ""]
        for kind, g in sorted(groups.items(), key=lambda kv: -kv[1]["n"]):
            detail = []
            if g["ops"]:
                detail.append("ops " + ", ".join(sorted(g["ops"])))
            if g["lat"] and ("done late" in kind or "done early" in kind):
                lo, hi = min(g["lat"]), max(g["lat"])
                seen = f"{lo}" if lo == hi else f"{lo}..{hi}"
                detail.append(f"latency {seen} (expected {', '.join(map(str, sorted(g['exp'])))})")
            unit = "times" if kind.startswith(("assertion", "coverage", "simulation", "compile")) else "mismatches"
            lines.append(f"- {kind}: {g['n']} {unit}" + (f"; {'; '.join(detail)}" if detail else ""))
        lines.append("")

    return "\n".join(lines) + "\n", problems


def write_csv(results, path):
    with open(path, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["bug", "bug_name", "test", "test_name", "seed", "status",
                    "checked", "mismatches", "sva_fails", "goals_missed", "stim_cov", "proto_cov",
                    "timeout", "first_signature", "log"])
        for r in sorted(results, key=lambda r: (r["bug"], r["test"], r["seed"])):
            w.writerow([r["bug"], BUGS[r["bug"]], r["test"], TESTS[r["test"]], r["seed"],
                        r["status"], r["checked"], r["mismatches"], r["sva_fails"], r["goals_missed"],
                        r["stim_cov"], r["proto_cov"],
                        r["timeout"], sig_text(r["signatures"][0]) if r["signatures"] else "",
                        rel(r["log"])])


def rel(path):
    """Path relative to the project root, with forward slashes (no user folders in reports)."""
    try:
        return Path(path).resolve().relative_to(ROOT).as_posix()
    except ValueError:
        return Path(path).name


# ----------------------------------------------------------------------------
def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--bugs", type=int, nargs="+", default=list(BUGS),
                    help="builds to run: 0 = clean, 1..9 = planted bug (default: all)")
    ap.add_argument("--tests", type=int, nargs="+", default=list(TESTS),
                    help="tests to run, 0..7 (default: all)")
    ap.add_argument("--seeds", type=int, nargs="+", default=[1, 2, 3])
    ap.add_argument("--num-txn", type=int, default=1000,
                    help="transactions per random test (default 1000)")
    ap.add_argument("--jobs", type=int, default=4, help="parallel jobs (default 4)")
    ap.add_argument("--vivado-bin", help="Vivado bin directory to put on PATH")
    ap.add_argument("--report", default=str(ROOT / "results" / "regression_report.md"))
    args = ap.parse_args()

    for b in args.bugs:
        if b not in BUGS:
            ap.error(f"unknown bug {b}")
    for t in args.tests:
        if t not in TESTS:
            ap.error(f"unknown test {t}")

    tools = find_tools(args.vivado_bin)
    jobs = [(b, t) for b in args.bugs for t in args.tests]
    log(f"regression: {len(jobs)} builds x {len(args.seeds)} seeds, {args.jobs} parallel jobs")

    start = time.time()
    results = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        futures = [pool.submit(run_job, tools, b, t, args.seeds, args.num_txn)
                   for b, t in jobs]
        for fut in concurrent.futures.as_completed(futures):
            results.extend(fut.result())
    merged = merge_coverage(tools, sorted(args.tests), args.seeds) if 0 in args.bugs else None
    elapsed = time.time() - start

    report, problems = build_report(results, sorted(args.bugs), sorted(args.tests),
                                    args.seeds, args.num_txn, elapsed, merged)
    report_path = Path(args.report)
    report_path.parent.mkdir(parents=True, exist_ok=True)
    report_path.write_text(report, encoding="utf-8")
    csv_path = report_path.with_name("regression_runs.csv")
    write_csv(results, csv_path)

    print()
    print(report)
    print(f"written: {report_path}")
    print(f"written: {csv_path}")
    sys.exit(1 if problems else 0)


if __name__ == "__main__":
    main()
