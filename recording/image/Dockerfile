# The recorded step 2 agent: Claude Code plus read-only clients, nothing else.
# Credentials and repos are mounted at run time; nothing secret is baked in.
FROM node:22-bookworm-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl git jq less postgresql-client procps \
 && rm -rf /var/lib/apt/lists/*

ARG KUBECTL_VERSION=v1.31.4
RUN arch=$(dpkg --print-architecture) \
 && curl -fsSLo /usr/local/bin/kubectl "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/${arch}/kubectl" \
 && chmod +x /usr/local/bin/kubectl

# helm only renders charts locally (helm template); the agent has no write credentials.
ARG HELM_VERSION=v3.16.3
RUN arch=$(dpkg --print-architecture) \
 && curl -fsSL "https://get.helm.sh/helm-${HELM_VERSION}-linux-${arch}.tar.gz" \
  | tar -xz -C /usr/local/bin --strip-components=1 "linux-${arch}/helm"

RUN npm install -g @anthropic-ai/claude-code && npm cache clean --force

RUN apt-get update && apt-get install -y --no-install-recommends patch && rm -rf /var/lib/apt/lists/*

RUN useradd -m -s /bin/bash oncall
USER oncall
WORKDIR /home/oncall/queue-incident
ENV PS1='oncall:queue-incident$ ' TERM=xterm-256color
