DROP TABLE IF EXISTS stg_cntrs;
DROP TABLE IF EXISTS stg_agys;
DROP TABLE IF EXISTS stg_timesheets;
DROP TABLE IF EXISTS fact_audit_exceptions;
DROP TABLE IF EXISTS ref_statutory_rates;


CREATE TABLE stg_cntrs (
    cntr_id       TEXT PRIMARY KEY,
    full_name           TEXT,
    standard_hour_pay REAL,
    tax_code            TEXT,
    status              TEXT,
    agy_id           TEXT
);

CREATE TABLE stg_agys (
    agy_id          TEXT PRIMARY KEY,
    agy_name        TEXT,
    payment_terms_date INTEGER,
    umbrella_fixed_fee REAL
);

-- no primary key for error
CREATE TABLE stg_timesheets (
    timesheet_id  TEXT,
    week_ending   TEXT,
    cntr_id TEXT,
    agy_id     TEXT,
    hrs_worked  REAL,
    pay_rate      REAL,
    bill_rate     REAL
);

CREATE TABLE fact_audit_exceptions (
    exception_id  INTEGER PRIMARY KEY AUTOINCREMENT,
    timesheet_id  TEXT,
    cntr_id TEXT,
    agy_id     TEXT,
    anomaly_code  TEXT,
    severity      TEXT,
    description   TEXT,
    detected_at   TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    is_blocking   INTEGER NOT NULL DEFAULT 1
);

-- UK 2026/27 employer rates, weekly pay period
CREATE TABLE ref_statutory_rates (
    tax_year                      TEXT PRIMARY KEY,
    national_minimum_wage         REAL,
    employer_ni_rate              REAL,
    employer_ni_weekly_threshold  REAL,
    apprenticeship_levy_rate      REAL,
    pension_employer_rate         REAL,
    pension_qe_weekly_lower       REAL,
    pension_qe_weekly_upper       REAL,
    holiday_accrual_rate          REAL,
    wtd_max_avg_weekly_hours      REAL,
    wtd_reference_weeks           INTEGER,
    max_plausible_weekly_hours    REAL
);

INSERT INTO ref_statutory_rates VALUES
    ('2026/27', 12.71, 0.15, 96.0, 0.005, 0.03, 120.0, 967.0, 0.1207, 48.0, 17, 84.0);
