"""Polyglot persistence: PostgreSQL stays the system of record, and six
specialised stores each hold the shape of the data they are best at.

    objects    MinIO / S3      data lake, PDF reports, model weights
    kv         Redis           live sessions, counters, cached analytics
    columns    Cassandra       repetition time series, joint-angle wide rows
    graph      Neo4j           patients, exercises, joints and mistakes
    documents  MongoDB         a session as one nested document
    vectors    Qdrant          repetitions as vectors, nearest-neighbour search

hub.py copies what PostgreSQL commits to the stores, sync.py copies
everything again, synthetic.py makes demo data at volume, and the PySpark
job in analytics/ turns the lake into gold tables. See docs/big-data.md.
"""
