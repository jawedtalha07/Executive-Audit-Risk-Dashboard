DROP VIEW IF EXISTS v_agency_performance;
DROP VIEW IF EXISTS v_executive_kpi_summary;



CREATE VIEW v_agency_performance AS
WITH weekly_performance AS (
    SELECT
        f.agy_id,
        a.agy_name,
        f.week_ending,
        COUNT(DISTINCT f.cntr_id)       AS active_cntrs,
        COUNT(f.timesheet_id)           AS total_timesheets,
        SUM(f.gross_billed_agency)      AS total_billed,
        SUM(f.contractor_gross_pay)     AS total_paid_contractors,
        SUM(f.total_umbrella_profit)    AS total_profit,
        SUM(f.umbrella_fixed_fee)       AS total_umbrella_fees,
        SUM(f.total_employment_costs)   AS total_employment_costs,
        SUM(f.net_profit)               AS total_net_profit
    FROM fact_timesheets_clean f
    JOIN dim_agency a ON f.agy_id = a.agy_id
    GROUP BY f.agy_id, a.agy_name, f.week_ending
)

SELECT
    agy_id,
    agy_name,
    week_ending,
    active_cntrs,
    total_billed,
    total_paid_contractors,
    total_profit,

    ROUND(total_profit * 100.0 / NULLIF(total_billed + total_umbrella_fees, 0), 2) AS profit_margin_pct,

    ROUND(AVG(total_profit) OVER (
        PARTITION BY agy_id
        ORDER BY JULIANDAY(week_ending)
        RANGE BETWEEN 21 PRECEDING AND CURRENT ROW
    ), 2) AS moving_avg_4wk_profit,

    ROUND(total_employment_costs, 2) AS total_employment_costs,
    ROUND(total_net_profit, 2)       AS total_net_profit,
    ROUND(total_net_profit * 100.0 / NULLIF(total_billed + total_umbrella_fees, 0), 2) AS net_margin_pct,

    ROUND(AVG(total_net_profit) OVER (
        PARTITION BY agy_id
        ORDER BY JULIANDAY(week_ending)
        RANGE BETWEEN 21 PRECEDING AND CURRENT ROW
    ), 2) AS moving_avg_4wk_net_profit
FROM weekly_performance;


-- summary
CREATE VIEW v_executive_kpi_summary AS
WITH clean AS (
    SELECT
        COUNT(DISTINCT cntr_id)        AS total_active_contractors,
        COUNT(timesheet_id)            AS total_clean_timesheets,
        SUM(gross_billed_agency)       AS billed,
        SUM(contractor_gross_pay)      AS paid,
        SUM(total_umbrella_profit)     AS profit,
        SUM(umbrella_fixed_fee)        AS fees,
        SUM(total_employment_costs)    AS oncosts,
        SUM(net_profit)                AS net_profit,
        SUM(CASE WHEN net_profit < 0 THEN 1 ELSE 0 END) AS loss_making_timesheets
    FROM fact_timesheets_clean
),
held AS (
    SELECT
        COUNT(*)                                  AS held_timesheets,
        COALESCE(SUM(t.hrs_worked * t.pay_rate), 0) AS held_pay_value
    FROM stg_timesheets t
    WHERE EXISTS (
        SELECT 1 FROM fact_audit_exceptions e
        WHERE e.is_blocking = 1 AND e.timesheet_id IS t.timesheet_id
    )
)
SELECT
    c.total_active_contractors,
    c.total_clean_timesheets,
    ROUND(c.billed, 2)                                            AS total_gross_billed,
    ROUND(c.paid, 2)                                              AS total_contractor_payouts,
    ROUND(c.profit, 2)                                            AS total_retained_profit,
    ROUND(c.profit * 100.0 / NULLIF(c.billed + c.fees, 0), 2)     AS overall_margin_pct,
    ROUND(c.oncosts, 2)                                           AS total_employment_costs,
    ROUND(c.net_profit, 2)                                        AS total_net_profit,
    ROUND(c.net_profit * 100.0 / NULLIF(c.billed + c.fees, 0), 2) AS net_margin_pct,
    c.loss_making_timesheets,
    h.held_timesheets,
    ROUND(h.held_pay_value, 2)                                    AS held_pay_value
FROM clean c
CROSS JOIN held h;
