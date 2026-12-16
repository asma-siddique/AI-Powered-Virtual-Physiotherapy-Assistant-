# Big data in PhysioAI

PhysioAI uses **polyglot persistence**. PostgreSQL stays the system of record:
every rule (who may see what, the safety pause, scoring) is decided and
committed there first. The result is then copied to six specialised stores,
each holding the data in the shape it is best at. A PySpark job turns the
data lake into analytics.

```mermaid
flowchart LR
    App[Flutter app] -->|REST| API[FastAPI]
    API -->|commit first| PG[(PostgreSQL<br/>system of record)]
    API -->|after commit, background worker| HUB{{app/bigdata/hub.py}}
    HUB --> S3[(MinIO<br/>object store)]
    HUB --> R[(Redis<br/>key-value)]
    HUB --> C[(Cassandra<br/>column families)]
    HUB --> N[(Neo4j<br/>graph)]
    HUB --> M[(MongoDB<br/>documents)]
    HUB --> Q[(Qdrant<br/>vectors)]
    S3 -->|bronze JSON| SPARK[[PySpark job<br/>analytics/]]
    SPARK -->|gold Parquet| S3
    SPARK -->|patient summaries| R
    API -->|/insights endpoints| R & C & N & M & Q & S3
```

| Concept | Store | What PhysioAI keeps there | Why this store |
|---|---|---|---|
| Object store | **MinIO** (S3 API) | The data lake (`bronze/` raw session JSON, `gold/` Parquet), every exported PDF report, every model's weights file | Large, write-once files addressed by key; cheap, unlimited; what Spark reads and writes |
| Key-value store | **Redis** | Live sessions (hash), each physio's live list (sorted set), daily counters (hash), daily active patients (HyperLogLog), cached Spark results (string) | Sub-millisecond reads of hot, short-lived data by key; TTLs expire it by itself |
| Column families | **Apache Cassandra** | Every repetition (partition per patient + exercise), sessions per month (bucketed partitions), joint angles of each repetition (wide rows) | Time series that grow without end, written constantly, always read by the same keys |
| Graph | **Neo4j** | Physiotherapists, patients, exercises, joints and checks, and how they connect | Recommendations are multi-hop paths (patient → mistake ← peer → exercise) |
| Document store | **MongoDB** | One document per session with its repetitions nested; the exercise library | The session as the app reads it, in one read; aggregation over nested arrays |
| Vector DB | **Qdrant** | Each repetition as a 7-d vector (its checks) and a 544-d vector (its whole movement) | Nearest-neighbour search: "which repetitions moved like this one?" |
| Batch processing | **PySpark** | Reads the lake, writes four gold tables, pushes summaries to Redis | Distributed DataFrames, Spark SQL and window functions over all history |

## How the data moves

`app/bigdata/hub.py` runs after PostgreSQL commits:

| Event | Stores written |
|---|---|
| Session started | Redis: live session, physio's live list, `sessions_started`, HyperLogLog of patients |
| Repetition stored | Redis: live counts and status (`paused` after a RED) |
| Session ended (or abandoned) | MinIO lake, MongoDB, Cassandra, Qdrant, Neo4j, then Redis (live view cleared, counters) |
| Model registered | MinIO: `physioai-models/<version>/<sha256>.npz` |
| Report exported | MinIO: `physioai-reports/<patient>/<time>.pdf` |

The payload is read from PostgreSQL in the request's own thread
(`app/bigdata/payloads.py`). The writes run in one background worker, so a
store that is slow or down **never slows or fails a patient's request**. A
store that failed is left alone for `BIGDATA_RETRY_AFTER_SECONDS`, and its
error shows on the status page. Every write is an idempotent upsert keyed by
an id from PostgreSQL, so `python -m app.bigdata.sync` can copy everything
again at any time.

## The data models

**Cassandra** (`app/bigdata/columns.py`). Each table is designed for one query:

```sql
-- "How has this patient done at this exercise lately?" One partition, newest first.
PRIMARY KEY ((patient_id, exercise_slug), session_started_at, session_id, set_number, rep_number)
  WITH CLUSTERING ORDER BY (session_started_at DESC, ...)
-- "What did this patient do this month?" A bucket per month keeps partitions bounded.
PRIMARY KEY ((patient_id, month), started_at, session_id)
-- "Show me the movement of this repetition." A wide row: a cell per (channel, step).
PRIMARY KEY ((repetition_id), channel, step)
```

**Neo4j** (`app/bigdata/graph.py`):

```
(:Physiotherapist)-[:TREATS]->(:Patient)
(:Patient)-[:PRESCRIBED {sets, reps}]->(:Exercise)
(:Patient)-[:PERFORMED {sessions, avg_score, best_score}]->(:Exercise)
(:Patient)-[:STRUGGLES_WITH {repetitions, red}]->(:Check)
(:Exercise)-[:TARGETS]->(:Joint)       (:Exercise)-[:CHECKS]->(:Check)
```

There are two kinds of recommendation. The collaborative one finds exercises
that peers who struggle with the same checks averaged 70+ at. The
content-based one finds exercises that practise the checks the patient gets
wrong. A patient node holds only an id; names stay in PostgreSQL.

**MongoDB** (`app/bigdata/documents.py`): `sessions` holds
`{_id, patient_id, exercise{…}, prescription{…}, totals{…}, pain{…}, repetitions:[{tier, measures, feedback:[…]}]}`.
The breakdown endpoint uses `$match → $unwind → $unwind → $group` pipelines.

**Qdrant** (`app/bigdata/vectors.py`): the collection `repetitions` has two
named vectors, `measures` and `shape`, both Euclidean. A search is always
filtered to one exercise. Neighbours from other patients are reported as
"another patient", never by id.

## Running it

You need Docker Desktop (Windows: WSL 2 backend, about 4 GB of free memory).

```bash
# 1. Start the six stores (Cassandra takes about a minute).
docker compose -f docker-compose.bigdata.yml up -d --wait

# 2. Switch the stores on in backend/.env:
#    BIGDATA_ENABLED=true

# 3. Make demo data at volume, then copy everything to the stores.
cd backend
python -m app.bigdata.synthetic --patients 40 --days 90
python -m app.bigdata.sync

# 4. Run the PySpark job against the lake (gold tables + Redis summaries).
cd ..
docker compose -f docker-compose.bigdata.yml --profile jobs run --rm spark-analytics

# 5. Start the API and try the endpoints at http://localhost:8000/docs
cd backend && uvicorn app.main:app --reload
```

Each store has a web view for a demo:

| Store | Where | Sign in |
|---|---|---|
| MinIO console | http://localhost:9001 | `physioai` / `physioai-minio-secret` |
| Neo4j browser | http://localhost:7474 | `neo4j` / `physioai-graph`; try `MATCH p=(:Patient)-[:STRUGGLES_WITH]->(:Check)<-[:CHECKS]-(:Exercise) RETURN p LIMIT 50` |
| Qdrant dashboard | http://localhost:6333/dashboard | none |
| MongoDB | `mongosh` or MongoDB Compass at `mongodb://localhost:27017` | none |
| Cassandra | `docker compose -f docker-compose.bigdata.yml exec cassandra cqlsh` | none; `USE physioai; SELECT * FROM sessions_by_patient_month LIMIT 10;` |
| Redis | `docker compose -f docker-compose.bigdata.yml exec redis redis-cli` | none; `KEYS live:*`, `PFCOUNT hll:patients:<today>` |

## The endpoints

Sign in as the demo physiotherapist (or an admin for the status page). A
physiotherapist only ever gets answers about their own patients; for anyone
else's patient, session or repetition the answer is 404.

| Endpoint | Store |
|---|---|
| `GET /api/v1/admin/bigdata/status` | All six: up or down, what each holds, last error, today's counters |
| `GET /api/v1/physio/live-sessions` | Redis |
| `GET /api/v1/physio/patients/{id}/insights/analytics` | Redis (written by PySpark) |
| `GET /api/v1/physio/patients/{id}/insights/trend?exercise=squats` | Cassandra |
| `GET /api/v1/physio/patients/{id}/insights/month?month=2026-11` | Cassandra |
| `GET /api/v1/physio/repetitions/{id}/angles` | Cassandra (wide row) |
| `GET /api/v1/physio/sessions/{id}/document` | MongoDB |
| `GET /api/v1/physio/patients/{id}/insights/breakdown?days=90` | MongoDB (aggregation) |
| `GET /api/v1/physio/patients/{id}/insights/recommendations` | Neo4j |
| `GET /api/v1/physio/insights/caseload` | Neo4j |
| `GET /api/v1/physio/repetitions/{id}/similar` | Qdrant |
| `GET /api/v1/physio/patients/{id}/reports/archive` | MinIO (five-minute download links) |

In the app, a physiotherapist sees the analytics, breakdown, recommendations
and report archive on a patient's page (Patients > a name > **Insights**),
and an admin sees the status under **Data Stores**. With the stores switched
off, both say so and the rest of the app is unaffected.

## The PySpark job

See [analytics/README.md](../analytics/README.md). It reads
`s3a://physioai-lake/bronze/sessions/` and writes these Parquet tables to
`gold/`:

- `patient_exercise_daily`: a groupBy/agg, partitioned by exercise.
- `check_failure_rates`: Spark SQL with CTEs over temporary views.
- `session_scores_rolling`: window functions (`row_number`, a 5-session moving average, `lag`).
- `patient_summary`: 30-day adherence and score against the previous 30 days, the score's least-squares trend per week (`covar_pop / var_pop`), and the worst check (ranked with a window).

It then writes each summary to Redis from the executors (`foreachPartition`).

## Tests

| Suite | Runs | What it proves |
|---|---|---|
| `backend/tests/test_bigdata.py` | Always (in-memory S3, Redis, MongoDB and Qdrant; stand-ins for Cassandra and Neo4j) | What each event sends where, every endpoint, access control, a store being down, sync and synthetic data |
| `backend/tests/test_bigdata_integration.py` | `BIGDATA_INTEGRATION=1` with the compose stack up; CI job "Big-data stores" | The real CQL, Cypher, aggregation pipelines, S3 calls and vector search |
| `analytics/tests/` | With Java; CI job "PySpark analytics" | Every gold table on a small lake in local Spark |
