-- audit checks, every hit goes to fact_audit_exceptions
-- is_blocking = 1 holds the timesheet out of fact_timesheets_clean
-- is_blocking = 0 is a warning, the timesheet is still processed
-- a timesheet can show more than once if it breaks more than one rule


-- missing required fields
INSERT INTO fact_audit_exceptions
    (timesheet_id, cntr_id, agy_id, anomaly_code, severity, is_blocking, description)
SELECT
    t.timesheet_id,
    t.cntr_id,
    t.agy_id,
    'ERR_MISSING_DATA',
    'CRITICAL',
    1,
    'Timesheet is missing one or more required fields'
FROM stg_timesheets t
WHERE t.timesheet_id IS NULL
   OR t.week_ending  IS NULL
   OR t.cntr_id      IS NULL
   OR t.agy_id       IS NULL
   OR t.hrs_worked   IS NULL
   OR t.pay_rate     IS NULL
   OR t.bill_rate    IS NULL;

-- week ending must be a real Sunday
INSERT INTO fact_audit_exceptions
    (timesheet_id, cntr_id, agy_id, anomaly_code, severity, is_blocking, description)
SELECT
    t.timesheet_id,
    t.cntr_id,
    t.agy_id,
    'ERR_INVALID_WEEK_ENDING',
    'HIGH',
    1,
    'Week ending (' || t.week_ending || ') is not a valid Sunday'
FROM stg_timesheets t
WHERE t.week_ending IS NOT NULL
  AND (DATE(t.week_ending) IS NULL
       OR DATE(t.week_ending) <> t.week_ending
       OR STRFTIME('%w', t.week_ending) <> '0');

-- hours must be positive and physically plausible
INSERT INTO fact_audit_exceptions
    (timesheet_id, cntr_id, agy_id, anomaly_code, severity, is_blocking, description)
SELECT
    t.timesheet_id,
    t.cntr_id,
    t.agy_id,
    'ERR_INVALID_HOURS',
    'CRITICAL',
    1,
    'Hours worked (' || t.hrs_worked || ') outside 0 to ' || r.max_plausible_weekly_hours
FROM stg_timesheets t
CROSS JOIN ref_statutory_rates r
WHERE t.hrs_worked <= 0
   OR t.hrs_worked > r.max_plausible_weekly_hours;

-- contractor not on file
INSERT INTO fact_audit_exceptions
    (timesheet_id, cntr_id, agy_id, anomaly_code, severity, is_blocking, description)
SELECT
    t.timesheet_id,
    t.cntr_id,
    t.agy_id,
    'ERR_UNKNOWN_CONTRACTOR',
    'CRITICAL',
    1,
    'Contractor ' || t.cntr_id || ' is not on the contractor register'
FROM stg_timesheets t
WHERE t.cntr_id IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM stg_cntrs c WHERE c.cntr_id = t.cntr_id);

-- agency not on file
INSERT INTO fact_audit_exceptions
    (timesheet_id, cntr_id, agy_id, anomaly_code, severity, is_blocking, description)
SELECT
    t.timesheet_id,
    t.cntr_id,
    t.agy_id,
    'ERR_UNKNOWN_AGENCY',
    'CRITICAL',
    1,
    'Agency ' || t.agy_id || ' is not on the agency register'
FROM stg_timesheets t
WHERE t.agy_id IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM stg_agys a WHERE a.agy_id = t.agy_id);

-- contractor is not active
INSERT INTO fact_audit_exceptions
    (timesheet_id, cntr_id, agy_id, anomaly_code, severity, is_blocking, description)
SELECT
    t.timesheet_id,
    t.cntr_id,
    t.agy_id,
    'ERR_SUSPENDED_CONTRACTOR',
    'CRITICAL',
    1,
    'Contractor status is ' || COALESCE(c.status, 'blank') || ', not Active'
FROM stg_timesheets t
JOIN stg_cntrs c ON c.cntr_id = t.cntr_id
WHERE COALESCE(c.status, '') <> 'Active';

-- timesheet billed to a different agency than the one that places the contractor
INSERT INTO fact_audit_exceptions
    (timesheet_id, cntr_id, agy_id, anomaly_code, severity, is_blocking, description)
SELECT
    t.timesheet_id,
    t.cntr_id,
    t.agy_id,
    'ERR_AGENCY_MISMATCH',
    'HIGH',
    1,
    'Timesheet agency ' || t.agy_id || ' does not match contracted agency ' || COALESCE(c.agy_id, 'blank')
FROM stg_timesheets t
JOIN stg_cntrs c ON c.cntr_id = t.cntr_id
WHERE t.agy_id IS NOT NULL
  AND t.agy_id IS NOT c.agy_id;

-- pay rate on timesheet differs from contracted rate
INSERT INTO fact_audit_exceptions
    (timesheet_id, cntr_id, agy_id, anomaly_code, severity, is_blocking, description)
SELECT
    t.timesheet_id,
    t.cntr_id,
    t.agy_id,
    'ERR_PAY_RATE_MISMATCH',
    'HIGH',
    1,
    'Timesheet pay rate (£' || PRINTF('%.2f', t.pay_rate) || ') differs from contracted rate (£'
        || PRINTF('%.2f', c.standard_hour_pay) || ')'
FROM stg_timesheets t
JOIN stg_cntrs c ON c.cntr_id = t.cntr_id
WHERE t.pay_rate IS NOT NULL
  AND (c.standard_hour_pay IS NULL OR ABS(t.pay_rate - c.standard_hour_pay) > 0.005);

-- pay rate below National Minimum Wage
INSERT INTO fact_audit_exceptions
    (timesheet_id, cntr_id, agy_id, anomaly_code, severity, is_blocking, description)
SELECT
    t.timesheet_id,
    t.cntr_id,
    t.agy_id,
    'ERR_BELOW_NMW',
    'CRITICAL',
    1,
    'Pay rate (£' || PRINTF('%.2f', t.pay_rate) || ') below National Minimum Wage (£'
        || PRINTF('%.2f', r.national_minimum_wage) || ')'
FROM stg_timesheets t
CROSS JOIN ref_statutory_rates r
WHERE t.pay_rate < r.national_minimum_wage;

-- bill rate at or below pay rate
INSERT INTO fact_audit_exceptions
    (timesheet_id, cntr_id, agy_id, anomaly_code, severity, is_blocking, description)
SELECT
    t.timesheet_id,
    t.cntr_id,
    t.agy_id,
    'ERR_MARGIN_DEFICIT',
    'CRITICAL',
    1,
    'Pay rate (£' || PRINTF('%.2f', t.pay_rate) || ') >= Bill rate (£' || PRINTF('%.2f', t.bill_rate) || ')'
FROM stg_timesheets t
WHERE t.bill_rate <= t.pay_rate;

-- same contractor and week more than once, flag every copy
WITH duplicate_detection AS (
    SELECT
        timesheet_id,
        cntr_id,
        agy_id,
        week_ending,
        COUNT(*) OVER (PARTITION BY cntr_id, week_ending) AS submissions
    FROM stg_timesheets
    WHERE cntr_id IS NOT NULL
      AND week_ending IS NOT NULL
)
INSERT INTO fact_audit_exceptions
    (timesheet_id, cntr_id, agy_id, anomaly_code, severity, is_blocking, description)
SELECT
    timesheet_id,
    cntr_id,
    agy_id,
    'ERR_DUPLICATE_TIMESHEET',
    'HIGH',
    1,
    submissions || ' timesheets submitted for contractor in week ending ' || week_ending
FROM duplicate_detection
WHERE submissions > 1;

-- same timesheet id used more than once
WITH id_reuse AS (
    SELECT
        timesheet_id,
        cntr_id,
        agy_id,
        COUNT(*) OVER (PARTITION BY timesheet_id) AS uses
    FROM stg_timesheets
    WHERE timesheet_id IS NOT NULL
)
INSERT INTO fact_audit_exceptions
    (timesheet_id, cntr_id, agy_id, anomaly_code, severity, is_blocking, description)
SELECT
    timesheet_id,
    cntr_id,
    agy_id,
    'ERR_DUPLICATE_TIMESHEET_ID',
    'CRITICAL',
    1,
    'Timesheet id used ' || uses || ' times'
FROM id_reuse
WHERE uses > 1;

-- UK Working Time Regulations: average weekly hours over the 17-week reference
-- period must not pass 48. Only tested once the contractor has a full 17 weeks
-- of history. Weeks with no timesheet are left out of the average.
-- Warning only: hours already worked must still be paid.
WITH weekly_hours AS (
    SELECT
        cntr_id,
        week_ending,
        MAX(hrs_worked) AS week_hrs
    FROM stg_timesheets
    WHERE cntr_id IS NOT NULL
      AND hrs_worked > 0
      AND DATE(week_ending) = week_ending
    GROUP BY cntr_id, week_ending
),
first_week AS (
    SELECT cntr_id, MIN(week_ending) AS first_week_ending
    FROM weekly_hours
    GROUP BY cntr_id
),
reference_period AS (
    SELECT
        w.cntr_id,
        w.week_ending,
        (SELECT AVG(x.week_hrs)
           FROM weekly_hours x
          WHERE x.cntr_id = w.cntr_id
            AND x.week_ending >  DATE(w.week_ending, '-' || (r.wtd_reference_weeks * 7) || ' days')
            AND x.week_ending <= w.week_ending) AS avg_weekly_hours,
        f.first_week_ending,
        r.wtd_reference_weeks,
        r.wtd_max_avg_weekly_hours
    FROM weekly_hours w
    JOIN first_week f ON f.cntr_id = w.cntr_id
    CROSS JOIN ref_statutory_rates r
)
INSERT INTO fact_audit_exceptions
    (timesheet_id, cntr_id, agy_id, anomaly_code, severity, is_blocking, description)
SELECT
    t.timesheet_id,
    t.cntr_id,
    t.agy_id,
    'ERR_WTD_BREACH',
    'HIGH',
    0,
    'Average weekly hours over ' || p.wtd_reference_weeks || ' weeks (' || ROUND(p.avg_weekly_hours, 1)
        || ' hrs) exceeds ' || p.wtd_max_avg_weekly_hours || '-hour limit'
FROM stg_timesheets t
JOIN reference_period p
  ON p.cntr_id = t.cntr_id
 AND p.week_ending = t.week_ending
WHERE p.first_week_ending <= DATE(p.week_ending, '-' || ((p.wtd_reference_weeks - 1) * 7) || ' days')
  AND p.avg_weekly_hours > p.wtd_max_avg_weekly_hours;
