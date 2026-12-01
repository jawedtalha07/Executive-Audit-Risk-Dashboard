import sqlite3
import subprocess
import sys
from contextlib import closing
from pathlib import Path

import pandas as pd
import streamlit as st
import streamlit.components.v1 as components

BASE_DIR = Path(__file__).resolve().parent
DATA_DIR = BASE_DIR / "data"
DB_PATH = DATA_DIR / "contractorpay.db"

PIPELINE_STEPS = [
    ("Generating raw data...", "01_generate_raw_data.py"),
    ("Processing SQL & Exports...", "02_run_pipeline.py"),
    ("Running Warehouse Checks...", "03_run_tests.py"),
]

st.set_page_config(page_title="Contractor Payroll Dashboard", layout="wide")

st.title("Contractor Payroll & Performance")

# ==========================================
# SIDEBAR: PIPELINE CONTROLS
# ==========================================
st.sidebar.header("Admin Controls")
st.sidebar.write("Rebuild the database from the generator and re-run the warehouse checks.")


def run_step(label, script):
    with st.spinner(label):
        result = subprocess.run(
            [sys.executable, str(BASE_DIR / script)],
            cwd=BASE_DIR, capture_output=True, text=True)
    return result


if st.sidebar.button("Run Full Data Pipeline"):
    failed = None
    for label, script in PIPELINE_STEPS:
        result = run_step(label, script)
        if result.returncode != 0:
            failed = (script, result)
            break

    if failed:
        script, result = failed
        st.sidebar.error(f"{script} failed (exit code {result.returncode}).")
        st.sidebar.code((result.stdout + "\n" + result.stderr).strip()[-3000:])
    else:
        st.sidebar.success("Pipeline complete and all checks passed.")

# ==========================================
# MAIN PAGE: TABS FOR TABLEAU, DB, AND CSVS
# ==========================================
tab_kpi, tab_ops, tab_db, tab_csv = st.tabs([
    "Executive KPI Dashboard",
    "Operational Compliance",
    "Database Overview",
    "CSV Viewer"
])

with tab_kpi:
    st.subheader("Executive KPI & Agency Performance")
    st.caption("Published Tableau Public workbook. It shows the data last uploaded to Tableau, "
               "not the local database.")
    tableau_url_1 = "https://public.tableau.com/views/ExecutiveKPIAgencyPerformanceSummary/ExecutiveKPIAgencyPerformanceSummary?:showVizHome=no&:embed=true"

    components.html(f'''
        <iframe src="{tableau_url_1}"
        width="100%"
        height="900"
        frameborder="0"></iframe>
    ''', height=900)

with tab_ops:
    st.subheader("Operational Compliance & Exceptions")
    st.caption("Published Tableau Public workbook. It shows the data last uploaded to Tableau, "
               "not the local database.")
    tableau_url_2 = "https://public.tableau.com/views/OperationalComplianceExceptions/OperationalComplianceExceptionsSummary?:showVizHome=no&:embed=true"

    components.html(f'''
        <iframe src="{tableau_url_2}"
        width="100%"
        height="900"
        frameborder="0"></iframe>
    ''', height=900)

with tab_db:
    st.subheader("Data Warehouse Overview")

    if DB_PATH.exists():
        try:
            with closing(sqlite3.connect(DB_PATH)) as conn:
                st.write("**Executive KPI Summary**")
                df_kpi = pd.read_sql_query("SELECT * FROM v_executive_kpi_summary", conn)
                st.dataframe(df_kpi, use_container_width=True)

                col1, col2 = st.columns(2)

                with col1:
                    st.write("**Exceptions by Rule**")
                    df_rules = pd.read_sql_query("""
                        SELECT anomaly_code,
                               severity,
                               CASE is_blocking WHEN 1 THEN 'Held' ELSE 'Warning' END AS action,
                               COUNT(*) AS exceptions,
                               COUNT(DISTINCT timesheet_id) AS timesheets
                        FROM fact_audit_exceptions
                        GROUP BY anomaly_code, severity, is_blocking
                        ORDER BY is_blocking DESC, exceptions DESC
                    """, conn)
                    st.dataframe(df_rules, use_container_width=True)

                with col2:
                    st.write("**Audit Exceptions (Flagged Timesheets)**")
                    df_audit = pd.read_sql_query(
                        "SELECT * FROM fact_audit_exceptions ORDER BY is_blocking DESC, exception_id", conn)
                    st.dataframe(df_audit, use_container_width=True)
        except Exception as e:
            st.error(f"Error reading database: {e}")
    else:
        st.info("Database not found. Please click 'Run Full Data Pipeline' in the sidebar.")

with tab_csv:
    st.subheader("Raw & Exported CSV Files")
    if DATA_DIR.exists():
        csv_files = sorted(p.name for p in DATA_DIR.glob("*.csv"))

        if csv_files:
            selected_csv = st.selectbox("Select a CSV file to view:", csv_files)
            if selected_csv:
                df_csv = pd.read_csv(DATA_DIR / selected_csv)
                st.dataframe(df_csv, use_container_width=True)
        else:
            st.info("No CSV files found in the data folder.")
    else:
        st.info("Data folder not found. Please run the pipeline.")
