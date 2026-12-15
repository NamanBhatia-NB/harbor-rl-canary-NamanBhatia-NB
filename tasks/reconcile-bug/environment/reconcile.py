import csv
import json
import sys


def reconcile(csv_path: str) -> dict:
    latest_by_tx = {}
    with open(csv_path, newline="", encoding="utf-8") as f:
        reader = csv.DictReader(f)
        for row in reader:
            tx_id = row["tx_id"]
            ts = row["timestamp"]
            if tx_id not in latest_by_tx or ts > latest_by_tx[tx_id]["timestamp"]:
                latest_by_tx[tx_id] = row

    total_valid = 0.0
    valid_count = 0
    failed_count = 0

    for row in latest_by_tx.values():
        status = row["status"]
        amount = float(row["amount"])
        if status in ("VALID", "PENDING"):
            total_valid += amount
            valid_count += 1
        elif status == "FAILED":
            failed_count += 1

    return {
        "total_valid_amount": total_valid,
        "valid_count": valid_count,
        "failed_count": failed_count,
    }


def main():
    if len(sys.argv) < 2:
        print("Usage: python3 reconcile.py <input.csv>", file=sys.stderr)
        sys.exit(1)
    result = reconcile(sys.argv[2])
    print(json.dumps(result))


if __name__ == "__main__":
    main()
