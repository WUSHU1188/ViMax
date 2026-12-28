FROM node:22-bookworm-slim AS node_runtime

FROM python:3.12-slim-bookworm

ENV DEBIAN_FRONTEND=noninteractive \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash \
        bubblewrap \
        ca-certificates \
        ffmpeg \
        g++ \
        git \
        libgl1 \
        libglib2.0-0 \
        libgomp1 \
        util-linux \
    && rm -rf /var/lib/apt/lists/*

COPY --from=node_runtime /usr/local/bin/node /usr/local/bin/node
COPY --from=node_runtime /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -sf /usr/local/lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
    && ln -sf /usr/local/lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx

WORKDIR /opt/vimax
COPY . .

RUN python -m pip install --no-cache-dir --index-url https://pypi.org/simple -e . \
    && cd web \
    && npm ci --include=optional --no-audit --no-fund \
    && npm run build

RUN useradd --create-home --uid 10001 vimax \
    && mkdir -p /data \
    && chown -R vimax:vimax /data /opt/vimax

USER vimax

ENV VIMAX_WORKSPACE_ROOT=/data \
    VIMAX_AGENT_ENTRY=/opt/vimax/main_agent.py \
    VIMAX_PYTHON_CMD=/usr/local/bin/python \
    VIMAX_WEB_HOST=0.0.0.0 \
    VIMAX_WEB_PORT=4173

EXPOSE 4173

CMD ["node", "/opt/vimax/web/server.mjs"]
