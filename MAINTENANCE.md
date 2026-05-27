# Maintenance Guide

Tips and gotchas for updating this flake when a new microsandbox version drops.

## Update checklist

1. Change the version tag in the `src` input URL (`github:superradcompany/microsandbox/vX.Y.Z`)
2. Update the `version` constant in `flake.nix`
3. Update all hashes — **don't guess, let Nix tell you**:
   ```sh
   # First attempt will fail with hash mismatch. Copy the "got" hash from the error.
   # OR pre-fetch to get the correct hash:
   nix hash convert --hash-algo sha256 --to nix-base32 $(nix-prefetch-url <url>)
   ```
4. Check if `libkrunfw` version bumped — the filename may change (e.g. `libkrunfw.so.5.2.1` → `libkrunfw.so.5.3.0`). Look at the release assets and update `libkrunfwVersion` / `libkrunfwAbi` accordingly.
5. Check if new release assets were added or renamed — the URL patterns in `libkrunfwArtifact` and `agentdArch` may need updating.
6. Run `nix flake check` to verify all derivations evaluate.
7. Build on whatever platform you have: `nix build`.
8. If you can, test on Linux too — especially the `dlopen` of `libkrunfw.so.5`.

## Gotchas we hit

### `fetchurl` hashes are NOT `sha256sum` output

`fetchurl` hashes the file *as the Nix store sees it*. If you use `executable = true`, it produces a NAR hash (different from the flat-file sha256sum). If you drop `executable = true` (as we did), the hash matches the raw sha256sum converted to Nix base32.

To convert:
```sh
# hex sha256sum → nix base32
nix hash convert --hash-algo sha256 --to nix-base32 <hex-hash>
```

Or just let `fetchurl` fail and copy the "got" hash from the error message.

### Codesign must happen after strip

`fixupPhase` runs `strip` on the binary, which destroys any code signature applied earlier. Sign in `postFixup`, not `postInstall`.

```
postInstall  → installPhase
postFixup    → fixupPhase (strip)  ← sign here
```

### The `prebuilt` feature leaks through workspace unification

Even if you set `--no-default-features` on the CLI crate, the `microsandbox` *library* crate has its own `prebuilt` feature that gets activated through Cargo's workspace feature resolution. Its `build.rs` tries to write to `~/.microsandbox/`.

Our workaround sets `CI=1` and stages dummy files in `build/` so it takes the CI local path and skips the download. If upstream changes this CI detection logic, the workaround will break — watch for changes in `crates/microsandbox/build.rs`.

### Feature flags change between versions

v0.4.6 has `net` on CLI but not `ssh`. Later versions may add, rename, or restructure features. Always check `crates/cli/Cargo.toml` in the new tag before assuming the feature list is the same.

### agentd staleness check

`crates/filesystem/build.rs` compares the mtime of `build/agentd` against the `crates/agentd/` and `crates/protocol/` source trees. In Nix, all source files have mtime = 1 (epoch + 1 sec). We work around this by `touch`-ing the file after copying. If upstream changes the staleness detection logic, this may need revisiting.

### libkrunfw dlopen path

`msb` loads `libkrunfw` at runtime via `dlopen`. The search path is relative to the `msb` binary: `../lib/` on both Linux and macOS. This is set in `.cargo/config.toml` via rustc linker flags. If upstream changes this config, the `$out/lib/` layout may need adjusting.

## Things to watch for in new releases

| What to check | Where to look |
|---|---|
| New/renamed release assets | GitHub release page |
| Rust edition bump | `Cargo.toml` — `edition` field. Edition 2024 needs Rust ≥1.85 |
| New Cargo features | `crates/cli/Cargo.toml` `[features]` |
| libkrunfw ABI bump | `crates/utils/lib.rs` — `LIBKRUNFW_ABI` constant |
| agentd embed logic | `crates/filesystem/build.rs` |
| prebuilt download logic | `crates/microsandbox/build.rs` |
| rpath / linker config | `.cargo/config.toml` |
| macOS entitlements | `msb-entitlements.plist` |
| New system support | `.github/workflows/release.yml` matrix |
