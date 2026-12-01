ARG NODE_VERSION=22
FROM node:${NODE_VERSION}-trixie-slim AS runtime

USER root

ARG USERNAME=vscode
ARG USER_UID=1001
ARG USER_GID=1001
ARG INSTALL_JAVA=true
ARG INSTALL_PYTHON=true
ARG OBSIDIAN_WIKI_REPO="https://github.com/Ar9av/obsidian-wiki.git"
ARG OBSIDIAN_WIKI_REF="2083411aa873fff20106f0797b5e897a9df60677"

RUN groupadd --gid "${USER_GID}" "${USERNAME}" \
  && useradd -s /bin/bash --uid "${USER_UID}" --gid "${USER_GID}" -m "${USERNAME}"

ADD install_packages /usr/bin
RUN chmod +x /usr/bin/install_packages

RUN install_packages \
  ca-certificates \
  git \
  curl \
  wget \
  jq \
  zip \
  openssh-client \
  procps

RUN if [ "${INSTALL_JAVA}" = "true" ]; then \
      install_packages openjdk-21-jdk; \
    fi

RUN if [ "${INSTALL_PYTHON}" = "true" ]; then \
      install_packages python3-venv python3-pip pipx; \
    fi

# Pre-create container mount points with strict ownership:
# - /workspace and /outbox are owned by vscode (writable working area & human-pulled ship outbox)
# - /opt/factory and /opt/external-skills are root-owned (read-only Ring-0 engine & pinned external skills)
# - System-wide Git hooks are locked to /opt/factory/githooks
RUN mkdir -p /workspace /outbox /opt/factory /opt/external-skills \
  && chown -R "${USERNAME}:${USERNAME}" /workspace /outbox \
  && git config --system core.hooksPath /opt/factory/githooks

# Fetch pinned external obsidian-wiki skills read-only (no Git symlinks or vendoring in target repos)
RUN git init -q /opt/external-skills/obsidian-wiki \
  && git -C /opt/external-skills/obsidian-wiki remote add origin "${OBSIDIAN_WIKI_REPO}" \
  && git -C /opt/external-skills/obsidian-wiki fetch --depth 1 origin "${OBSIDIAN_WIKI_REF}" \
  && git -C /opt/external-skills/obsidian-wiki checkout --quiet FETCH_HEAD \
  && rm -rf /opt/external-skills/obsidian-wiki/.git \
  && chown -R root:root /opt/external-skills \
  && chmod -R a+rX,go-w /opt/external-skills

# Register /opt/factory/skills + allowlisted external wiki skills for agy discovery (root-owned read-only)
COPY skills.json /home/${USERNAME}/.gemini/config/skills.json
RUN chown "${USERNAME}:${USERNAME}" "/home/${USERNAME}/.gemini" \
  && chown -R root:root "/home/${USERNAME}/.gemini/config" \
  && chmod 0755 "/home/${USERNAME}/.gemini/config" \
  && chmod 0644 "/home/${USERNAME}/.gemini/config/skills.json"

USER ${USERNAME}

ENV FACTORY_HOME="/opt/factory"
ENV FACTORY_OUTBOX_DIR="/outbox"
ENV PATH="/opt/factory/bin:/home/${USERNAME}/.local/bin:${PATH}"

RUN curl -fsSL https://antigravity.google/cli/install.sh | bash \
  && echo 'export PATH="/opt/factory/bin:$HOME/.local/bin:$PATH"' >> ~/.bashrc \
  && echo 'export PATH="/opt/factory/bin:$HOME/.local/bin:$PATH"' >> ~/.profile

# --- Self-hosting dev stage (used only by factory-engine/.devcontainer/devcontainer.json) ---
FROM runtime AS engine-dev

USER root

RUN install_packages shellcheck

USER ${USERNAME}
