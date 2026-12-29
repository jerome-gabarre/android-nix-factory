{
  description = "android-nix-factory - Brique 1 : Sonde Rust statique hw-probe (IR JSON + profil .nix)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, flake-utils, rust-overlay }:
    flake-utils.lib.eachSystem [ "x86_64-linux" "aarch64-linux" ] (system:
      let
        pkgs = import nixpkgs {
          inherit system;
          config = {
            allowUnfree = true;
            android_sdk.accept_license = true;
          };
          overlays = [ rust-overlay.overlays.default ];
        };
        inherit (pkgs) lib;

        rustToolchain = pkgs.rust-bin.stable.latest.minimal.override {
          targets = [
            "aarch64-unknown-linux-musl"
            "armv7-unknown-linux-musleabihf"
          ];
        };

        mkRustStaticBin = { name, binName, src, rustTarget }:
          pkgs.stdenvNoCC.mkDerivation {
            pname = name;
            version = "0.2.0";
            inherit src;
            nativeBuildInputs = [ rustToolchain pkgs.lld ];

            buildPhase = ''
              runHook preBuild
              rustc \
                --edition 2021 \
                --crate-name ${builtins.replaceStrings [ "-" ] [ "_" ] binName} \
                --target ${rustTarget} \
                -C linker=${pkgs.lld}/bin/ld.lld \
                -C linker-flavor=ld.lld \
                -C link-self-contained=yes \
                -C target-feature=+crt-static \
                -C opt-level=3 \
                -C lto=fat \
                -C codegen-units=1 \
                -C panic=abort \
                -C strip=symbols \
                src/main.rs -o ${binName}
              runHook postBuild
            '';

            installPhase = ''
              runHook preInstall
              install -Dm755 ${binName} "$out/bin/${binName}"
              runHook postInstall
            '';
          };

        mkRustHostBin = { name, binName, src }:
          pkgs.stdenv.mkDerivation {
            pname = name;
            version = "0.2.0";
            inherit src;
            nativeBuildInputs = [ rustToolchain ];
            buildPhase = ''
              rustc --edition 2021 -O -C strip=symbols src/main.rs -o ${binName}
            '';
            installPhase = ''
              install -Dm755 ${binName} "$out/bin/${binName}"
            '';
          };

        # --- BRIQUE 1 : Sonde statique hw-probe ---
        hwProbeAarch64 = mkRustStaticBin {
          name = "hw-probe-aarch64";
          binName = "hw-probe";
          src = ./pkgs/hw-probe;
          rustTarget = "aarch64-unknown-linux-musl";
        };
        hwProbeArmv7 = mkRustStaticBin {
          name = "hw-probe-armv7";
          binName = "hw-probe";
          src = ./pkgs/hw-probe;
          rustTarget = "armv7-unknown-linux-musleabihf";
        };
        hwProbeHost = mkRustHostBin {
          name = "hw-probe-host";
          binName = "hw-probe";
          src = ./pkgs/hw-probe;
        };

        probeDeviceApp = pkgs.writeShellApplication {
          name = "probe-device";
          runtimeInputs = [ pkgs.android-tools pkgs.coreutils pkgs.gnused pkgs.nix ];
          text = ''
            set -euo pipefail
            OUT_ROOT="''${1:-./devices}"
            mkdir -p "$OUT_ROOT"
            adb start-server >/dev/null
            STATE="$(adb get-state 2>/dev/null || true)"
            if [ "$STATE" != "device" ] && [ "$STATE" != "recovery" ]; then
              echo "[ERREUR] Aucun appareil Android en etat 'device' ou 'recovery'." >&2
              exit 1
            fi
            ABI="$(adb shell getprop ro.product.cpu.abi 2>/dev/null | tr -d '\r\n')"
            case "$ABI" in
              arm64-v8a) BIN="${hwProbeAarch64}/bin/hw-probe" ;;
              armeabi-v7a|armeabi) BIN="${hwProbeArmv7}/bin/hw-probe" ;;
              *) echo "[ERREUR] ABI non supportee : '$ABI'" >&2; exit 1 ;;
            esac
            REMOTE_DIR="/data/local/tmp/hw_probe_run"
            [ "$STATE" = "recovery" ] && REMOTE_DIR="/tmp/hw_probe_run"
            cleanup() { adb shell "rm -rf '$REMOTE_DIR'" >/dev/null 2>&1 || true; }
            trap cleanup EXIT
            adb shell "rm -rf '$REMOTE_DIR' && mkdir -p '$REMOTE_DIR'"
            adb push "$BIN" "$REMOTE_DIR/hw-probe" >/dev/null
            adb shell "chmod 755 '$REMOTE_DIR/hw-probe'"
            SLUG="$(adb shell "'$REMOTE_DIR/hw-probe' --out-dir '$REMOTE_DIR/out' --print-slug" | tr -d '\r\n')"
            [ -z "$SLUG" ] && SLUG="unknown-android"
            mkdir -p "$OUT_ROOT/$SLUG"
            adb pull "$REMOTE_DIR/out/hardware-spec.v1.json" "$OUT_ROOT/$SLUG/hardware-spec.v1.json" >/dev/null
            adb pull "$REMOTE_DIR/out/device-profile.nix" "$OUT_ROOT/$SLUG/$SLUG.nix" >/dev/null
            nix-instantiate --parse "$OUT_ROOT/$SLUG/$SLUG.nix" >/dev/null
            echo "[OK] $OUT_ROOT/$SLUG/$SLUG.nix"
          '';
        };

        # --- BRIQUE 2 : Demon Rust + RRO + Assembleur GSI SELinux ---
        hwDaemonAarch64 = mkRustStaticBin {
          name = "hw-daemon-aarch64";
          binName = "android-turbo-daemon";
          src = ./pkgs/hw-daemon-rs;
          rustTarget = "aarch64-unknown-linux-musl";
        };
        hwDaemonArmv7 = mkRustStaticBin {
          name = "hw-daemon-armv7";
          binName = "android-turbo-daemon";
          src = ./pkgs/hw-daemon-rs;
          rustTarget = "armv7-unknown-linux-musleabihf";
        };
        hwDaemonHost = mkRustHostBin {
          name = "hw-daemon-host";
          binName = "android-turbo-daemon";
          src = ./pkgs/hw-daemon-rs;
        };

        androidComposition = pkgs.androidenv.composeAndroidPackages {
          platformVersions = [ "33" ];
          buildToolsVersions = [ "34.0.0" ];
          includeCmake = false;
          includeEmulator = false;
          includeSystemImages = false;
          includeNDK = false;
          includeSources = false;
        };

        mkRroOverlay = import ./overlays/rro-builder.nix {
          inherit pkgs;
          androidSdk = androidComposition.androidsdk;
        };

      in
      {
        packages = {
          default = hwProbeAarch64;
          hw-probe-aarch64 = hwProbeAarch64;
          hw-probe-armv7 = hwProbeArmv7;
          hw-probe-host = hwProbeHost;
          hw-daemon-aarch64 = hwDaemonAarch64;
          hw-daemon-armv7 = hwDaemonArmv7;
          hw-daemon-host = hwDaemonHost;
          probe-device = probeDeviceApp;
        };

        apps.probe-device = {
          type = "app";
          program = "${probeDeviceApp}/bin/probe-device";
        };


        devShells.default = pkgs.mkShell {
          packages = with pkgs; [
            rustToolchain
            rust-analyzer
            android-tools
            aapt
            apksigner
            jq
            e2fsprogs
            dtc
          ];
        };
      }
    );
}
