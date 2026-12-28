# AGENTS.md

Guidance for AI coding agents working in this repository.

## What this repo is

Companion repository to a blog article: run [pi](https://pi.dev/) (terminal coding assistant) inside a **rootless Podman sandbox** on **Fedora 45**, with models served by **Strata 0.2.44** on an **RTX 3060** (currently `qwen4-35b-a3b-gsq-rco-q3_k_xxs`).

There are exactly two artifacts:

- `Containerfile` — the sandbox image (Fedora 45 + pi + toolchains + extensions)
- `pi-box` — the host-side wrapper that launches the image via Podman

Inference never happens inside the container: the container only talks HTTP to the Strata endpoint on the host. Do not add GPU/CUDA/llama.cpp tooling to the image.

## Layout

| Path | Role |
|---|---|
| `Containerfile` | Image build; pinned versions via `ARG`; extensions pre-seeded into `/opt/pi-seed` |
| `pi-box` | Bash wrapper (`set -euo pipefail`); mounts, secrets, bootstrap, `--shell` mode |
| `README.md` | User-facing documentation (English) |
| `docs/DECISIONS.md` | Architecture decisions and their rationale |

## Build & run

```bash
# From the repo directory (or ~/containers/pi-sandbox/ where the Containerfile lives)
podman build -t localhost/pi-sandbox:fedora .

# Use it
./pi-box                                  # interactive pi
./pi-box -p "..."                         # non-interactive
./pi-box --shell                          # bash inside the sandbox
```

Image name is `localhost/pi-sandbox:fedora` by default; override with `PI_SANDBOX_IMAGE`.

## Conventions

- **Language**: all documentation in English.
- **Version pinning**: tool versions live in `Containerfile` `ARG`s (`PI_VERSION`, `NODE_VERSION`, `GH_VERSION`, `GO_VERSION`, `RUST_VERSION`, `PLUMBER_VERSION`). Bump via `--build-arg`, never edit ad hoc. Exception: `RUST_VERSION=stable` intentionally tracks the stable Rust toolchain.
- **Toolchains**: mise manages all toolchains, including Rust (`node`, `pi`, `gh`, `go`, `rust`, `plumber`), installed at pinned versions and exposed through shims. Keep the `PATH` order from the `Containerfile`: mise shims first, then `/home/agent/.local/bin`, then `/home/agent/.cargo/bin`.
- **Secrets**: never hardcoded, never baked into the image. Podman secret names are `pi_<name_in_lowercase>` (auto-mounted at `/run/secrets/pi_<name>`); env vars are forwarded from the `SECRET_VARS` list in `pi-box`. Use the `read -rsp ... | podman secret create ... -` pattern in docs so values stay out of shell history.
- **Container user**: uid 1000 (`agent`), matching `--userns=keep-id`. Don't change it without changing the mount strategy.
- **Mounts**: workspace and persistent dirs use `:Z` (SELinux). Don't mount the host's `~/.pi` or the GPU.
- **Bootstrap idempotence**: the in-container bootstrap must stay non-destructive — seed `/opt/pi-seed` only if the target is missing, merge `settings.json` packages with `jq ... | unique`, re-bootstrap mise only if shims are missing.

## Editing `pi-box` carefully

The container bootstrap lives inside a single-quoted `BOOTSTRAP_CMD` string. When editing it, watch the quoting: embedded single quotes are escaped as `'\''`. Test with `./pi-box --shell` after any change.

## Testing checklist

After changing the image or wrapper:

1. `podman build` succeeds with pinned args.
2. `./pi-box --shell` → `command -v pi node gh go cargo rustc` all resolve (PATH order check).
3. `./pi-box -p "hello"` with `STRATA_API_KEY` set reaches the Strata model.
4. Persistence: run twice; sessions and npm extensions survive in `~/.local/share/pi-sandbox/`.
5. Secrets: `podman secret create pi_gh_token -` then run; `gh auth status` works inside the container.
6. `--shell` mode still drops into bash; extra args are forwarded to `pi` verbatim.

## Gotchas

- Persistent volume mounts can mask the image's mise shims and `~/.pi/npm`; the bootstrap handles both cases (seed copy / `mise install --yes && mise reshim`). Don't "simplify" that logic away.
- `PI_HOST_NET=1` is the default so the container reaches Strata on the host; `PI_HOST_NET=0` isolates the network and then Strata must be reachable another way.
- Strata endpoint is OpenAI-compatible (`http://<host>:<port>/v1`); the `pi-strata` extension reads it from config/env.