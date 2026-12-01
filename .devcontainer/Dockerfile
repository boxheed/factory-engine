FROM node:22-trixie-slim

USER root

ARG USERNAME=vscode
ARG USER_UID=1001
ARG USER_GID=1001

RUN groupadd --gid $USER_GID $USERNAME \
  && useradd -s /bin/bash --uid $USER_UID --gid $USER_GID -m $USERNAME

ADD install_packages /usr/bin

RUN chmod +x /usr/bin/install_packages

RUN install_packages \
  git \
  curl \
  wget \
  jq \
  zip \
  openssh-client \
  procps \
  openjdk-21-jdk \
  python3-venv \
  python3-pip \
  pipx

# Pre-create /workspace owned by the container user so Docker initialises
# the named worktree volume with vscode:vscode ownership without needing sudo.
# Pre-create /opt/factory for the read-only factory engine bind mount and
# lock system-wide Git hooks to /opt/factory/githooks.
RUN mkdir -p /workspace /opt/factory \
  && chown -R $USERNAME:$USERNAME /workspace \
  && git config --system core.hooksPath /opt/factory/githooks

USER vscode

ENV FACTORY_HOME="/opt/factory"
ENV PATH="/opt/factory/bin:/home/vscode/.local/bin:${PATH}"

RUN curl -fsSL https://antigravity.google/cli/install.sh | bash \
  && echo 'export PATH="/opt/factory/bin:/home/vscode/.local/bin:$PATH"' >> ~/.bashrc \
  && echo 'export PATH="/opt/factory/bin:/home/vscode/.local/bin:$PATH"' >> ~/.profile
