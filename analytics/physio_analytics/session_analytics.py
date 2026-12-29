"""The batch analytics job: the data lake's raw sessions -> gold tables.

    spark-submit physio_analytics/session_analytics.py \\
        --lake s3a://physioai-lake --redis redis://redis:6379/0

Reads every ended session the API wrote to the lake's raw layer
(``bronze/sessions/day=YYYY-MM-DD/<id>.json``, one JSON document each) and
writes four Parquet tables to ``gold/``:

- patient_exercise_daily: per patient, exercise and day: sessions,
  repetitions, tiers, mean score and pain, minutes exercised.
- check_failure_rates: per exercise and check, over every repetition that
  measured it: how often it reached INFO, AMBER and RED (Spark SQL).
- session_scores_rolling: every scored session with its number in the
  patient's history of that exercise and a five-session moving average
  (window functions).
- patient_summary: per patient: adherence and score over the last 30 days
  against the 30 before, the score's trend per week (least squares),
  RED repetitions and the check they most often get wrong.

With --redis, each patient's summary is also written to Redis
(``analytics:patient:<id>``), where the API serves it to the patient's
physiotherapist without running anything.

The lake can be any path Spark reads: s3a:// for MinIO, or a local folder.
"""

import argparse
import os
from datetime import UTC, date, datetime

from pyspark.sql import DataFrame, SparkSession, Window
from pyspark.sql import functions as F
from pyspark.sql.types import (
    ArrayType,
    BooleanType,
    DoubleType,
    IntegerType,
    LongType,
    MapType,
    StringType,
    StructField,
    StructType,
)

BRONZE = "bronze/sessions"
GOLD = "gold"
TIERS = ("ok", "info", "amber", "red")

# The documents' shape (app/bigdata/payloads.py, SessionRecord.to_document),
# given rather than inferred: a field missing from every file read is still
# a column, and a value of the wrong type is null instead of a failed job.
REPETITION = StructType(
    [
        StructField("repetition_id", StringType()),
        StructField("set", IntegerType()),
        StructField("rep", IntegerType()),
        StructField("started_ms", LongType()),
        StructField("ended_ms", LongType()),
        StructField("duration_ms", LongType()),
        StructField("tier", StringType()),
        StructField("measures", MapType(StringType(), DoubleType())),
        StructField(
            "feedback",
            ArrayType(StructType([StructField("check", StringType()), StructField("tier", StringType())])),
        ),
        StructField("correct_probability", DoubleType()),
        StructField("model_version", StringType()),
        StructField("reference_distance", DoubleType()),
        StructField("created_at", StringType()),
        StructField("has_series", BooleanType()),
    ]
)
SESSION = StructType(
    [
        StructField("_id", StringType()),
        StructField("patient_id", StringType()),
        StructField("physiotherapist_id", StringType()),
        StructField(
            "exercise",
            StructType(
                [
                    StructField("slug", StringType()),
                    StructField("name", StringType()),
                    StructField("body_area", StringType()),
                    StructField("target_joints", ArrayType(StringType())),
                ]
            ),
        ),
        StructField("status", StringType()),
        StructField("started_at", StringType()),
        StructField("ended_at", StringType()),
        StructField("seconds", LongType()),
        StructField(
            "prescription",
            StructType(
                [
                    StructField("sets", IntegerType()),
                    StructField("reps", IntegerType()),
                    StructField("difficulty", StringType()),
                ]
            ),
        ),
        StructField(
            "totals",
            StructType(
                [StructField("repetitions", IntegerType())] + [StructField(t, IntegerType()) for t in TIERS]
            ),
        ),
        StructField("form_score", IntegerType()),
        StructField("scored_repetitions", IntegerType()),
        StructField("scoring_version", StringType()),
        StructField("flag_reasons", ArrayType(StringType())),
        StructField(
            "pain", StructType([StructField("before", IntegerType()), StructField("after", IntegerType())])
        ),
        StructField("repetitions", ArrayType(REPETITION)),
    ]
)


def spark_session(app: str = "physioai-session-analytics") -> SparkSession:
    builder = SparkSession.builder.appName(app).config("spark.sql.session.timeZone", "UTC")
    endpoint = os.environ.get("S3_ENDPOINT_URL")
    if endpoint:
        # MinIO through Hadoop's S3A connector.
        builder = (
            builder.config("spark.hadoop.fs.s3a.endpoint", endpoint)
            .config("spark.hadoop.fs.s3a.access.key", os.environ.get("S3_ACCESS_KEY", ""))
            .config("spark.hadoop.fs.s3a.secret.key", os.environ.get("S3_SECRET_KEY", ""))
            .config("spark.hadoop.fs.s3a.path.style.access", "true")
            .config("spark.hadoop.fs.s3a.connection.ssl.enabled", str(endpoint.startswith("https")).lower())
            .config("spark.hadoop.fs.s3a.impl", "org.apache.hadoop.fs.s3a.S3AFileSystem")
        )
    return builder.getOrCreate()


# --- Reading -------------------------------------------------------------------


def read_sessions(spark: SparkSession, lake: str) -> DataFrame:
    """One row per session, flattened, with real timestamps."""
    raw = spark.read.schema(SESSION).json(f"{lake.rstrip('/')}/{BRONZE}")
    # The day=... folder is discovered as a column too; the day is taken from
    # the session itself instead.
    if "day" in raw.columns:
        raw = raw.drop("day")
    return raw.select(
        F.col("_id").alias("session_id"),
        "patient_id",
        "physiotherapist_id",
        F.col("exercise.slug").alias("exercise_slug"),
        F.col("exercise.name").alias("exercise_name"),
        "status",
        F.to_timestamp("started_at").alias("started_at"),
        F.to_timestamp("ended_at").alias("ended_at"),
        F.to_date(F.to_timestamp("started_at")).alias("day"),
        "seconds",
        "form_score",
        *[F.coalesce(F.col(f"totals.{t}"), F.lit(0)).alias(t) for t in ("repetitions", *TIERS)],
        F.col("pain.before").alias("pain_before"),
        F.col("pain.after").alias("pain_after"),
        # The repetitions themselves; "repetitions" is already their count.
        F.col("repetitions").alias("repetition_list"),
    ).dropDuplicates(["session_id"])


def explode_repetitions(sessions: DataFrame) -> DataFrame:
    """One row per repetition, with its session's patient and exercise."""
    return sessions.select(
        "session_id",
        "patient_id",
        "exercise_slug",
        "day",
        "started_at",
        F.explode("repetition_list").alias("r"),
    ).select(
        "session_id",
        "patient_id",
        "exercise_slug",
        "day",
        "started_at",
        F.col("r.repetition_id").alias("repetition_id"),
        F.col("r.tier").alias("tier"),
        F.col("r.duration_ms").alias("duration_ms"),
        F.col("r.measures").alias("measures"),
        F.col("r.feedback").alias("feedback"),
    )


# --- Gold tables ---------------------------------------------------------------


def patient_exercise_daily(sessions: DataFrame) -> DataFrame:
    return (
        sessions.groupBy("patient_id", "exercise_slug", "day")
        .agg(
            F.count("*").alias("sessions"),
            F.sum("repetitions").alias("repetitions"),
            *[F.sum(t).alias(t) for t in TIERS],
            F.round(F.avg("form_score"), 1).alias("avg_form_score"),
            F.round(F.avg("pain_before"), 1).alias("avg_pain_before"),
            F.round(F.avg("pain_after"), 1).alias("avg_pain_after"),
            F.round(F.sum("seconds") / 60.0, 1).alias("minutes"),
        )
        .orderBy("patient_id", "exercise_slug", "day")
    )


def check_failure_rates(spark: SparkSession, repetitions: DataFrame) -> DataFrame:
    """Every (exercise, check) measured, with how often it went wrong. Done
    in Spark SQL over two temporary views."""
    repetitions.select(
        "exercise_slug", F.explode("measures").alias("check_key", "value")
    ).createOrReplaceTempView("measured")
    repetitions.select("exercise_slug", F.explode("feedback").alias("f")).select(
        "exercise_slug", F.col("f.check").alias("check_key"), F.col("f.tier").alias("tier")
    ).createOrReplaceTempView("flagged")
    return spark.sql(
        """
        WITH measured_counts AS (
            SELECT exercise_slug, check_key, COUNT(*) AS measured, ROUND(AVG(value), 2) AS mean_value
            FROM measured WHERE value IS NOT NULL
            GROUP BY exercise_slug, check_key
        ),
        flagged_counts AS (
            SELECT exercise_slug, check_key,
                   SUM(CASE WHEN tier = 'info' THEN 1 ELSE 0 END) AS info,
                   SUM(CASE WHEN tier = 'amber' THEN 1 ELSE 0 END) AS amber,
                   SUM(CASE WHEN tier = 'red' THEN 1 ELSE 0 END) AS red
            FROM flagged GROUP BY exercise_slug, check_key
        )
        SELECT m.exercise_slug, m.check_key, m.measured, m.mean_value,
               COALESCE(f.info, 0) AS info, COALESCE(f.amber, 0) AS amber, COALESCE(f.red, 0) AS red,
               ROUND((COALESCE(f.amber, 0) + COALESCE(f.red, 0)) / m.measured, 4) AS failure_rate
        FROM measured_counts m
        LEFT JOIN flagged_counts f ON m.exercise_slug = f.exercise_slug AND m.check_key = f.check_key
        ORDER BY failure_rate DESC, m.exercise_slug, m.check_key
        """
    )


def session_scores_rolling(sessions: DataFrame) -> DataFrame:
    history = Window.partitionBy("patient_id", "exercise_slug").orderBy("started_at")
    return (
        sessions.where(F.col("form_score").isNotNull())
        .select("patient_id", "exercise_slug", "session_id", "started_at", "form_score")
        .withColumn("session_number", F.row_number().over(history))
        .withColumn("rolling_avg_5", F.round(F.avg("form_score").over(history.rowsBetween(-4, 0)), 1))
        .withColumn("change_from_previous", F.col("form_score") - F.lag("form_score").over(history))
    )


def patient_summary(sessions: DataFrame, repetitions: DataFrame, as_of: date) -> DataFrame:
    as_of_col = F.lit(as_of.isoformat()).cast("date")
    age = F.datediff(as_of_col, F.col("day"))
    recent, previous = (age >= 0) & (age < 30), (age >= 30) & (age < 60)
    # x: days since the first session, for the least-squares slope of score on time.
    x = F.datediff(F.col("day"), F.lit("2000-01-01").cast("date")).cast("double")
    totals = sessions.groupBy("patient_id").agg(
        F.first("physiotherapist_id", ignorenulls=True).alias("physiotherapist_id"),
        F.count("*").alias("sessions_total"),
        F.sum(F.when(recent, 1).otherwise(0)).alias("sessions_30d"),
        F.countDistinct(F.when(recent, F.col("day"))).alias("active_days_30d"),
        F.round(F.avg(F.when(recent, F.col("form_score"))), 1).alias("avg_score_30d"),
        F.round(F.avg(F.when(previous, F.col("form_score"))), 1).alias("avg_score_prev_30d"),
        F.sum(F.when(recent, F.col("red")).otherwise(0)).alias("red_repetitions_30d"),
        # Slope = cov(x, y) / var(x), per day, times 7: points per week.
        F.round(
            F.when(
                F.var_pop(F.when(F.col("form_score").isNotNull(), x)) > 0,
                F.covar_pop(F.when(F.col("form_score").isNotNull(), x), F.col("form_score").cast("double"))
                / F.var_pop(F.when(F.col("form_score").isNotNull(), x))
                * 7,
            ),
            2,
        ).alias("score_trend_per_week"),
        F.max("started_at").alias("last_session_at"),
    )
    totals = totals.withColumn("adherence_30d", F.round(F.col("active_days_30d") / 30.0, 3)).withColumn(
        "score_change", F.round(F.col("avg_score_30d") - F.col("avg_score_prev_30d"), 1)
    )

    mistakes = (
        repetitions.select("patient_id", F.explode("feedback").alias("f"))
        .where(F.col("f.tier").isin("amber", "red"))
        .groupBy("patient_id", F.col("f.check").alias("check_key"))
        .agg(F.count("*").alias("repetitions"))
    )
    worst_first = Window.partitionBy("patient_id").orderBy(F.desc("repetitions"), "check_key")
    weakest = (
        mistakes.withColumn("rank", F.row_number().over(worst_first))
        .where(F.col("rank") == 1)
        .select("patient_id", F.struct("check_key", "repetitions").alias("weakest_check"))
    )

    per_exercise = (
        sessions.groupBy("patient_id", "exercise_slug")
        .agg(
            F.count("*").alias("sessions"),
            F.round(F.avg("form_score"), 1).alias("avg_score"),
            F.max("started_at").alias("last_session_at"),
        )
        .groupBy("patient_id")
        .agg(
            F.sort_array(
                F.collect_list(F.struct("exercise_slug", "sessions", "avg_score", "last_session_at"))
            ).alias("exercises")
        )
    )
    return (
        totals.join(weakest, "patient_id", "left")
        .join(per_exercise, "patient_id", "left")
        .withColumn("as_of", as_of_col)
        .orderBy("patient_id")
    )


# --- Writing -------------------------------------------------------------------


def write_gold(tables: dict[str, DataFrame], lake: str) -> None:
    for name, table in tables.items():
        writer = table.write.mode("overwrite")
        if name == "patient_exercise_daily":
            writer = writer.partitionBy("exercise_slug")
        writer.parquet(f"{lake.rstrip('/')}/{GOLD}/{name}")


def push_to_redis(summary: DataFrame, redis_url: str, *, seconds: int = 7 * 24 * 3600) -> int:
    """Each patient's summary as JSON under analytics:patient:<id>, written
    from the executors, a partition at a time."""
    payload = summary.select(
        "patient_id",
        F.to_json(
            F.struct(
                *[c for c in summary.columns if c != "patient_id"],
                F.col("patient_id"),
                F.lit("pyspark").alias("computed_by"),
                F.lit(datetime.now(UTC).isoformat()).alias("computed_at"),
            )
        ).alias("json"),
    )

    def write_partition(rows) -> None:
        import redis

        client = redis.Redis.from_url(redis_url)
        pipe = client.pipeline()
        for row in rows:
            pipe.set(f"analytics:patient:{row['patient_id']}", row["json"], ex=seconds)
        pipe.execute()

    payload.foreachPartition(write_partition)
    return payload.count()


def run(spark: SparkSession, lake: str, *, as_of: date, redis_url: str | None = None) -> dict[str, DataFrame]:
    sessions = read_sessions(spark, lake).cache()
    repetitions = explode_repetitions(sessions).cache()
    tables = {
        "patient_exercise_daily": patient_exercise_daily(sessions),
        "check_failure_rates": check_failure_rates(spark, repetitions),
        "session_scores_rolling": session_scores_rolling(sessions),
        "patient_summary": patient_summary(sessions, repetitions, as_of),
    }
    write_gold(tables, lake)
    if redis_url:
        push_to_redis(tables["patient_summary"], redis_url)
    return tables


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(description="The PhysioAI lake: raw sessions -> gold tables.")
    parser.add_argument("--lake", default=os.environ.get("LAKE", "s3a://physioai-lake"))
    parser.add_argument("--redis", default=os.environ.get("REDIS_URL"))
    parser.add_argument("--as-of", type=date.fromisoformat, default=datetime.now(UTC).date())
    args = parser.parse_args(argv)
    spark = spark_session()
    tables = run(spark, args.lake, as_of=args.as_of, redis_url=args.redis)
    for name in tables:
        rows = spark.read.parquet(f"{args.lake.rstrip('/')}/{GOLD}/{name}").count()
        print(f"{name:<26} {rows:>8} rows")
    spark.stop()


if __name__ == "__main__":
    main()
