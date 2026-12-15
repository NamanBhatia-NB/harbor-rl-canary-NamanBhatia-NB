Fix `/app/reconcile.py` so that it satisfies the transaction reconciliation specification below.

## CLI Interface

- **Target file**: `/app/reconcile.py`
- **Invocation**: `python3 /app/reconcile.py <path-to-csv>`
- Exit with a non-zero exit code if no `<path-to-csv>` argument is provided.

## Input Format

- UTF-8 CSV file (which may include a UTF-8 BOM) containing the four header columns `tx_id`, `timestamp`, `amount`, and `status` in any column order.

## Output Format

- Print a single JSON object to `stdout` with the exact keys:
  - `total_valid_amount` (JSON number)
  - `valid_count` (integer)
  - `failed_count` (integer)

## Field Normalization & Status Rules

- Strip leading and trailing whitespace from all fields (`tx_id`, `timestamp`, `amount`, `status`).
- Match `status` case-insensitively against `VALID`, `FAILED`, and `PENDING`.
- After reconciling each `tx_id`'s chronological lifecycle:
  - Transactions whose final state is `VALID` increment `valid_count` and add their final settled `amount` to `total_valid_amount`.
  - Transactions whose final state is `FAILED` increment `failed_count`.
  - Transactions whose final state is `PENDING` do not contribute to `valid_count`, `failed_count`, or `total_valid_amount`.

## Chronological Lifecycle & Settlement Finality

- Rows in the CSV may appear in any order, not necessarily chronological order; each `tx_id`'s lifecycle is determined by the chronological UTC order of its well-formed events (ISO-8601 timestamps with timezone offsets such as `Z`, `+05:30`, or `-04:00`, or naive timestamps without an offset treated as UTC).
- If multiple well-formed rows for the same `tx_id` share the exact same UTC instant, status precedence applies (`FAILED` > `VALID` > `PENDING`), and if both timestamp and status are identical, the row appearing later in the CSV takes precedence.
- State transitions for each `tx_id` across its chronological timeline follow these rules:
  - `FAILED` is permanently terminal: once a transaction enters `FAILED`, no subsequent event (`VALID` or `PENDING`) can change its state or amount.
  - Once a transaction first enters `VALID` (its settlement start time), a 24-hour settlement finality window begins:
    - Subsequent `PENDING` events cannot revert a `VALID` transaction and are ignored.
    - Within 24 hours (inclusive, i.e., up to and including 86,400 seconds after the first `VALID` timestamp), a later `VALID` event updates the transaction's settled amount without extending or resetting the 24-hour window, and a `FAILED` event reverses the transaction into terminal `FAILED`.
    - Strictly more than 24 hours after the first `VALID` timestamp, the transaction is finalized and locked: all later events (`VALID`, `FAILED`, or `PENDING`) are ignored.
  - Transactions whose final state is `PENDING` do not contribute to `valid_count`, `failed_count`, or `total_valid_amount`.

## Malformed Rows

Skip a row before reconciliation if any of the following apply, so that malformed rows never participate in or affect the lifecycle of any `tx_id`:

- Missing or extra CSV columns.
- Blank `tx_id` (empty after stripping whitespace).
- Unparseable `timestamp`.
- Missing, non-numeric, negative, `NaN`, or `Inf` `amount`.
- Unknown `status` (anything other than `VALID`, `FAILED`, or `PENDING` case-insensitively after stripping whitespace).

## Arithmetic & Rounding

- Accumulate `total_valid_amount` using exact decimal arithmetic.
- Output `total_valid_amount` as a JSON number rounded to 2 decimal places using half-up rounding (`ROUND_HALF_UP`).
