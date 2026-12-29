# Base image pinned by multi-arch manifest digest (kept fresh by .github/dependabot.yml)
FROM node:25-trixie-slim@sha256:aabbe39553d15ede8a97cc60c9e1a97034ff772afcf696ea42b94e7f5f2ec71b AS runtime

USER root

ARG USERNAME=vscode
ARG USER_UID=1001
ARG USER_GID=1001
ARG INSTALL_JAVA=true
ARG INSTALL_PYTHON=true
ARG INSTALL_GO=false
ARG INSTALL_RUST=false
ARG OBSIDIAN_WIKI_REPO="https://github.com/Ar9av/obsidian-wiki.git"
ARG OBSIDIAN_WIKI_REF="eff344467d818fb19d7419571ccb6020c8299c39"

RUN groupadd --gid "${USER_GID}" "${USERNAME}" \
  && useradd -s /bin/bash --uid "${USER_UID}" --gid "${USER_GID}" -m "${USERNAME}" \
  && groupadd --gid 1010 factory-agents \
  && groupadd --gid 1002 factory-build \
  && useradd -s /usr/sbin/nologin --uid 1002 --gid 1002 -G factory-agents -M factory-build \
  && groupadd --gid 1003 factory-qa \
  && useradd -s /usr/sbin/nologin --uid 1003 --gid 1003 -G factory-agents -M factory-qa \
  && groupadd --gid 1004 factory-review \
  && useradd -s /usr/sbin/nologin --uid 1004 --gid 1004 -G factory-agents -M factory-review \
  && groupadd --gid 1005 factory-wiki \
  && useradd -s /usr/sbin/nologin --uid 1005 --gid 1005 -G factory-agents -M factory-wiki \
  && usermod -aG factory-build,factory-qa,factory-review,factory-wiki,factory-agents "${USERNAME}"

COPY install_packages /usr/bin
RUN chmod +x /usr/bin/install_packages

RUN install_packages \
  ca-certificates \
  git \
  curl \
  wget \
  jq \
  zip \
  openssh-client \
  procps \
  sudo

RUN if [ "${INSTALL_JAVA}" = "true" ]; then \
      install_packages openjdk-21-jdk; \
    fi

RUN if [ "${INSTALL_PYTHON}" = "true" ]; then \
      install_packages python3-venv python3-pip pipx; \
    fi

RUN if [ "${INSTALL_GO}" = "true" ]; then \
      install_packages golang-go build-essential; \
    fi

RUN if [ "${INSTALL_RUST}" = "true" ]; then \
      install_packages rustc cargo rust-clippy rustfmt build-essential pkg-config libssl-dev; \
    fi

# Pre-create container mount points with strict ownership:
# - /workspace is owned by vscode (0755 so stage users can traverse to scoped WO clones)
# - /outbox is orchestrator-private (0700 vscode:vscode)
# - /var/cache/factory/{build,qa} are isolated per-UID persistent toolchain caches (0700)
# - /opt/factory, /opt/external-skills, and /etc/factory are root-owned read-only
# - System-wide Git hooks are locked to /opt/factory/githooks
RUN mkdir -p /workspace /outbox /opt/factory /opt/external-skills /etc/factory \
    /var/cache/factory/build /var/cache/factory/qa \
  && chown -R "${USERNAME}:${USERNAME}" /workspace /outbox \
  && chmod 0755 /workspace \
  && chmod 0700 /outbox \
  && chown root:root /var/cache/factory \
  && chmod 0755 /var/cache/factory \
  && chown factory-build:factory-build /var/cache/factory/build \
  && chmod 0700 /var/cache/factory/build \
  && chown factory-qa:factory-qa /var/cache/factory/qa \
  && chmod 0700 /var/cache/factory/qa \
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
COPY skills.json /etc/factory/skills.json
RUN chown root:root /etc/factory /etc/factory/skills.json \
  && chmod 0755 /etc/factory \
  && chmod 0644 /etc/factory/skills.json \
  && mkdir -p "/home/${USERNAME}/.gemini/config" \
    "/home/${USERNAME}/.gemini/antigravity-cli" \
    "/home/${USERNAME}/.config/antigravity" \
  && ln -s /etc/factory/skills.json "/home/${USERNAME}/.gemini/config/skills.json" \
  && chown "${USERNAME}:${USERNAME}" "/home/${USERNAME}/.gemini" \
    "/home/${USERNAME}/.gemini/antigravity-cli" \
    "/home/${USERNAME}/.config" \
    "/home/${USERNAME}/.config/antigravity" \
  && chmod 0700 "/home/${USERNAME}/.gemini/antigravity-cli" \
    "/home/${USERNAME}/.config" \
    "/home/${USERNAME}/.config/antigravity" \
  && chown "root:${USERNAME}" "/home/${USERNAME}/.gemini/config" \
  && chmod 1775 "/home/${USERNAME}/.gemini/config" \
  && chown -h root:root "/home/${USERNAME}/.gemini/config/skills.json"

USER ${USERNAME}

ENV FACTORY_HOME="/opt/factory"
ENV FACTORY_OUTBOX_DIR="/outbox"
ENV PATH="/opt/factory/bin:${PATH}:/home/${USERNAME}/.local/bin"

RUN curl -fsSL https://antigravity.google/cli/install.sh | bash \
  && echo 'case ":${PATH}:" in *:/opt/factory/bin:*) ;; *) export PATH="/opt/factory/bin:${PATH}" ;; esac' >> ~/.bashrc \
  && echo 'case ":${PATH}:" in *:"$HOME/.local/bin":*) ;; *) export PATH="${PATH}:$HOME/.local/bin" ;; esac' >> ~/.bashrc \
  && echo '[ -f /opt/factory/completions/factory.bash ] && source /opt/factory/completions/factory.bash' >> ~/.bashrc \
  && echo 'case ":${PATH}:" in *:/opt/factory/bin:*) ;; *) export PATH="/opt/factory/bin:${PATH}" ;; esac' >> ~/.profile \
  && echo 'case ":${PATH}:" in *:"$HOME/.local/bin":*) ;; *) export PATH="${PATH}:$HOME/.local/bin" ;; esac' >> ~/.profile

# Move agy CLI to a root-owned system directory, install one-way stage runner + sudoers,
# and lock /home/vscode to 0700 so stage UIDs cannot read or poison human state.
USER root
COPY run-stage /usr/local/libexec/factory/run-stage
RUN mv "/home/${USERNAME}/.local/bin/agy" /usr/local/bin/agy \
  && chown root:root /usr/local/bin/agy \
  && chmod 0755 /usr/local/bin/agy \
  && echo "[build] installed agy $(/usr/local/bin/agy --version 2>/dev/null || echo unknown) ($(sha256sum /usr/local/bin/agy | awk '{print $1}'))" \
  && chown -R root:root /usr/local/libexec/factory \
  && chmod 0755 /usr/local/libexec/factory /usr/local/libexec/factory/run-stage \
  && printf '%s\n' \
    'Defaults!/usr/local/libexec/factory/run-stage env_reset' \
    'Defaults!/usr/local/libexec/factory/run-stage env_keep+="GEMINI_API_KEY GOOGLE_API_KEY ANTHROPIC_API_KEY OPENAI_API_KEY"' \
    'Defaults!/usr/local/libexec/factory/run-stage secure_path="/opt/factory/bin:/usr/local/bin:/usr/bin:/bin"' \
    "${USERNAME} ALL=(factory-build,factory-qa,factory-review,factory-wiki) NOPASSWD: /usr/local/libexec/factory/run-stage" \
    > /etc/sudoers.d/factory-stages \
  && chown root:root /etc/sudoers.d/factory-stages \
  && chmod 0440 /etc/sudoers.d/factory-stages \
  && visudo -cf /etc/sudoers.d/factory-stages \
  && chmod 0700 "/home/${USERNAME}"

USER ${USERNAME}

# --- Self-hosting dev stage (used only by factory-engine/.devcontainer/devcontainer.json) ---
FROM runtime AS engine-dev

USER root

RUN install_packages shellcheck

USER ${USERNAME}
