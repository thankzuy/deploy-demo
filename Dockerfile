# syntax=docker/dockerfile:1

# ---- Stage 1: install dependencies into a virtual environment ----
FROM python:3.13-slim AS build
RUN python -m venv /venv
ENV PATH="/venv/bin:$PATH"
COPY app/requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir -r /tmp/requirements.txt

# ---- Stage 2: the image that runs in production ----
# Starts from a clean base, so pip and build leftovers don't ship.
FROM python:3.13-slim
ENV PATH="/venv/bin:$PATH" \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

# Run as an unprivileged user, never as root.
RUN useradd --system --uid 10001 --no-create-home app
WORKDIR /srv
COPY --from=build /venv /venv
COPY app/ ./app/

# CI sets this to the commit (e.g. sha-1a2b3c4); /health reports it.
# It changes on every build, so it comes last to keep the layers above cached.
ARG APP_VERSION=dev
ENV APP_VERSION=$APP_VERSION

USER app
EXPOSE 8000
# Docker marks the container unhealthy if /health stops answering.
HEALTHCHECK --interval=10s --timeout=3s --start-period=10s --retries=3 \
    CMD ["python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=2)"]
CMD ["uvicorn", "app.main:create_app", "--factory", "--host", "0.0.0.0", "--port", "8000"]
