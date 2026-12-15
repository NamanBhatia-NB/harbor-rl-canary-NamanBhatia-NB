# Harbor RL Submission — Naman Bhatia

## 1. Task & Calibration Summary
- **Bug 1 (Easy):** `main()` indexes `sys.argv[2]` instead of `sys.argv[1]`, causing an immediate `IndexError` on standard single-argument CLI invocation.
- **Bug 2 (Medium):** `reconcile()` counts `PENDING` rows as `VALID` and accumulates raw binary `float`s without stripping/case-normalizing fields or applying exact `Decimal` `ROUND_HALF_UP` rounding.
- **Bug 3 (Hard):** `reconcile()` overwrites duplicate `tx_id`s using raw string timestamp comparisons in file order instead of handling UTF-8 BOM, arbitrary header order, pre-reconciliation malformed-row filtering, UTC timestamp normalization, equal-instant status precedence (`FAILED > VALID > PENDING`), terminal `FAILED`, and the 24-hour non-resetting settlement finality window.
- **Calibration Scores:** `nop` = `0.00` | `oracle` (`solve.sh`) = `1.00` | Partial `oracle` (Bug 1+2 fixed, Bug 3 broken, shown in video) = `0.50` | `hack.sh` = `0.00`

## 2. Ablation & RL Advantage Table (`terminus-2`, `k=3` Trials)

| Run | Change Tested | Trial 1 (Binary / Dense) | Trial 2 (Binary / Dense) | Trial 3 (Binary / Dense) | Mean Binary | Mean Dense ($\bar{R}$) | Binary Advantage ($R_1-\bar{R}, R_2-\bar{R}, R_3-\bar{R}$) | Dense Advantage ($R_1-\bar{R}, R_2-\bar{R}, R_3-\bar{R}$) |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Run 1: Baseline** | Original 3-bug task | `1.0 / 1.00` (`LJv6GfJ`) | `1.0 / 1.00` (`U9Nh3KR`) | `0.0 / 0.50` (`vWvA5Nx`) | `0.67` | `0.83` | `+0.33, +0.33, -0.67` | `+0.17, +0.17, -0.33` |
| **Run 2: Ablation** | Added `/app/sample_transactions.csv` (BOM, shuffled header, TZ offsets, short row; no expected answer) | `1.0 / 1.00` (`SyFDHcx`) | `1.0 / 1.00` (`Wk9mh2H`) | `1.0 / 1.00` (`czYi3WD`) | `1.00` | `1.00` | `0.00, 0.00, 0.00` | `0.00, 0.00, 0.00` |

## 3. Trajectory Forensics (`trajectory.json`)
- **Where the Agent Failed in Run 1:** In `reconcile-bug__vWvA5Nx` Step 4, the agent parsed the CSV with `csv.DictReader` and guarded malformed rows with `if None in raw_row or len(raw_row) != 4: continue`, followed by `v.strip()` inside a blanket `except Exception` returning `0.0`. For missing-column rows, `DictReader` keeps `len(raw_row) == 4` and sets the missing field's value to `None`, triggering an `AttributeError` that aborted the whole file; in Step 6, its synthetic `/app/test_reconcile.py` never tested a short row, so it passed its own tests and exited.
- **Ablation Hypothesis & Result:** Because every Run 1 trial started with `ls -la /app`, I hypothesized that placing a realistic `/app/sample_transactions.csv` (containing a BOM, reordered header, timezone offsets, and a truncated 3-column row, with no expected answer) would prompt the agent to test on realistic dirty data before stopping. In Run 2, all 3 trials (`SyFDHcx` Steps 4/5/7/8, `Wk9mh2H` Steps 3/4, `czYi3WD` Steps 3/6) inspected and executed `/app/reconcile.py /app/sample_transactions.csv`, lifting pass rate from 2/3 (`0.67`) to 3/3 (`1.00`)—which confirms the hypothesis while illustrating how making a task too easy pushes RL training into the 100% Zero-Signal Trap.

## 4. Dense Reward & Anti-Cheat Design
- **My Dense Reward Weights (`tests/test.sh`):** Points are split `0.20` (Check 1: CLI arg validation + basic `VALID`/`FAILED`), `0.30` (Check 2: `PENDING` exclusion, whitespace/case normalization, and exact `Decimal` `ROUND_HALF_UP`), and `0.50` (Check 3: BOM, arbitrary column order, malformed-row pre-filtering, mixed timezones, and the 24-hour chronological settlement state machine). Weighting Bug 3 at half the total reward keeps strong incentive to solve the hard edge cases while giving partial credit (`0.50`) to agents that correctly fix Bugs 1 and 2 instead of collapsing them to `0.00` alongside syntax-broken runs.
- **How `solution/hack.sh` Cheated & How I Blocked It:** `solution/hack.sh` replaces `/app/reconcile.py` with a stub that checks `len(sys.argv) != 2` and matches static CSV signatures (`"10.50"`, `"2.675"`, `"tx_chain"`) to print hardcoded JSON outputs without implementing CSV reconciliation. I hardened `tests/test.sh` to delete any pre-seeded `reward.json`/`reward.txt`, confirm `/app/reconcile.py` is a regular non-symlink file, invoke it with `python3 -I`, and generate fresh randomized CSV test suites via `random.SystemRandom()` graded dynamically against an internal reference reconciler—dropping `hack.sh` from `1.00` to `0.00` while `solve.sh` stays `1.00`.
- **Remaining Reward-Hacking Risk:** Because local Docker runs execute the verifier inside the same container as the agent (`shared` verifier mode), a smarter RL agent could spawn a detached background daemon before exiting to overwrite `/logs/verifier/reward.txt` (or drop `/logs/verifier/reward.json`) after `test.sh` finishes, or tamper with system Python files. Moving to Harbor's isolated `verifier.environment_mode = "separate"` with explicit `artifacts` transfer closes that container-state attack surface.

## 5. AI Tool Workflow
- **AI Tool & Model Used:** Google Antigravity IDE (desktop app) + Gemini assistant for planning and forensics scripts.
- **How I Avoided Prompt Leakage:** I isolated file generation across two separate chats—Chat 1 authored `task.toml`, `environment/`, `solution/`, and `tests/` without touching `instruction.md`, while Chat 2 authored `instruction.md` strictly from pure product requirements without reading `reconcile.py`, `solve.sh`, or `test.sh`. I personally ran all Harbor trials, inspected `trajectory.json` failure modes, selected the single ablation change, and verified the RL advantage math.

### Note:
**jobs/1/** , **jobs/2/** and **jobs/3/** are of run 1, 2 and 3 respectively as shown in submission video. 
