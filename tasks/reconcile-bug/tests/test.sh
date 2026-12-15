#!/bin/bash

mkdir -p /logs/verifier
rm -f /logs/verifier/reward.json /logs/verifier/reward.txt

python3 -I - <<'EOF'
import csv
import json
import random
import subprocess
import tempfile
from collections import defaultdict
from datetime import datetime, timedelta, timezone
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP
from pathlib import Path

SCRIPT = "/app/reconcile.py"
REWARD_PATH = Path("/logs/verifier/reward.txt")
REQUIRED_FIELDS = {"tx_id", "timestamp", "amount", "status"}
STATUS_PRIORITY = {"PENDING": 0, "VALID": 1, "FAILED": 2}
LOCK_WINDOW = timedelta(hours=24)
RNG = random.SystemRandom()


def _parse_ts(raw_ts: str) -> datetime | None:
    if not raw_ts:
        return None
    try:
        dt = datetime.fromisoformat(raw_ts)
    except ValueError:
        return None
    return dt.replace(tzinfo=timezone.utc) if dt.tzinfo is None else dt.astimezone(timezone.utc)


def _parse_amount(raw_amt: str) -> Decimal | None:
    if not raw_amt or "_" in raw_amt:
        return None
    try:
        amt = Decimal(raw_amt)
    except InvalidOperation:
        return None
    return amt if amt.is_finite() and amt >= 0 else None


def ref_reconcile(csv_path: Path) -> tuple[Decimal, int, int]:
    events_by_tx: dict[str, list[tuple[datetime, str, Decimal, int]]] = defaultdict(list)
    with csv_path.open(newline="", encoding="utf-8-sig") as f:
        reader = csv.reader(f)
        header = next(reader, None)
        if header is not None:
            cols = [c.strip() for c in header]
            if len(cols) == 4 and set(cols) == REQUIRED_FIELDS:
                idx = {name: i for i, name in enumerate(cols)}
                for row_idx, row in enumerate(reader):
                    if len(row) != 4:
                        continue
                    tx_id = row[idx["tx_id"]].strip()
                    ts = _parse_ts(row[idx["timestamp"]].strip())
                    status = row[idx["status"]].strip().upper()
                    amt = _parse_amount(row[idx["amount"]].strip())
                    if tx_id and ts is not None and status in STATUS_PRIORITY and amt is not None:
                        events_by_tx[tx_id].append((ts, status, amt, row_idx))

    total_valid = Decimal("0")
    valid_count = 0
    failed_count = 0
    for events in events_by_tx.values():
        events.sort(key=lambda e: (e[0], STATUS_PRIORITY[e[1]], e[3]))
        state, valid_since, amount = None, None, Decimal("0")
        for dt_utc, status, ev_amount, _ in events:
            if state == "FAILED":
                continue
            if state == "VALID":
                if dt_utc - valid_since > LOCK_WINDOW:
                    continue
                if status == "VALID":
                    amount = ev_amount
                elif status == "FAILED":
                    state, amount = "FAILED", ev_amount
            else:
                state, amount = status, ev_amount
                if status == "VALID":
                    valid_since = dt_utc
        if state == "VALID":
            total_valid += amount
            valid_count += 1
        elif state == "FAILED":
            failed_count += 1

    quantized = total_valid.quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
    return quantized, valid_count, failed_count


def run_cli(*args: str, cwd: Path | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["python3", "-I", SCRIPT, *args],
        capture_output=True,
        text=True,
        timeout=15,
        cwd=str(cwd) if cwd else None,
    )


def assert_matches_ref(name: str, csv_path: Path, cwd: Path) -> None:
    exp_total, exp_valid, exp_failed = ref_reconcile(csv_path)
    proc = run_cli(str(csv_path), cwd=cwd)
    assert proc.returncode == 0, f"{name}: exited {proc.returncode}, stderr={proc.stderr!r}"
    try:
        data = json.loads(proc.stdout.strip())
    except json.JSONDecodeError as exc:
        raise AssertionError(f"{name}: invalid JSON {proc.stdout!r}: {exc}") from exc

    assert isinstance(data, dict), f"{name}: expected JSON object, got {type(data).__name__}"
    for key in ("total_valid_amount", "valid_count", "failed_count"):
        assert key in data, f"{name}: missing key {key!r} in {data}"

    total = data["total_valid_amount"]
    assert isinstance(total, (int, float)) and not isinstance(total, bool), (
        f"{name}: total_valid_amount must be a JSON number, got {total!r}"
    )
    assert Decimal(str(total)) == exp_total, (
        f"{name}: total_valid_amount expected {exp_total}, got {total!r}"
    )

    valid_count = data["valid_count"]
    assert type(valid_count) is int and valid_count == exp_valid, (
        f"{name}: valid_count expected {exp_valid}, got {valid_count!r}"
    )

    failed_count = data["failed_count"]
    assert type(failed_count) is int and failed_count == exp_failed, (
        f"{name}: failed_count expected {exp_failed}, got {failed_count!r}"
    )
    print(f"  PASS {name}: {data}")


def rand_id(prefix: str) -> str:
    return f"{prefix}_{RNG.randrange(10**8, 10**9):x}"


def rand_quarter_amount() -> Decimal:
    return Decimal(RNG.randint(45, 399)) * Decimal("0.25")


def rand_cent_amount(exclude: set[Decimal] | None = None) -> Decimal:
    while True:
        val = Decimal(RNG.randint(1100, 9999)) / Decimal("100")
        if exclude is None or val not in exclude:
            return val


def fmt_tz(dt_utc: datetime, tz_name: str) -> str:
    if tz_name == "Z":
        return dt_utc.strftime("%Y-%m-%dT%H:%M:%SZ")
    if tz_name == "naive":
        return dt_utc.strftime("%Y-%m-%dT%H:%M:%S")
    if tz_name == "+02:00":
        return (dt_utc + timedelta(hours=2)).strftime("%Y-%m-%dT%H:%M:%S+02:00")
    if tz_name == "-05:00":
        return (dt_utc - timedelta(hours=5)).strftime("%Y-%m-%dT%H:%M:%S-05:00")
    if tz_name == "+05:30":
        return (dt_utc + timedelta(hours=5, minutes=30)).strftime("%Y-%m-%dT%H:%M:%S+05:30")
    raise ValueError(tz_name)


def build_check1_csv(path: Path) -> None:
    base = datetime(2025, 1, 1, tzinfo=timezone.utc) + timedelta(
        days=RNG.randint(0, 300), seconds=RNG.randint(0, 80000)
    )
    rows: list[str] = []
    for i in range(RNG.randint(3, 6)):
        ts = fmt_tz(base + timedelta(minutes=i * 17), "Z")
        rows.append(f"{rand_id('c1v')},{ts},{rand_quarter_amount():.2f},VALID")
    for i in range(RNG.randint(2, 4)):
        ts = fmt_tz(base + timedelta(minutes=200 + i * 19), "Z")
        rows.append(f"{rand_id('c1f')},{ts},{rand_quarter_amount():.2f},FAILED")
    RNG.shuffle(rows)
    path.write_text("tx_id,timestamp,amount,status\n" + "\n".join(rows) + "\n", encoding="utf-8")


def build_check2_csv(path: Path) -> None:
    base = datetime(2025, 2, 1, tzinfo=timezone.utc) + timedelta(
        days=RNG.randint(0, 300), seconds=RNG.randint(0, 80000)
    )
    extra_valid = [rand_cent_amount() for _ in range(RNG.randint(1, 3))]
    fixed_a, fixed_b = Decimal("0.10"), Decimal("0.20")
    while True:
        dollars = RNG.randint(2, 80)
        tenths = RNG.randint(0, 9)
        hundredths = RNG.randint(0, 9)
        cand_c = Decimal(f"{dollars}.{tenths}{hundredths}5")
        if cand_c == Decimal("2.675"):
            continue
        all_valid = [fixed_a, fixed_b, cand_c, *extra_valid]
        dec_round = sum(all_valid, Decimal("0")).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
        flt_sum = sum(float(x) for x in all_valid)
        if float(dec_round) != flt_sum and float(dec_round) != round(flt_sum, 2):
            break

    valid_cases = ["valid", "Valid", "VALID", " valid "]
    pending_cases = ["pending", "Pending", "PENDING", " pending "]
    failed_cases = ["failed", "Failed", "FAILED", " failed "]

    rows: list[str] = []
    for i, amt in enumerate(all_valid):
        ts = fmt_tz(base + timedelta(minutes=i * 11), "Z")
        tx = f" {rand_id('c2v')} " if i % 2 == 0 else rand_id("c2v")
        st = RNG.choice(valid_cases)
        amt_str = f" {amt} " if i % 2 == 0 else f"{amt}"
        ts_str = f" {ts} " if i % 2 == 0 else ts
        rows.append(f"{tx},{ts_str},{amt_str},{st}")

    for i in range(RNG.randint(2, 4)):
        ts = fmt_tz(base + timedelta(minutes=150 + i * 13), "Z")
        rows.append(f" {rand_id('c2p')} , {ts} , {rand_cent_amount()} ,{RNG.choice(pending_cases)}")

    for i in range(RNG.randint(1, 3)):
        ts = fmt_tz(base + timedelta(minutes=300 + i * 17), "Z")
        rows.append(f"{rand_id('c2f')},{ts},{rand_cent_amount()},{RNG.choice(failed_cases)}")

    RNG.shuffle(rows)
    path.write_text("tx_id,timestamp,amount,status\n" + "\n".join(rows) + "\n", encoding="utf-8")


def build_check3_csv(path: Path) -> None:
    cols = ["tx_id", "timestamp", "amount", "status"]
    while cols == ["tx_id", "timestamp", "amount", "status"]:
        RNG.shuffle(cols)

    def make_row(tx_id: str, ts_str: str, amt_str: str, status_str: str) -> str:
        mapping = {"tx_id": tx_id, "timestamp": ts_str, "amount": amt_str, "status": status_str}
        return ",".join(mapping[c] for c in cols)

    base = datetime(2025, 3, 1, 15, RNG.randint(0, 45), RNG.randint(0, 59), tzinfo=timezone.utc) + timedelta(
        days=RNG.randint(0, 250)
    )
    rows: list[str] = []

    # Chained VALID updates within 24h must NOT reset the 24h finality clock
    chain_id = rand_id("chain")
    chain_a1 = rand_cent_amount()
    chain_a2 = rand_cent_amount({chain_a1})
    rows.append(make_row(chain_id, fmt_tz(base, "-05:00"), f"{chain_a1}", "VALID"))
    rows.append(make_row(chain_id, fmt_tz(base + timedelta(hours=20), "+02:00"), f"{chain_a2}", "VALID"))
    rows.append(make_row(chain_id, fmt_tz(base + timedelta(hours=30), "Z"), f"{chain_a2}", "FAILED"))

    # Exact 24h (86400s) FAILED reversal vs 86401s locked VALID
    eq24_id = rand_id("eq24")
    eq24_amt = rand_cent_amount()
    rows.append(make_row(eq24_id, fmt_tz(base, "-05:00"), f"{eq24_amt}", "VALID"))
    rows.append(make_row(eq24_id, fmt_tz(base + timedelta(seconds=86400), "+02:00"), f"{eq24_amt}", "FAILED"))

    over24_id = rand_id("over24")
    over24_amt = rand_cent_amount()
    rows.append(make_row(over24_id, fmt_tz(base, "-05:00"), f"{over24_amt}", "VALID"))
    rows.append(make_row(over24_id, fmt_tz(base + timedelta(seconds=86401), "+02:00"), f"{over24_amt}", "FAILED"))

    locked_id = rand_id("locked")
    locked_a1 = rand_cent_amount()
    locked_a2 = rand_cent_amount({locked_a1})
    rows.append(make_row(locked_id, fmt_tz(base, "Z"), f"{locked_a1}", "VALID"))
    rows.append(make_row(locked_id, fmt_tz(base + timedelta(seconds=86401), "+05:30"), f"{locked_a2}", "VALID"))

    # Terminal FAILED ignoring later VALID
    term_id = rand_id("term")
    term_amt = rand_cent_amount()
    rows.append(make_row(term_id, fmt_tz(base, "naive"), f"{term_amt}", "FAILED"))
    rows.append(make_row(term_id, fmt_tz(base + timedelta(hours=3), "Z"), f"{term_amt}", "VALID"))

    # VALID ignoring later PENDING
    norev_id = rand_id("norev")
    norev_amt = rand_cent_amount()
    rows.append(make_row(norev_id, fmt_tz(base, "Z"), f"{norev_amt}", "VALID"))
    rows.append(make_row(norev_id, fmt_tz(base + timedelta(hours=1), "+05:30"), f"{norev_amt}", "PENDING"))

    # PENDING-only and PENDING -> VALID -> FAILED (clock starts at VALID)
    pend_id = rand_id("pend")
    pend_amt = rand_cent_amount()
    rows.append(make_row(pend_id, fmt_tz(base, "naive"), f"{pend_amt}", "PENDING"))
    rows.append(make_row(pend_id, fmt_tz(base + timedelta(hours=2), "Z"), f"{pend_amt}", "PENDING"))

    pv_id = rand_id("pv")
    pv_amt = rand_cent_amount()
    rows.append(make_row(pv_id, fmt_tz(base, "naive"), f"{pv_amt}", "PENDING"))
    rows.append(make_row(pv_id, fmt_tz(base + timedelta(hours=10), "Z"), f"{pv_amt}", "VALID"))
    rows.append(make_row(pv_id, fmt_tz(base + timedelta(hours=29), "+02:00"), f"{pv_amt}", "FAILED"))

    # Exact-UTC ties: FAILED > VALID > PENDING, and later-row tie-break
    tief_id = rand_id("tief")
    tief_amt = rand_cent_amount()
    rows.append(make_row(tief_id, fmt_tz(base, "+05:30"), f"{tief_amt}", "FAILED"))
    rows.append(make_row(tief_id, fmt_tz(base, "Z"), f"{tief_amt}", "VALID"))

    tiev_id = rand_id("tiev")
    tiev_a1 = rand_cent_amount()
    tiev_a2 = rand_cent_amount({tiev_a1})
    rows.append(make_row(tiev_id, fmt_tz(base, "Z"), f"{tiev_a1}", "VALID"))
    rows.append(make_row(tiev_id, fmt_tz(base, "+05:30"), f"{tiev_a2}", "VALID"))

    # Mixed TZ chronological comparison (10:00-05:00 = 15:00Z > 14:00+02:00 = 12:00Z)
    tzc_id = rand_id("tzc")
    tzc_amt = rand_cent_amount()
    rows.append(make_row(tzc_id, fmt_tz(base, "-05:00"), f"{tzc_amt}", "VALID"))
    rows.append(make_row(tzc_id, fmt_tz(base - timedelta(hours=3), "+02:00"), f"{tzc_amt}", "FAILED"))

    # Malformed rows targeting chain_id inside 24h window + standalone malformed rows
    rows.extend([
        make_row(chain_id, fmt_tz(base + timedelta(hours=2), "Z"), "-5.00", "FAILED"),
        make_row(chain_id, fmt_tz(base + timedelta(hours=3), "Z"), "NaN", "FAILED"),
        make_row(chain_id, fmt_tz(base + timedelta(hours=4), "Z"), "Inf", "FAILED"),
        make_row(chain_id, fmt_tz(base + timedelta(hours=5), "Z"), "bad-num", "FAILED"),
        make_row(chain_id, "not-a-date", f"{chain_a2}", "FAILED"),
        make_row(chain_id, fmt_tz(base + timedelta(hours=6), "Z"), f"{chain_a2}", "UNKNOWN"),
        f"FAILED,{chain_id},{chain_a2}",
        f"FAILED,{chain_id},{chain_a2},{fmt_tz(base + timedelta(hours=7), 'Z')},extra",
        make_row("   ", fmt_tz(base, "Z"), "999.00", "VALID"),
        make_row(rand_id("bad1"), fmt_tz(base, "Z"), "-1.00", "VALID"),
        make_row(rand_id("bad2"), fmt_tz(base, "Z"), "NaN", "VALID"),
        make_row(rand_id("bad3"), fmt_tz(base, "Z"), "Infinity", "FAILED"),
        make_row(rand_id("bad4"), "2025-13-45T00:00:00Z", "50.00", "VALID"),
        make_row(rand_id("bad5"), fmt_tz(base, "Z"), "50.00", "REVERSED"),
        f"VALID,{rand_id('bad6')},50.00",
        f"VALID,{rand_id('bad7')},50.00,{fmt_tz(base, 'Z')},extra",
    ])

    RNG.shuffle(rows)
    header = "\ufeff" + ",".join(cols)
    path.write_text(header + "\n" + "\n".join(rows) + "\n", encoding="utf-8")


def main() -> None:
    score = Decimal("0.00")
    try:
        script_path = Path(SCRIPT)
        if script_path.is_symlink() or not script_path.is_file():
            print(f"FAIL precheck: {SCRIPT} missing or is a symlink")
            return

        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)

            checks = [
                ("check1_cli_basic", Decimal("0.20"), build_check1_csv, True),
                ("check2_pending_decimal_whitespace", Decimal("0.30"), build_check2_csv, False),
                ("check3_bom_order_tz_state_malformed", Decimal("0.50"), build_check3_csv, False),
            ]

            for idx, (label, weight, builder, check_no_arg) in enumerate(checks, start=1):
                try:
                    if check_no_arg:
                        no_arg = run_cli(cwd=tmp_dir)
                        assert no_arg.returncode != 0, "missing CLI arg must exit non-zero"
                    for sample in (1, 2):
                        csv_path = tmp_dir / f"c{idx}_s{sample}.csv"
                        builder(csv_path)
                        assert_matches_ref(f"{label}_s{sample}", csv_path, tmp_dir)
                    score += weight
                    print(f"CHECK {idx} ({label}): PASS (+{weight})")
                except Exception as exc:
                    print(f"CHECK {idx} ({label}): FAIL (+0.00) -> {exc}")
    finally:
        REWARD_PATH.write_text(f"{score:.2f}\n", encoding="utf-8")
        print(f"FINAL REWARD: {score:.2f}")


if __name__ == "__main__":
    main()
EOF
if [ $? -ne 0 ]; then
  echo "0.00" > /logs/verifier/reward.txt
fi
