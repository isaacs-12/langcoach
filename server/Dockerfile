# syntax=docker/dockerfile:1
FROM python:3.13-slim AS build
COPY --from=ghcr.io/astral-sh/uv:0.11 /uv /bin/uv
ENV UV_COMPILE_BYTECODE=1 UV_LINK_MODE=copy UV_PYTHON_DOWNLOADS=never
WORKDIR /app
COPY pyproject.toml uv.lock ./
RUN uv sync --frozen --no-dev --extra gcp --no-install-project
COPY src ./src
RUN uv sync --frozen --no-dev --extra gcp --no-editable

FROM python:3.13-slim
RUN useradd --system --uid 10001 --no-create-home app
COPY --from=build /app/.venv /app/.venv
ENV PATH=/app/.venv/bin:$PATH \
    PYTHONUNBUFFERED=1 \
    LANGCOACH_STORE=firestore
USER 10001
EXPOSE 8080
CMD ["sh", "-c", "exec uvicorn langcoach_server.app:create_app --factory --host 0.0.0.0 --port ${PORT:-8080} --no-access-log"]
