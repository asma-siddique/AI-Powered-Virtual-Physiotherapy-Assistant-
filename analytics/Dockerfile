# The PySpark job, with Hadoop's S3A connector so Spark reads and writes the
# MinIO data lake. Run through docker-compose.bigdata.yml (the "jobs" profile).
FROM apache/spark:3.5.3-python3

USER root
# Spark 3.5.3 is built on Hadoop 3.3.4: these are the S3A jars made for it.
ADD https://repo1.maven.org/maven2/org/apache/hadoop/hadoop-aws/3.3.4/hadoop-aws-3.3.4.jar /opt/spark/jars/
ADD https://repo1.maven.org/maven2/com/amazonaws/aws-java-sdk-bundle/1.12.262/aws-java-sdk-bundle-1.12.262.jar /opt/spark/jars/
RUN chmod 644 /opt/spark/jars/hadoop-aws-3.3.4.jar /opt/spark/jars/aws-java-sdk-bundle-1.12.262.jar \
    && pip install --no-cache-dir "redis>=5.0"

WORKDIR /opt/physioai
COPY physio_analytics ./physio_analytics
ENV PYTHONPATH=/opt/physioai
USER spark

ENTRYPOINT ["/opt/spark/bin/spark-submit", "--master", "local[*]", "--driver-memory", "1g", \
            "/opt/physioai/physio_analytics/session_analytics.py"]
