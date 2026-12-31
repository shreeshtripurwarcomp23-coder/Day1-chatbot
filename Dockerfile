# Hardened image for the ShopEase Assistant (Phase 2).
#
#   docker build --build-arg GIT_SHA=$(git rev-parse HEAD) -t shopease-assistant:local .
#
# - multi-stage: build tools and pip stay in the builder stage
# - slim base pinned by digest (same bytes on every build)
# - dependencies pinned with hashes (requirements.lock), installed BEFORE the
#   code is copied, so a code change reuses the cached dependency layer
# - runs as a fixed non-root user (uid 10001), app files owned by root (read-only)
# - no secrets: GROQ_API_KEY and GROQ_MODEL are passed at run time only
# - HEALTHCHECK calls Streamlit's /_stcore/health endpoint
#
# Base image: python:3.12-slim-trixie pinned by its multi-arch index digest
# (same digest in both stages). Dependabot (.github/dependabot.yml) proposes digest updates as pull requests.

# ---------- Stage 1: install dependencies into a virtual environment ----------
FROM python:3.12-slim-trixie@sha256:df5f432ededef71dda688441d1e57f631b2427541ac6cce5cf65da41745d3f76 AS builder

ENV PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PYTHONDONTWRITEBYTECODE=1

RUN python -m venv /opt/venv
ENV PATH="/opt/venv/bin:${PATH}"

# Only the lock file is copied here: this layer is rebuilt only when
# dependencies change, never when app.py or llm_client.py change.
COPY requirements.lock /tmp/requirements.lock
RUN pip install --no-cache-dir --require-hashes --no-deps -r /tmp/requirements.lock \
 && pip uninstall -y pip

# ---------- Stage 2: minimal runtime ----------
FROM python:3.12-slim-trixie@sha256:df5f432ededef71dda688441d1e57f631b2427541ac6cce5cf65da41745d3f76 AS runtime

# HOME=/tmp: Streamlit writes a small config folder in $HOME. /tmp is the only
# writable path when the container runs with --read-only (mounted as tmpfs).
ENV PATH="/opt/venv/bin:${PATH}" \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    HOME=/tmp \
    STREAMLIT_SERVER_HEADLESS=true \
    STREAMLIT_SERVER_ADDRESS=0.0.0.0 \
    STREAMLIT_SERVER_PORT=8501 \
    STREAMLIT_SERVER_FILE_WATCHER_TYPE=none \
    STREAMLIT_BROWSER_GATHER_USAGE_STATS=false

# Non-root user with no login shell and no home directory.
# The system pip of the base image is removed: nothing installs at run time.
RUN groupadd --system --gid 10001 app \
 && useradd --system --uid 10001 --gid app --no-create-home \
            --home-dir /nonexistent --shell /usr/sbin/nologin app \
 && python -m pip uninstall -y pip \
 && rm -rf /root/.cache

WORKDIR /app
COPY --from=builder /opt/venv /opt/venv
COPY app.py llm_client.py ./

USER 10001:10001

EXPOSE 8501

HEALTHCHECK --interval=30s --timeout=5s --start-period=40s --retries=3 \
  CMD ["python", "-c", "import sys, urllib.request; r = urllib.request.urlopen('http://127.0.0.1:8501/_stcore/health', timeout=4); sys.exit(0 if r.status == 200 else 1)"]

CMD ["streamlit", "run", "app.py"]

# Commit metadata LAST: GIT_SHA changes on every commit, and anything after an
# ARG that changes is rebuilt. Here it only touches metadata, no file layers.
ARG GIT_SHA=unknown
LABEL org.opencontainers.image.title="shopease-assistant" \
      org.opencontainers.image.description="ShopEase staff chat assistant (Streamlit + Groq)" \
      org.opencontainers.image.revision="${GIT_SHA}"
ENV APP_REVISION="${GIT_SHA}"
