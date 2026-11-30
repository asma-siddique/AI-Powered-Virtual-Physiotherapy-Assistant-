# PhysioAI analytics (PySpark)

A batch job that reads the data lake's raw sessions and writes gold tables.
The API writes one JSON document per ended session to MinIO (see
[docs/big-data.md](../docs/big-data.md)). This job reads them all with Spark
and writes four Parquet tables to `gold/`. With `--redis`, it also stores
each patient's summary in Redis, and the API serves it at
`GET /api/v1/physio/patients/{id}/insights/analytics`.

| Gold table | Spark technique |
|---|---|
| `patient_exercise_daily` | `groupBy().agg()`, written partitioned by exercise |
| `check_failure_rates` | Spark SQL (CTEs, a `LEFT JOIN`, `CASE`) over temporary views of exploded maps and arrays |
| `session_scores_rolling` | Window functions: `row_number`, a five-session moving average (`rowsBetween(-4, 0)`), `lag` |
| `patient_summary` | Conditional aggregation over the last 30 days against the 30 before, a least-squares slope (`covar_pop / var_pop`), the worst check ranked with a window, a `collect_list` of structs |

## Run it against the lake (Docker)

From the repository root, with the stores up and data synced:

```bash
docker compose -f docker-compose.bigdata.yml --profile jobs run --rm spark-analytics
```

The image is `apache/spark:3.5.3-python3` plus Hadoop's S3A connector. You
can open the gold tables in the MinIO console (http://localhost:9001, bucket
`physioai-lake`, folder `gold/`).

## Run it locally

You need Java 8, 11 or 17. On Windows, Spark also needs Hadoop's
`winutils.exe` to write files, so use Docker or WSL there.

```bash
cd analytics
python -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
pytest                                                    # local Spark, a tiny lake in a temp folder
python -m physio_analytics.session_analytics --lake /path/to/lake --as-of 2026-11-29
```
