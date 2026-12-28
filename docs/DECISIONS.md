# Decisions

Architectural decisions for this repository, with context, alternatives considered, and trade-offs.

## 1. Rootless Podman instead of Docker

**Context**: Fedora 45 ships Podman as the default container engine; the article's premise is a sandbox with no root daemon.

**Decision**: use rootless Podman with `--userns=keep-id`, so the container runs as the host user (uid 1000), and mount host directories with `:Z` for SELinux labeling.

**Alternatives**: Docker (requires a daemon, root or rootless setup outside Fedora's defaults); plain container without user mapping (files written as root would leak into host-owned dirs).

**Trade-offs**: `:Z` labels and uid alignment add setup complexity, but give the strongest isolation boundary with zero daemon privileges.

## 2. Fedora 45 base image

**Context**: the sandbox should match the environment where pi actually runs. Fedora 45 is both the OS of the article's server setup and the author's current daily OS, so keeping the image on the same base keeps host, article, and sandbox consistent.

**Decision**: `registry.fedoraproject.org/fedora:45` as the base.

**Trade-offs**: larger image than a slim base, but toolchain compatibility (glibc, SELinux context, `dnf` packages) matches the host exactly, which matters for the DevX story.

## 3. Pinned tool versions via `ARG`

**Context**: a reproducible DevX environment is the whole point; "latest" drifts.

**Decision**: every tool version is pinned in `Containerfile` `ARG`s (`PI_VERSION=1.12.0`, `NODE_VERSION=26.15.1`, `GH_VERSION=2.108.0`, `GO_VERSION=1.27.5`, `RUST_VERSION=stable`, `PLUMBER_VERSION=0.7.40`), overridable with `--build-arg`. Rust is the deliberate exception: it tracks the `stable` toolchain instead of a fixed version.

**Trade-offs**: updates require a deliberate rebuild, which is the desired behavior; the `stable` exception means Rust drifts with upstream releases on every rebuild.

## 4. mise for all toolchains, including Rust

**Context**: need precise, reproducible versions for several unrelated tools.

**Decision**: [mise](https://mise.jdx.dev) installs and pins node, pi, gh, go, Rust and plumber, exposing shims in `~/.local/share/mise/shims`; `PATH` is ordered mise shims first. Rust is installed via `mise use -g rust@${RUST_VERSION}` — mise's Rust backend delegates to rustup internally, so `cargo`/`rustc` semantics (CARGO_HOME, RUSTUP_HOME, rustup toolchains) stay intact while Rust follows the `stable` release alongside the other pinned tools.

**Alternatives**: the official `rustup` script with `.cargo/bin` ahead of the mise shims in `PATH` (the original approach, replaced to keep a single toolchain manager and a single pinning mechanism); asdf (one more layer with no advantage here).

**Trade-offs**: Rust version tracking lives with everything else in the `Containerfile` `ARG`s (`stable`); the only cost is that `rustup` itself is not separately pinned, which is fine since mise pins the toolchain.

## 5. Extensions seeded outside `~/.pi` (`/opt/pi-seed`)

**Context**: the persistent volume mount `~/.local/share/pi-sandbox/pi → /home/agent/.pi` masks whatever the image baked into `~/.pi`, including pre-installed extensions.

**Decision**: seed extensions into `/opt/pi-seed` at build time; at runtime the bootstrap copies `/opt/pi-seed/npm` into `~/.pi` only if absent, and merges `settings.json` packages non-destructively (`jq ... | unique`).

**Alternatives**: baking extensions into `~/.pi` at build time (silently masked by the volume); installing extensions on every run (network dependency, duplicates).

**Trade-offs**: seed/copy/merge logic is fiddly, but user-installed extensions and settings are preserved across runs while seeded ones reappear on fresh volumes.

## 6. Persistent data under `~/.local/share/pi-sandbox`

**Context**: sessions, settings and toolchains should survive between sandbox runs.

**Decision**: `pi-box` mounts four directories under `${PI_SANDBOX_DATA_DIR:-~/.local/share/pi-sandbox}`: `pi/`, `cargo/`, `rustup/`, `mise/`.

**Trade-offs**: state accumulates on the host and is only as isolated as the user's own home directory; acceptable for a personal DevX sandbox.

## 7. Host networking by default (`PI_HOST_NET=1`)

**Context**: the container must reach Strata, which runs on the host GPU machine.

**Decision**: default to `--network=host` so `localhost`/host IP works with no port publishing or firewall plumbing; `PI_HOST_NET=0` opts into an isolated network.

**Alternatives**: isolated network + published port (extra plumbing, and Strata's address would still be host-local); a dedicated podman network (more setup for no isolation gain here, since the GPU host is trusted).

**Trade-offs**: host networking weakens network isolation; justified because the only inbound service needed is the local Strata endpoint, and the isolation boundary that matters (filesystem, user) is kept.

## 8. Secrets via Podman secrets or env vars, never in the image

**Context**: API keys (Strata, GitHub, ...) must not be baked into the image or shell history.

**Decision**: `pi-box` forwards a fixed list of env vars (`SECRET_VARS`) and auto-mounts any existing Podman secret named `pi_<name_in_lowercase>` at `/run/secrets/pi_<name>`; the bootstrap exports them. Docs use the `read -rsp ... | podman secret create ... -` pattern so the value never lands in shell history.

**Trade-offs**: secret names must follow the lowercase convention; discovery is by prefix (`pi_*`), which is simple but couples naming to the wrapper.

## 9. `pi-box` as the single user entrypoint

**Context**: users should not need to remember podman flags, mounts, and bootstrap quirks.

**Decision**: `pi-box` encapsulates image name, volumes, secrets, network mode and the in-container bootstrap; extra args are forwarded to `pi` verbatim; `--shell` drops into bash for tool work without pi.

**Trade-offs**: the wrapper carries a lot of logic (including the single-quoted `BOOTSTRAP_CMD`), but it is the only place users touch.

## 10. Image tagged `localhost/pi-sandbox:fedora`

**Context**: the image is built locally and never pulled from a registry.

**Decision**: default tag `localhost/pi-sandbox:fedora`, overridable via `PI_SANDBOX_IMAGE`.

**Trade-offs**: explicit `localhost/` prefix avoids accidental resolution against `docker.io/library/...`; the build tag must match the runtime reference exactly.

## 11. System packages chosen for the agent, Python first

**Context**: the sandbox image is not just a pi runtime; it must be useful to an agent working inside it.

**Decision**: install agent helpers (`ripgrep`, `fd-find`, `which`, `jq`, `git`) and, above all, Python 3 with pip and development headers plus the native build toolchain (`gcc`, `make`, ...). Python is used massively by pi.dev and by local LLM tooling (scripts, extensions, packages built from source), so it is a first-class citizen in the image.

**Alternatives**: a minimal image installing only toolchains (rejected: agent workflows would constantly need network installs and build tools).

**Trade-offs**: larger image and longer build, but the sandbox stays self-sufficient for agent work.