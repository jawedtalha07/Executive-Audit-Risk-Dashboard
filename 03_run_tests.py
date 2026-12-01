"""
Sanity checks on the warehouse after the pipeline has run
Run it with: python3 03_run_tests.py
Exits with code 1 if any check fails.
"""
import sqlite3
import sys
from contextlib import closing
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent
DB_PATH  = BASE_DIR / "data" / "contractorpay.db"

PLANTED_MARGIN_ROWS = ["TS-00021", "TS-00086", "TS-00211"]


def scalar(cur, query, params=()):
    return cur.execute(query, params).fetchone()[0]


def run_tests():
    if not DB_PATH.exists():
        sys.exit(f"{DB_PATH} not found. Run 02_run_pipeline.py first.")

    failures = []

    def check(n, ok, pass_msg, fail_msg):
        if ok:
            print(f"[PASS] {n}. {pass_msg}")
        else:
            print(f"[FAILED] {n}. {fail_msg}")
            failures.append(n)

    with closing(sqlite3.connect(DB_PATH)) as conn:
        cur = conn.cursor()
        print("Running warehouse checks...\n")

        # no loss making bill rates in the clean table
        bad_margins = scalar(
            cur, "SELECT COUNT(*) FROM fact_timesheets_clean WHERE bill_rate <= pay_rate OR gross_margin <= 0")
        check(1, bad_margins == 0,
              "No zero or negative margins in fact_timesheets_clean",
              f"{bad_margins} zero/negative margins in fact_timesheets_clean")

        # every staged row is either clean or held, never both, never neither
        staged = scalar(cur, "SELECT COUNT(*) FROM stg_timesheets")
        clean = scalar(cur, "SELECT COUNT(*) FROM fact_timesheets_clean")
        held = scalar(cur, """
            SELECT COUNT(*) FROM stg_timesheets t
            WHERE EXISTS (SELECT 1 FROM fact_audit_exceptions e
                          WHERE e.is_blocking = 1 AND e.timesheet_id IS t.timesheet_id)""")
        lost = scalar(cur, """
            SELECT COUNT(*) FROM stg_timesheets t
            WHERE NOT EXISTS (SELECT 1 FROM fact_timesheets_clean c WHERE c.timesheet_id = t.timesheet_id)
              AND NOT EXISTS (SELECT 1 FROM fact_audit_exceptions e
                              WHERE e.is_blocking = 1 AND e.timesheet_id IS t.timesheet_id)""")
        leaked = scalar(cur, """
            SELECT COUNT(*) FROM fact_timesheets_clean c
            WHERE EXISTS (SELECT 1 FROM fact_audit_exceptions e
                          WHERE e.is_blocking = 1 AND e.timesheet_id = c.timesheet_id)""")
        check(2, lost == 0 and leaked == 0 and clean + held == staged,
              f"Row counts reconcile ({clean} clean + {held} held = {staged} staged)",
              f"{clean} clean + {held} held vs {staged} staged; {lost} unaccounted, {leaked} held rows in clean")

        # every copy of a duplicate is flagged and held
        dup_rows = scalar(cur, """
            SELECT COUNT(*) FROM (
                SELECT t.timesheet_id,
                       COUNT(*) OVER (PARTITION BY t.cntr_id, t.week_ending) AS n
                FROM stg_timesheets t) d
            WHERE d.n > 1""")
        dup_flagged = scalar(cur, """
            SELECT COUNT(DISTINCT timesheet_id) FROM fact_audit_exceptions
            WHERE anomaly_code = 'ERR_DUPLICATE_TIMESHEET' AND is_blocking = 1""")
        check(3, dup_rows > 0 and dup_flagged == dup_rows,
              f"All {dup_rows} duplicate timesheet copies flagged and held",
              f"{dup_flagged} of {dup_rows} duplicate copies flagged")

        # planted margin rows caught
        placeholders = ",".join("?" * len(PLANTED_MARGIN_ROWS))
        margin_hits = scalar(cur, f"""
            SELECT COUNT(DISTINCT timesheet_id) FROM fact_audit_exceptions
            WHERE anomaly_code = 'ERR_MARGIN_DEFICIT' AND timesheet_id IN ({placeholders})""",
            PLANTED_MARGIN_ROWS)
        check(4, margin_hits == len(PLANTED_MARGIN_ROWS),
              f"All {len(PLANTED_MARGIN_ROWS)} planted margin deficits caught",
              f"only {margin_hits} of {len(PLANTED_MARGIN_ROWS)} planted margin deficits caught")

        # nobody who is not Active gets paid
        inactive_paid = scalar(cur, """
            SELECT COUNT(*) FROM fact_timesheets_clean f
            JOIN dim_contractor c ON c.cntr_id = f.cntr_id
            WHERE COALESCE(c.status, '') <> 'Active'""")
        check(5, inactive_paid == 0,
              "No suspended or inactive contractors in fact_timesheets_clean",
              f"{inactive_paid} timesheets for non-active contractors in fact_timesheets_clean")

        # working time breaches found, and only with a full 17-week history
        wtd = scalar(cur, "SELECT COUNT(*) FROM fact_audit_exceptions WHERE anomaly_code = 'ERR_WTD_BREACH'")
        wtd_early = scalar(cur, """
            SELECT COUNT(*) FROM fact_audit_exceptions e
            JOIN stg_timesheets t ON t.timesheet_id = e.timesheet_id
            CROSS JOIN ref_statutory_rates r
            WHERE e.anomaly_code = 'ERR_WTD_BREACH'
              AND (SELECT MIN(x.week_ending) FROM stg_timesheets x WHERE x.cntr_id = t.cntr_id)
                  > DATE(t.week_ending, '-' || ((r.wtd_reference_weeks - 1) * 7) || ' days')""")
        check(6, wtd > 0 and wtd_early == 0,
              f"Found {wtd} Working Time breaches, all with a full reference period",
              f"{wtd} breaches found, {wtd_early} flagged before a full reference period")

        # net profit = umbrella profit - employment costs
        net_off = scalar(cur, """
            SELECT COUNT(*) FROM fact_timesheets_clean
            WHERE ABS(total_umbrella_profit - total_employment_costs - net_profit) > 0.011
               OR total_employment_costs < 0""")
        check(7, net_off == 0,
              "Net profit reconciles to profit minus employment costs",
              f"{net_off} rows where net profit does not reconcile")

    if failures:
        print(f"\nFAILED: {len(failures)} check(s) failed: {failures}")
        sys.exit(1)
    print("\nAll checks passed.")


if __name__ == "__main__":
    run_tests()
