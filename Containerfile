FROM registry.fedoraproject.org/fedora:45

ARG NODE_VERSION=26.15.1
ARG PI_VERSION=1.12.0
ARG GH_VERSION=2.108.0
ARG GO_VERSION=1.27.5
ARG PLUMBER_VERSION=0.7.40
ARG PI_EXTENSIONS="npm:pi-requesty-provider npm:pi-strata npm:pi-token-speed"

ENV HOME=/home/agent \
    CARGO_HOME=/home/agent/.cargo \
    RUSTUP_HOME=/home/agent/.rustup \
    MISE_DATA_DIR=/home/agent/.local/share/mise \
    MISE_CONFIG_DIR=/home/agent/.config/mise \
    MISE_CACHE_DIR=/home/agent/.cache/mise \
    PI_CODING_AGENT_DIR=/home/agent/.pi \
    PI_EXT_SEED_DIR=/opt/pi-seed

# System packages: agent helpers (ripgrep, fd, which, jq, git), CA certs, and Python 3 —
# used massively by pi.dev and by local LLM tooling (scripts, extensions, native builds)
RUN dnf install -y --setopt=install_weak_deps=False \
    git \
    ripgrep \
    fd-find \
    jq \
    curl \
    ca-certificates \
    which \
    python3 \
    python3-pip \
    python3-devel \
    gcc \
    gcc-c++ \
    make \
    pkgconf-pkg-config \
    openssl-devel \
    && dnf clean all

# Seed directories outside /home/agent/.pi so persistent volume mounts do not mask them
RUN mkdir -p /opt/pi-seed /opt/pi-exts \
    && useradd -m -u 1000 -s /bin/bash agent \
    && chown -R agent:agent /opt/pi-seed /opt/pi-exts

USER agent
WORKDIR /workspace

# 1. Install mise (all non-Rust toolchains)
RUN curl -fsSL https://mise.run | sh

# 2. Install Rust via the official rustup-init.sh script
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
    | sh -s -- -y --no-modify-path --default-toolchain stable

# 3. Install pinned toolchains via mise and regenerate shims
RUN /home/agent/.local/bin/mise use -g "node@${NODE_VERSION}" \
    && /home/agent/.local/bin/mise use -g "pi@${PI_VERSION}" \
    && /home/agent/.local/bin/mise use -g "gh@${GH_VERSION}" \
    && /home/agent/.local/bin/mise use -g "go@${GO_VERSION}" \
    && /home/agent/.local/bin/mise use -g "github:getplumber/plumber@${PLUMBER_VERSION}" \
    && /home/agent/.local/bin/mise reshim

# Explicit priority: rustup/cargo ahead of mise shims
ENV PATH="/home/agent/.cargo/bin:/home/agent/.local/share/mise/shims:/home/agent/.local/bin:${PATH}"

# 4. Pre-install/seed pi extensions one by one into /opt/pi-seed
RUN if [ -n "${PI_EXTENSIONS}" ]; then \
      for ext in ${PI_EXTENSIONS}; do \
        echo "Seeding ${ext}..."; \
        PI_CODING_AGENT_DIR="${PI_EXT_SEED_DIR}" pi install --no-approve "${ext}"; \
      done; \
    fi

ENTRYPOINT ["pi"]

