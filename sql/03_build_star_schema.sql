DROP TABLE IF EXISTS dim_agency;
DROP TABLE IF EXISTS dim_contractor;
DROP TABLE IF EXISTS fact_timesheets_clean;

CREATE TABLE dim_agency (
    agy_id              TEXT PRIMARY KEY,
    agy_name            TEXT,
    payment_terms_date  INTEGER,
    umbrella_fixed_fee  REAL
);
INSERT INTO dim_agency SELECT * FROM stg_agys;

CREATE TABLE dim_contractor (
    cntr_id            TEXT PRIMARY KEY,
    full_name          TEXT,
    standard_hour_pay  REAL,
    tax_code           TEXT,
    status             TEXT,
    agy_id             TEXT
);
INSERT INTO dim_contractor SELECT * FROM stg_cntrs;

CREATE TABLE fact_timesheets_clean AS
WITH base AS (
    SELECT
        t.timesheet_id,
        t.week_ending,
        t.cntr_id,
        t.agy_id,
        t.hrs_worked,
        t.pay_rate,
        t.bill_rate,
        a.umbrella_fixed_fee,
        ROUND(t.hrs_worked * t.bill_rate, 2)                  AS gross_billed_agency,
        ROUND(t.hrs_worked * t.pay_rate, 2)                   AS contractor_gross_pay,
        ROUND((t.bill_rate - t.pay_rate) * t.hrs_worked, 2)   AS gross_margin,
        ROUND(((t.bill_rate - t.pay_rate) * t.hrs_worked) + a.umbrella_fixed_fee, 2) AS total_umbrella_profit
    FROM stg_timesheets t
    INNER JOIN dim_agency a ON t.agy_id = a.agy_id
    WHERE t.timesheet_id IS NOT NULL
      AND NOT EXISTS (
          SELECT 1
          FROM fact_audit_exceptions e
          WHERE e.is_blocking = 1
            AND e.timesheet_id = t.timesheet_id
      )
),
with_holiday AS (
    SELECT
        b.*,
        ROUND(b.contractor_gross_pay * r.holiday_accrual_rate, 2) AS holiday_pay_accrual
    FROM base b
    CROSS JOIN ref_statutory_rates r
),
with_oncosts AS (
    SELECT
        h.*,
        ROUND(MAX(0, h.contractor_gross_pay + h.holiday_pay_accrual - r.employer_ni_weekly_threshold)
              * r.employer_ni_rate, 2)                                        AS employer_ni,
        ROUND(MAX(0, MIN(h.contractor_gross_pay + h.holiday_pay_accrual, r.pension_qe_weekly_upper)
                     - r.pension_qe_weekly_lower)
              * r.pension_employer_rate, 2)                                   AS employer_pension,
        ROUND((h.contractor_gross_pay + h.holiday_pay_accrual)
              * r.apprenticeship_levy_rate, 2)                                AS apprenticeship_levy
    FROM with_holiday h
    CROSS JOIN ref_statutory_rates r
)
SELECT
    o.*,
    ROUND(o.holiday_pay_accrual + o.employer_ni + o.employer_pension + o.apprenticeship_levy, 2)
        AS total_employment_costs,
    ROUND(o.total_umbrella_profit
          - (o.holiday_pay_accrual + o.employer_ni + o.employer_pension + o.apprenticeship_levy), 2)
        AS net_profit
FROM with_oncosts o;

-- loss after employment costs, warning only
INSERT INTO fact_audit_exceptions
    (timesheet_id, cntr_id, agy_id, anomaly_code, severity, is_blocking, description)
SELECT
    f.timesheet_id,
    f.cntr_id,
    f.agy_id,
    'WARN_NET_MARGIN_LOSS',
    'MEDIUM',
    0,
    'Net profit after employment costs is -£' || PRINTF('%.2f', -f.net_profit)
        || ' (bill rate is ' || PRINTF('%.1f', (f.bill_rate / f.pay_rate - 1) * 100) || '% over pay rate)'
FROM fact_timesheets_clean f
WHERE f.net_profit < 0;
