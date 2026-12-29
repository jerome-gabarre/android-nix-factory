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
          overlays = [ rust-overlay.overlays.default ];
        };

        rustToolchain = pkgs.rust-bin.stable.latest.minimal.override {
          targets = [
            "aarch64-unknown-linux-musl"
            "armv7-unknown-linux-musleabihf"
          ];
        };

        pkgsAarch64Musl = pkgs.pkgsCross.aarch64-multiplatform-musl;
        pkgsArmv7Musl = import nixpkgs {
          inherit system;
          crossSystem = {
            config = "armv7l-unknown-linux-musleabihf";
          };
        };

        mkHwProbeStatic = { name, rustTarget, crossCc }:
          pkgs.stdenvNoCC.mkDerivation {
            pname = name;
            version = "0.1.0";
            src = ./pkgs/hw-probe;
            nativeBuildInputs = [ rustToolchain crossCc ];

            buildPhase = ''
              runHook preBuild
              rustc \
                --edition 2021 \
                --crate-name hw_probe \
                --target ${rustTarget} \
                -C linker=${crossCc}/bin/${crossCc.targetPrefix}cc \
                -C target-feature=+crt-static \
                -C opt-level=3 \
                -C lto=fat \
                -C codegen-units=1 \
                -C panic=abort \
                -C strip=symbols \
                src/main.rs -o hw-probe
              runHook postBuild
            '';

            installPhase = ''
              runHook preInstall
              install -Dm755 hw-probe "$out/bin/hw-probe"
              runHook postInstall
            '';
          };

        hwProbeAarch64 = mkHwProbeStatic {
          name = "hw-probe-aarch64";
          rustTarget = "aarch64-unknown-linux-musl";
          crossCc = pkgsAarch64Musl.stdenv.cc;
        };

        hwProbeArmv7 = mkHwProbeStatic {
          name = "hw-probe-armv7";
          rustTarget = "armv7-unknown-linux-musleabihf";
          crossCc = pkgsArmv7Musl.stdenv.cc;
        };

        hwProbeHost = pkgs.stdenv.mkDerivation {
          pname = "hw-probe-host";
          version = "0.1.0";
          src = ./pkgs/hw-probe;
          nativeBuildInputs = [ rustToolchain ];
          buildPhase = ''
            rustc --edition 2021 -O -C strip=symbols src/main.rs -o hw-probe
          '';
          installPhase = ''
            install -Dm755 hw-probe "$out/bin/hw-probe"
          '';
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
              adb devices -l >&2
              exit 1
            fi

            ABI="$(adb shell getprop ro.product.cpu.abi 2>/dev/null | tr -d '\r\n')"
            case "$ABI" in
              arm64-v8a)
                BIN="${hwProbeAarch64}/bin/hw-probe"
                ;;
              armeabi-v7a|armeabi)
                BIN="${hwProbeArmv7}/bin/hw-probe"
                ;;
              *)
                echo "[ERREUR] Architecture ABI non supportee : '$ABI'" >&2
                exit 1
                ;;
            esac

            REMOTE_DIR="/data/local/tmp/hw_probe_run"
            [ "$STATE" = "recovery" ] && REMOTE_DIR="/tmp/hw_probe_run"

            cleanup() {
              adb shell "rm -rf '$REMOTE_DIR'" >/dev/null 2>&1 || true
            }
            trap cleanup EXIT

            echo "[1/4] Injection binaire statique Rust ($ABI) -> $REMOTE_DIR/hw-probe (lecture seule OS)"
            adb shell "rm -rf '$REMOTE_DIR' && mkdir -p '$REMOTE_DIR'"
            adb push "$BIN" "$REMOTE_DIR/hw-probe" >/dev/null
            adb shell "chmod 755 '$REMOTE_DIR/hw-probe'"

            echo "[2/4] Execution parallele de la sonde sur l'appareil..."
            SLUG="$(adb shell "'$REMOTE_DIR/hw-probe' --out-dir '$REMOTE_DIR/out' --print-slug" | tr -d '\r\n')"
            [ -z "$SLUG" ] && SLUG="unknown-android"

            TARGET_DIR="$OUT_ROOT/$SLUG"
            mkdir -p "$TARGET_DIR"

            echo "[3/4] Recuperation de hardware-spec.v1.json et $SLUG.nix..."
            adb pull "$REMOTE_DIR/out/hardware-spec.v1.json" "$TARGET_DIR/hardware-spec.v1.json" >/dev/null
            adb pull "$REMOTE_DIR/out/device-profile.nix" "$TARGET_DIR/$SLUG.nix" >/dev/null

            echo "[4/4] Validation syntaxique Nix du profil genere..."
            nix-instantiate --parse "$TARGET_DIR/$SLUG.nix" >/dev/null

            echo "[OK] Artefacts generes :"
            echo "  * JSON IR    : $TARGET_DIR/hardware-spec.v1.json"
            echo "  * Profil Nix : $TARGET_DIR/$SLUG.nix"
          '';
        };
      in
      {
        packages = {
          default = hwProbeAarch64;
          hw-probe-aarch64 = hwProbeAarch64;
          hw-probe-armv7 = hwProbeArmv7;
          hw-probe-host = hwProbeHost;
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
            jq
            e2fsprogs
            dtc
          ];
        };
      }
    );
}