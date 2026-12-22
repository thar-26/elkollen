# syntax=docker/dockerfile:1.7
# Backend for the public demo: the HTTP API (public) and the MCP server (internal only)
# in one container, reading a DuckDB warehouse that is built into the image.
# Built and run by Render (render.yaml); runs the same locally:
#   docker build --secret id=entsoe_token,src=entsoe_token.txt -t elkollen-api .
#   docker run --env-file .env -p 10000:10000 elkollen-api

# ---------------------------------------------------------------- 1. demo data
# Fetches public prices, ENTSO-E grid forecasts and invented users, then runs dbt with
# all tests (deploy/build-demo-data.sh). A failed fetch or test fails the build, so Render
# keeps the previous image. The data never leaves the image.
FROM python:3.13-slim AS data

ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1 PIP_DISABLE_PIP_VERSION_CHECK=1
WORKDIR /build
COPY pyproject.toml requirements-lock.txt README.md ./
COPY src ./src
RUN pip install -c requirements-lock.txt ".[dbt]"
COPY dbt ./dbt
COPY deploy/build-demo-data.sh ./deploy/build-demo-data.sh

# The ENTSO-E token is a Render secret file named "entsoe_token": mounted only for this
# step and not saved in any image layer. Without it the forecast uses prices only.
RUN --mount=type=secret,id=entsoe_token,required=false \
    ENTSOE_API_TOKEN="$(cat /run/secrets/entsoe_token 2>/dev/null | tr -d '[:space:]')" \
    DUCKDB_PATH=/build/data/elkollen.duckdb \
    bash deploy/build-demo-data.sh

# ---------------------------------------------------------------- 2. runtime
FROM python:3.13-slim

ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1 PIP_DISABLE_PIP_VERSION_CHECK=1
WORKDIR /app

# Dependencies pinned by requirements-lock.txt; no dbt or dev tools at runtime.
COPY pyproject.toml requirements-lock.txt README.md ./
COPY src ./src
RUN pip install -c requirements-lock.txt ".[api,forecast]"

COPY reports ./reports
COPY deploy/start-backend.sh ./deploy/start-backend.sh
COPY --from=data /build/data/elkollen.duckdb ./data/elkollen.duckdb

RUN useradd --create-home --uid 10001 app && chown -R app /app
USER app

# DuckDB is opened read-only. The MCP server listens on localhost only; only the API is
# reachable from outside.
ENV ELKOLLEN_WAREHOUSE=duckdb \
    DUCKDB_PATH=/app/data/elkollen.duckdb \
    ELKOLLEN_FORECAST_CACHE_SECONDS=86400 \
    ELKOLLEN_MCP_HOST=127.0.0.1 \
    ELKOLLEN_MCP_PORT=8001 \
    ELKOLLEN_MCP_URL=http://127.0.0.1:8001/mcp \
    PORT=10000
EXPOSE 10000

CMD ["bash", "deploy/start-backend.sh"]
