---
name: drift-report
description: Generate and view design compliance reports from Drift runs
triggers:
  - drift report
  - show me the drift results
  - what changed
  - design compliance report
---

# Drift Report — Reporting & Dashboard

Generate visual compliance reports from Drift run data.

## Steps

### 1. Find Latest Run
Look for the most recent data in `drift-reports/`.

### 2. Generate Reports
Use `skills/drift-check/scripts/report_generator.py` (it lives in the drift-check skill) to create:
- Markdown summary report
- Interactive HTML report
- Machine-readable JSON data

```bash
python3 skills/drift-check/scripts/report_generator.py --data drift-reports/run-<id>/data.json --output drift-reports
```

### 3. Launch Dashboard (if available)
If `drift-dashboard/` exists:
```bash
cd drift-dashboard && npm run dev
```
Then open http://localhost:3000

Set the `DRIFT_REPORTS_DIR` environment variable to point the dashboard at the project's `drift-reports/` directory (absolute path) so it reads the right run data.

If no dashboard, output the Markdown report directly.

## Report Contents
- **Executive Summary**: Overall score, screens passing/failing, iterations
- **Per-Screen Detail**: Side-by-side screenshots, discrepancy list
- **Fix Audit Trail**: Every code edit with before/after
- **Remaining Issues**: Unfixed discrepancies with manual fix suggestions
- **Trend Data**: Score history across multiple runs
