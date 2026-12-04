FROM lbjlaq/antigravity-manager:v5.0.4

RUN apt-get update \
    && apt-get install -y --no-install-recommends postgresql-client \
    && rm -rf /var/lib/apt/lists/*

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

ENV ABV_DATA_DIR=/data \
    ABV_BIND_LOCAL_ONLY=0 \
    RUST_LOG=warn \
    PORT=8045

EXPOSE 8045
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/entrypoint.sh"]