# Executive-Audit-Risk-Dashboard
ContractorPay Sentinel

A small data-engineering project that generates a fake contractor-payroll dataset, loads it into SQLite, audits it with SQL the way an umbrella company would before running payroll, builds a star schema with true employment costs, and exports clean tables for Tableau dashboards.

The dataset is synthetic. Some rows are deliberately broken ("planted") so the SQL audit has real problems to catch, similar to a real-world timesheet feed.

Pipeline overview
01_generate_raw_data.py  ->  3 raw CSVs (with planted bad rows)
02_run_pipeline.py       ->  loads CSVs into SQLite, runs the SQL files, exports CSVs for Tableau
03_run_tests.py          ->  checks on the finished warehouse (exit code 1 on failure)
app.py                   ->  Streamlit app: runs the pipeline, shows the database and CSVs, embeds the Tableau Public dashboards
Project structure
contractorpay-sentinel/
├── 01_generate_raw_data.py
├── 02_run_pipeline.py
├── 03_run_tests.py
├── app.py
├── sql/
│   ├── 01_schema_setup.sql          staging tables, exceptions log, statutory rates
│   ├── 02_audit_transformations.sql audit rules that hold or warn on timesheets
│   ├── 03_build_star_schema.sql     dimensions + clean fact table with employment costs
│   └── 04_analytical_views.sql      reporting views
└── data/                            created when the scripts run
    ├── dim_contractor_raw.csv
    ├── dim_agency_raw.csv
    ├── raw_timesheets.csv
    ├── contractorpay.db             SQLite database
    ├── fact_timesheets_clean.csv    exported for Tableau
    ├── fact_audit_exceptions.csv    exported for Tableau
    ├── v_agency_performance.csv     exported for Tableau
    ├── v_executive_kpi_summary.csv  exported for Tableau
    ├── dim_agency.csv               exported for Tableau
    └── dim_contractor.csv           exported for Tableau
Requirements
Python 3.10+
numpy and pandas (pip install numpy pandas), streamlit for app.py
SQLite 3.28+ (the sqlite3 module ships with Python)
Tableau (Desktop or Public) for the dashboards
How to run

All paths are built from each script's own folder, so the scripts can be run from anywhere.

bash
python3 01_generate_raw_data.py
python3 02_run_pipeline.py
python3 03_run_tests.py
streamlit run app.py

Expected results:

Generator: Wrote 120 cntrs, 10 agys and 1351 timesheets
Pipeline: staging loads of 120 / 10 / 1351 rows, then six CSV exports
Tests: all seven checks pass, with 1310 clean + 41 held = 1351 staged

The generated data is the same on every run (fixed seed), so Tableau results stay stable.

The data
Table	Rows	Description
Contractors	120	id, name, hourly pay, tax code, status (Active/Suspended), and the one agency that places them
Agencies	10	id, name, payment terms (days), umbrella fixed fee
Timesheets	1,351	18 weeks of timesheets: 75 contractors per week, drawn from the first 100 contractors. Each has hours, pay rate and bill rate

Design choices:

Each contractor belongs to one agency for all weeks, as in real life. The agency is assigned once per contractor, and timesheets look it up.
Bill rate is 20% to 40% above the pay rate.
Hours are roughly normal around 37.5 per week, rounded to half hours and clipped to 15 to 60.
18 weeks is one more than the 17-week Working Time reference period.
Randomness comes from one seeded generator (np.random.default_rng(42)) created in main() and passed into each function.
Planted problems

01_generate_raw_data.py deliberately breaks these rows:

Problem	Where	Expected audit result
Bill rate below pay rate	rows 20 and 85 (TS-00021, TS-00086)	ERR_MARGIN_DEFICIT
Bill rate equal to pay rate	row 210 (TS-00211)	ERR_MARGIN_DEFICIT
Contractor CNT1005 logs 56 hours every week	all their rows	ERR_WTD_BREACH once they have 17 weeks of history
Duplicate timesheet under a new id (TS-DUP999)	copy of row 45	ERR_DUPLICATE_TIMESHEET on both rows
Suspended contractors still submit timesheets	not planted, comes from the status column	ERR_SUSPENDED_CONTRACTOR
SQL layers
01_schema_setup.sql drops and recreates the staging tables (stg_cntrs, stg_agys, stg_timesheets), the fact_audit_exceptions log and ref_statutory_rates. stg_timesheets has no primary key on purpose, so bad and duplicate rows can load. ref_statutory_rates holds the UK 2026/27 figures used by the audit and the cost model; change them there, not in the SQL.

ref_statutory_rates	Value
National Minimum Wage (21+)	£12.71/hr
Employer NI	15% above £96/week
Apprenticeship Levy	0.5% of pay
Employer pension	3% of qualifying earnings between £120 and £967/week
Holiday pay accrual	12.07% of pay
Working Time limit	48 hours average over 17 weeks
Plausible weekly hours	up to 84

02_audit_transformations.sql writes every hit to fact_audit_exceptions. Held rules (is_blocking = 1) keep the timesheet out of fact_timesheets_clean until it is fixed. Warnings (is_blocking = 0) are logged but the timesheet is still processed.

Rule	Action	Catches
ERR_MISSING_DATA	Held	any required field is blank
ERR_INVALID_WEEK_ENDING	Held	week ending is not a valid Sunday date
ERR_INVALID_HOURS	Held	hours at or below 0 or above the plausible maximum
ERR_UNKNOWN_CONTRACTOR	Held	contractor not on the register
ERR_UNKNOWN_AGENCY	Held	agency not on the register
ERR_SUSPENDED_CONTRACTOR	Held	contractor status is not Active
ERR_AGENCY_MISMATCH	Held	timesheet agency differs from the contractor's agency
ERR_PAY_RATE_MISMATCH	Held	timesheet pay rate differs from the contracted rate
ERR_BELOW_NMW	Held	pay rate below National Minimum Wage
ERR_MARGIN_DEFICIT	Held	bill rate at or below pay rate
ERR_DUPLICATE_TIMESHEET	Held	same contractor and week submitted more than once (every copy)
ERR_DUPLICATE_TIMESHEET_ID	Held	same timesheet id used more than once
ERR_WTD_BREACH	Warning	average weekly hours over the last 17 weeks above 48, only once the contractor has 17 weeks of history; weeks with no timesheet are left out of the average

03_build_star_schema.sql copies the staging tables into dim_agency and dim_contractor (with primary keys), then builds fact_timesheets_clean from timesheets with no held exception. It adds gross_billed_agency, contractor_gross_pay, gross_margin and total_umbrella_profit, then the employer costs: holiday_pay_accrual, employer_ni, employer_pension, apprenticeship_levy, total_employment_costs and net_profit. Any clean timesheet that loses money after those costs is logged as WARN_NET_MARGIN_LOSS.
04_analytical_views.sql creates:
v_agency_performance: weekly billed, paid, profit, employment costs and net profit per agency, gross and net margin %, and 4-week moving averages of profit and net profit (by date, so missed weeks don't stretch the window)
v_executive_kpi_summary: one-row dashboard summary, including net profit, net margin %, loss-making timesheets, and the number and pay value of held timesheets
Tests

03_run_tests.py checks that:

No zero or negative margins reach fact_timesheets_clean.
Every staged timesheet is either clean or held, and no held timesheet is in the clean table.
Every copy of a duplicate timesheet is flagged and held.
All three planted margin deficits are caught.
No suspended or inactive contractor is in fact_timesheets_clean.
At least one Working Time breach is found, and none before a full 17-week history.
Net profit equals profit minus employment costs on every row.

It prints [FAILED] for each failed check and exits with code 1, which app.py uses to report failures.
Tableau

Connect Tableau to the exported CSVs in data/:

fact_timesheets_clean.csv
fact_audit_exceptions.csv
v_agency_performance.csv
v_executive_kpi_summary.csv

After re-running the pipeline, refresh the data source (Data menu > your source > Refresh). The embedded dashboards in app.py are published on Tableau Public, so they only change after the workbooks are republished with the new CSVs.

Lessons learned and bugs fixed
Invisible whitespace broke a join. A trailing space in generated agency ids ("AGY102 " vs "AGY102") meant timesheets matched no agency. fact_timesheets_clean came out empty while the pipeline still "succeeded". The row reconciliation test caught it.
Renaming a column means renaming it everywhere. A column name is shared by the CSV headers, staging tables, audit SQL, fact table, views and Tableau. Partial renames caused no column named ... errors until every file matched.
Working directory matters. Running from sql/ made the scripts look for sql/sql/... and write data to a stray folder. All paths now come from Path(__file__).parent.
Gross margin is not profit. Once holiday pay, employer NI, pension and the Apprenticeship Levy are counted, the net margin is about 1% and 569 of 1310 clean timesheets lose money. Bill rates below roughly 30% over pay rate do not cover employment costs.
Known limitations and next steps
payment_terms_date holds a number of days, not a date, so payment_terms_days would be a clearer name.
Holiday pay is treated as an extra cost on top of the pay rate. If pay rates already include rolled-up holiday pay, set holiday_accrual_rate to 0.
Employer NI and pension thresholds are applied per timesheet, which matches a weekly pay period with one timesheet per contractor per week.
Working Time opt-outs are not recorded, so every breach is logged as a warning.
Planted rows are chosen by row number. Choosing them by condition, or writing a log of what was planted, would make audit results easier to verify.
