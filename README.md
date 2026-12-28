# running-pi-inside-a-rootless-podman-sandbox-on-fedora-45

Repository companion to the blog article [Running pi inside a rootless Podman sandbox on Fedora 45](https://blog.hgomez.net/p/20261228-running-pi-inside-a-rootless-podman-sandbox-on-fedora-45/): how to use [pi](https://pi.dev/) (the terminal coding assistant) from a **rootless Podman sandbox** on **Fedora 45**, with models served by **Strata 0.2.44** running on an **RTX 3060** (currently `qwen4-35b-a3b-gsq-rco-q3_k_xxs`).

## Principle

pi runs **inside a container** (Fedora 45, isolated via rootless Podman), while inference happens **outside the container** via Strata on the GPU. The container never sees the GPU or the models: it talks to Strata through its OpenAI-compatible API (`http://<host>:<port>/v1`).

```
┌───────────────────────────────┐        ┌──────────────────────────────┐
│  Rootless Podman (sandbox)    │        │  Fedora 45 host              │
│  Fedora 45 + pi 1.12.0        │ HTTP   │  Strata 0.2.44               │
│  node, go, rust, gh, jq...    │ ─────► │  RTX 3060                    │
│  extensions: pi-strata,       │        │  qwen4-35b-a3b-gsq-rco-...   │
│  pi-requesty, pi-token-speed  │        │                              │
└───────────────────────────────┘        └──────────────────────────────┘
```

The host project workspace is mounted into the container (`:Z`), and pi/cargo/rustup/mise data persists between runs.

## Repository contents

| File | Role |
|---|---|
| `Containerfile` | Fedora 45 image with pi 1.12.0 and mise (node 26.15.1, gh 2.108.0, go 1.27.5, rust stable, plumber 0.7.40), with pi extensions pre-installed in `/opt/pi-seed` |
| `pi-box` | Bash wrapper: runs the image via rootless Podman, mounts the workspace + persistent volumes, handles secrets, offers a shell mode |
| `AGENTS.md` | Guidance for AI coding agents working in this repo |
| `docs/DECISIONS.md` | Architecture decisions and their rationale |

## Toolchain management

All toolchains in the image are managed by [mise](https://mise.jdx.dev): node, pi, gh, go, Rust and plumber are installed at pinned versions (Rust tracks the `stable` release) and exposed through shims in `~/.local/share/mise/shims` (regenerated with `mise reshim`). This gives a precise, reproducible DevX environment: every tool has an exact version, independent of the Fedora system packages.

Rust is installed through mise as well (`mise use -g rust@stable`); mise's Rust backend uses rustup internally, so `cargo`, `rustc` and `rustup` behave exactly as with the official rustup story. The `Containerfile` sets a fixed `PATH` order — mise shims first, then `/home/agent/.local/bin`, then `/home/agent/.cargo/bin`.

Result: `node`, `pi`, `gh`, `go`, `plumber`, `cargo`, `rustc` and `rustup` all come from mise.

## System packages

Beyond the toolchains, the image installs the packages that make the sandbox useful to an agent:

- `ripgrep`, `fd-find`, `which`, `jq`, `git` — the search/inspection helpers pi and the agent rely on
- `python3` (+ `pip`, development headers) with the native build toolchain (`gcc`, `make`, ...) — **Python is used massively by pi.dev and by local LLM tooling** (scripts, extensions, packages built from source), so it is the most important system package in this image

## Prerequisites

- Fedora 45 (or compatible) with **rootless Podman** (`podman info` must show the rootless driver)
- A **Strata** instance reachable from the container — host networking is enabled by default (`PI_HOST_NET=1`), so `localhost` / the host IP works with no extra network setup
- An RTX 3060 (or any Strata-compatible NVIDIA GPU) for inference on the host side

## Building the image

The `Containerfile` lives in `~/containers/pi-sandbox/`. The base image is Fedora 45, to align the sandbox with the server's execution environment — and because it is also the author's current OS:

```bash
podman build -t localhost/pi-sandbox:fedora ~/containers/pi-sandbox/Containerfile
```

Versions are pinned in the `Containerfile` (`PI_VERSION`, `NODE_VERSION`, ...) and can be overridden:

```bash
podman build --build-arg PI_VERSION=1.13.0 -t localhost/pi-sandbox:fedora ~/containers/pi-sandbox/Containerfile
```

## Usage

Run pi in the sandbox (from the project directory you want to code in):

```bash
./pi-box
```

With a specific Strata model:

```bash
./pi-box --provider strata --model qwen4-35b-a3b-gsq-rco-q3_k_xxs
```

Non-interactive mode:

```bash
./pi-box -p "Explain what this project does"
```

Interactive bash shell inside the sandbox (tools available, no pi):

```bash
./pi-box --shell
```

Arguments passed to `pi-box` are forwarded to `pi` as-is.

## Strata configuration

The `pi-strata` extension is pre-installed in the image. On the host side, Strata must be running and exposing its OpenAI-compatible endpoint (by default `http://<host>:47832/v1` in this article).

Two ways to connect the container to Strata:

1. **Environment variables** (forwarded by `pi-box`):

   ```bash
   export STRATA_API_KEY="sk-strata-..."
   export PI_PROVIDER=strata
   export PI_MODEL=qwen4-35b-a3b-gsq-rco-q3_k_xxs
   ./pi-box
   ```

2. **Podman secrets** (recommended): store the secret once with the Podman CLI. `pi-box` detects every existing `pi_<name>` secret and mounts it inside the container at `/run/secrets/pi_<name>`, where the bootstrap script exports it as an environment variable. The value never ends up in your shell history:

   ```bash
   read -rsp "GitHub PAT: " PAT && printf '%s' "$PAT" | podman secret create pi_gh_token - && unset PAT
   ```

   - `read -rsp` prompts silently (no echo) and stores the answer in `$PAT`
   - `printf '%s'` pipes the value to `podman secret create` via stdin (`-`), without a trailing newline
   - `unset PAT` wipes the variable from the current shell

   The secret name must be lowercase with underscores (`pi_gh_token`, `pi_strata_api_key`, ...). Secrets are stored under `~/.local/share/containers/secrets/`, readable only by your user. Manage them with:

   ```bash
   podman secret ls
   podman secret rm pi_gh_token
   ```

Other keys recognized by `pi-box`: `REQUESTY_API_KEY`, `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `GEMINI_API_KEY`, `GH_TOKEN`, `GITHUB_TOKEN` (as secrets `pi_<name_in_lowercase>` or as environment variables).

## Persistent data

`pi-box` mounts volumes under `~/.local/share/pi-sandbox` (changeable via `PI_SANDBOX_DATA_DIR`):

```
~/.local/share/pi-sandbox/
├── pi/       → ~/.pi in the container (sessions, settings, npm extensions)
├── cargo/    → ~/.cargo
├── rustup/   → ~/.rustup
└── mise/     → mise toolchains and shims
```

Extensions installed in the image (`/opt/pi-seed`) are copied into `~/.pi` on first run, then preserved across runs. pi sessions are therefore kept between executions.

## Wrapper environment variables

| Variable | Default | Effect |
|---|---|---|
| `PI_SANDBOX_IMAGE` | `localhost/pi-sandbox:fedora` | Image to use |
| `PI_SANDBOX_DATA_DIR` | `~/.local/share/pi-sandbox` | Root of persistent volumes |
| `PI_HOST_NET` | `1` | `1` = host network (reaches Strata on the host), `0` = isolated podman network |

## Security notes

- **Rootless** container with `--userns=keep-id`: the container user is the host user, not root.
- Workspace and volumes are mounted with `:Z` (SELinux labels) — required on Fedora.
- Only the current workspace and the data directories listed above are accessible; the rest of the host (including the GPU) is not.
- API keys are passed via environment variables or Podman secrets, never baked into the image.

## Links

- Article: [Running pi inside a rootless Podman sandbox on Fedora 45](https://blog.hgomez.net/p/20261228-running-pi-inside-a-rootless-podman-sandbox-on-fedora-45/)
- [pi](https://pi.dev/) — source: https://github.com/earendil-works/pi
- Strata: local inference server exposing an OpenAI-compatible API on NVIDIA GPUs