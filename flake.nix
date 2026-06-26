{
  description = "microsandbox – lightweight VM-based sandboxing (msb CLI)";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    src.url = "github:superradcompany/microsandbox/v0.4.6";
    src.flake = false;
  };

  outputs = { self, nixpkgs, src }:
    let
      # ── constants ────────────────────────────────────────────────────
      version = "0.4.6";

      libkrunfwVersion = "5.2.1";
      libkrunfwAbi = "5";

      # ── supported systems ────────────────────────────────────────────
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];

      # ── helpers ──────────────────────────────────────────────────────
      forEachSystem = fn: nixpkgs.lib.genAttrs systems (system: fn system);

      # Map Nix system triple → agentd arch suffix used in release filenames
      agentdArch = {
        "x86_64-linux" = "x86_64";
        "aarch64-linux" = "aarch64";
        "aarch64-darwin" = "aarch64";
      };

      # Map Nix system → { url_file, install_name } for libkrunfw
      libkrunfwArtifact = {
        "x86_64-linux" = {
          url_file = "libkrunfw-linux-x86_64.so";
          install_name = "libkrunfw.so.${libkrunfwVersion}";
          soname = "libkrunfw.so.${libkrunfwAbi}";
          base = "libkrunfw.so";
        };
        "aarch64-linux" = {
          url_file = "libkrunfw-linux-aarch64.so";
          install_name = "libkrunfw.so.${libkrunfwVersion}";
          soname = "libkrunfw.so.${libkrunfwAbi}";
          base = "libkrunfw.so";
        };
        "aarch64-darwin" = {
          url_file = "libkrunfw-darwin-aarch64.dylib";
          install_name = "libkrunfw.${libkrunfwAbi}.dylib";
          base = "libkrunfw.dylib";
        };
      };

      # Hashes verified against checksums.sha256 in the GitHub release
      agentdHashes = {
        "x86_64-linux"  = "0a7wwclmxjn0c98blh8yr3zgs1v6z3qcc25x1qigdppkbbyp8pi3";
        "aarch64-linux"  = "0qfmvgbirl7w9ri0h4lbkxswnacg0qr9b6wqvdqqz6h9fi2rsv4d";
        "aarch64-darwin" = "0qfmvgbirl7w9ri0h4lbkxswnacg0qr9b6wqvdqqz6h9fi2rsv4d";
      };

      libkrunfwHashes = {
        "x86_64-linux"  = "0i0fr8v0nfcpd59pcncgv3nnkvp7x744j2avvjijvzfzjb66z908";
        "aarch64-linux"  = "101jrv9syszssw038l90dl5iccgl1xsbp8kda7v4ffkjdr5wgrcp";
        "aarch64-darwin" = "0zqbd0nhjw47pirzc5wky9k3p8npxqqi5mzca1a6fbals0znwaah";
      };

      baseUrl = "https://github.com/superradcompany/microsandbox/releases/download/v${version}";

    in
    {
      packages = forEachSystem (system:
        let
          pkgs = nixpkgs.legacyPackages.${system};

          # ── agentd derivation ─────────────────────────────────────────
          # Static Linux/musl binary — the VM guest init process.
          # Always the same Linux binary regardless of host platform.
          agentd = pkgs.stdenv.mkDerivation {
            pname = "agentd";
            inherit version;

            src = pkgs.fetchurl {
              url = "${baseUrl}/agentd-${agentdArch.${system}}";
              sha256 = agentdHashes.${system};
            };

            dontUnpack = true;
            dontBuild = true;

            installPhase = ''
              runHook preInstall
              install -Dm755 $src $out/bin/agentd
              runHook postInstall
            '';
          };

          # ── libkrunfw derivation ───────────────────────────────────────
          # Shared library containing a compressed Linux kernel.
          # Loaded at runtime via dlopen — never linked at compile time.
          libkrunfw = let art = libkrunfwArtifact.${system}; in
          pkgs.stdenv.mkDerivation {
            pname = "libkrunfw";
            version = libkrunfwVersion;

            src = pkgs.fetchurl {
              url = "${baseUrl}/${art.url_file}";
              sha256 = libkrunfwHashes.${system};
            };

            dontUnpack = true;
            dontBuild = true;

            installPhase = ''
              runHook preInstall
              mkdir -p $out/lib
              install -m755 $src $out/lib/${art.install_name}
            '' + pkgs.lib.optionalString pkgs.stdenv.isLinux ''
              ln -sf ${art.install_name} $out/lib/${art.soname}
              ln -sf ${art.soname}        $out/lib/${art.base}
            '' + pkgs.lib.optionalString pkgs.stdenv.isDarwin ''
              ln -sf ${art.install_name} $out/lib/${art.base}
            '' + ''
              runHook postInstall
            '';
          };

          # ── msb derivation ────────────────────────────────────────────
          # The main CLI binary, built from source.
          msb = pkgs.rustPlatform.buildRustPackage {
            pname = "msb";
            inherit version;

            src = src;

            cargoLock = {
              lockFile = "${src}/Cargo.lock";
            };

            nativeBuildInputs = pkgs.lib.optionals pkgs.stdenv.isDarwin [
              pkgs.darwin.sigtool
            ];

            # libcap-ng is linked transitively by a -sys crate (Linux capabilities).
            # The upstream justfile lists libcap-ng-dev as a build dep. nixpkgs
            # renamed the attribute `libcap-ng` -> `libcap_ng`; it still provides
            # libcap-ng.so, which the linker (-lcap-ng) expects.
            buildInputs = pkgs.lib.optionals pkgs.stdenv.isLinux [
              pkgs.libcap_ng
            ];

            # Only build the CLI binary, not the entire workspace.
            cargoBuildFlags = [ "-p" "microsandbox-cli" ];

            buildNoDefaultFeatures = true;
            buildFeatures = [ "net" ];

            # agentd must exist at build/agentd relative to workspace root
            # so crates/filesystem/build.rs can embed it.
            #
            # The `microsandbox` library crate has a `prebuilt` feature (enabled
            # through workspace feature unification) whose build.rs tries to
            # download/install prebuilt binaries into ~/.microsandbox/. In the
            # Nix sandbox $HOME is read-only, so we:
            #   1. Point HOME at a writable temp dir
            #   2. Set CI=1 so it uses the local build/ path
            #   3. Stage dummy msb + real libkrunfw in build/ so the CI path
            #      succeeds and skips the download
            preBuild = ''
              export HOME=$(mktemp -d)
              export CI=1
              mkdir -p build
              ln -sf ${agentd}/bin/agentd build/agentd
              cp ${libkrunfw}/lib/libkrunfw.* build/ 2>/dev/null || true
              touch build/msb
            '';

            postInstall = ''
              # Merge libkrunfw into the msb output so rpath finds it.
              # .cargo/config.toml sets:
              #   Linux:  $ORIGIN/../lib
              #   macOS:  @executable_path/../lib
              # Both resolve to $out/lib when msb lives in $out/bin/.
              cp -r ${libkrunfw}/lib $out/lib
            '';

            # Codesign AFTER fixupPhase (which strips the binary,
            # removing any signature applied in postInstall).
            postFixup = pkgs.lib.optionalString pkgs.stdenv.isDarwin ''
              codesign \
                --entitlements ${src}/msb-entitlements.plist \
                --force -s - \
                $out/bin/msb
            '';

            # Tests require `dev_msb_candidates_from` which is gated behind
            # #[cfg(debug_assertions)] and not available in release mode.
            doCheck = false;
          };

        in
        {
          inherit agentd libkrunfw msb;
          default = msb;
        }
      );
    };
}
