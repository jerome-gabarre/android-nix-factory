{
  description = "android-nix-factory - Usine declarative multi-appareils (hw-probe + RRO + Demon Rust + GSI SELinux)";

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

        mkGsiImage = import ./pkgs/gsi-assembler.nix { inherit pkgs; };
        gsiSources = import ./pkgs/gsi-sources.nix { inherit pkgs; };

        # --- AUTO-DECOUVERTE DYNAMIQUE DE devices/<slug>/<slug>.nix ---
        rawDeviceEntries = if builtins.pathExists ./devices then builtins.readDir ./devices else { };
        validDeviceDirs = lib.filterAttrs (
          name: kind: kind == "directory" && builtins.pathExists (./devices + "/${name}/${name}.nix")
        ) rawDeviceEntries;

        deviceProfiles = lib.mapAttrs (
          name: _: import (./devices + "/${name}/${name}.nix")
        ) validDeviceDirs;

        mkDeviceTargets = slug: profile:
          let
            isTreble = profile.treble.enabled or false;
            daemon = if (profile.device.abi or "") == "arm64-v8a" then hwDaemonAarch64 else hwDaemonArmv7;
            rro = mkRroOverlay profile;
            gsiSandbox = mkGsiImage {
              deviceProfile = profile;
              turboDaemon = daemon;
              rroOverlay = rro;
              upstreamGsi = null;
            };
            gsiVariant = profile.classification.recommendedGsi or "none";
            hasUpstream = builtins.hasAttr gsiVariant gsiSources;
            gsiUpstream = mkGsiImage {
              deviceProfile = profile;
              turboDaemon = daemon;
              rroOverlay = rro;
              upstreamGsi = gsiSources.${gsiVariant};
            };
          in
          {
            packages = lib.optionalAttrs isTreble (
              {
                "${slug}-rro" = rro;
                "${slug}-gsi-sandbox" = gsiSandbox;
              }
              // lib.optionalAttrs hasUpstream {
                "${slug}-gsi-upstream" = gsiUpstream;
              }
            );
            checks = lib.optionalAttrs isTreble {
              "${slug}-rro-check" = rro;
              "${slug}-gsi-sandbox-check" = gsiSandbox;
            };
          };

        discoveredPackages = lib.concatMapAttrs (slug: prof: (mkDeviceTargets slug prof).packages) deviceProfiles;
        discoveredChecks = lib.concatMapAttrs (slug: prof: (mkDeviceTargets slug prof).checks) deviceProfiles;

        sandboxKeys = lib.filter (k: lib.hasSuffix "-gsi-sandbox" k) (builtins.attrNames discoveredPackages);
        defaultPackage =
          if sandboxKeys != [ ] then discoveredPackages.${builtins.head sandboxKeys} else hwProbeAarch64;
      in
      {
        packages = {
          default = defaultPackage;
          hw-probe-aarch64 = hwProbeAarch64;
          hw-probe-armv7 = hwProbeArmv7;
          hw-probe-host = hwProbeHost;
          hw-daemon-aarch64 = hwDaemonAarch64;
          hw-daemon-armv7 = hwDaemonArmv7;
          hw-daemon-host = hwDaemonHost;
          probe-device = probeDeviceApp;
        } // discoveredPackages;

        apps.probe-device = {
          type = "app";
          program = "${probeDeviceApp}/bin/probe-device";
        };

        checks = {
          daemon-dry-run = pkgs.runCommand "check-daemon-dry-run" {
            nativeBuildInputs = [ pkgs.jq ];
          } ''
            OUT="$(${hwDaemonHost}/bin/android-turbo-daemon --dry-run)"
            echo "$OUT"
            echo "$OUT" | jq -e '.dry_run == true and .daemon == "android-turbo-daemon"' >/dev/null
            touch "$out"
          '';

          # Test d'integration reel en sandbox avec topologie big.LITTLE simulee (modele Core-X5)
          daemon-topology-sim = pkgs.runCommand "check-daemon-topology-sim" {
            nativeBuildInputs = [ pkgs.jq ];
          } ''
            ROOT="$PWD/fake_sys"
            mkdir -p \
              "$ROOT/sys/kernel/mm/lru_gen" \
              "$ROOT/proc/sys/vm" \
              "$ROOT/dev/cpuset/background" \
              "$ROOT/dev/cpuset/system-background" \
              "$ROOT/dev/cpuset/top-app"

            for c in 0 1 2 3; do
              mkdir -p "$ROOT/sys/devices/system/cpu/cpu$c/cpufreq"
              echo 572 > "$ROOT/sys/devices/system/cpu/cpu$c/cpu_capacity"
              echo 1804800 > "$ROOT/sys/devices/system/cpu/cpu$c/cpufreq/cpuinfo_max_freq"
            done
            for c in 4 5 6 7; do
              mkdir -p "$ROOT/sys/devices/system/cpu/cpu$c/cpufreq"
              echo 1024 > "$ROOT/sys/devices/system/cpu/cpu$c/cpu_capacity"
              echo 2016000 > "$ROOT/sys/devices/system/cpu/cpu$c/cpufreq/cpuinfo_max_freq"
            done

            printf 'MemTotal:        3725164 kB\n' > "$ROOT/proc/meminfo"
            echo n > "$ROOT/sys/kernel/mm/lru_gen/enabled"
            echo 0 > "$ROOT/sys/kernel/mm/lru_gen/min_ttl_ms"
            echo 60 > "$ROOT/proc/sys/vm/swappiness"
            echo 3 > "$ROOT/proc/sys/vm/page-cluster"
            echo 100 > "$ROOT/proc/sys/vm/vfs_cache_pressure"
            echo "0-7" > "$ROOT/dev/cpuset/background/cpus"
            echo "0-7" > "$ROOT/dev/cpuset/system-background/cpus"
            echo "0-3" > "$ROOT/dev/cpuset/top-app/cpus"

            OUT="$(${hwDaemonHost}/bin/android-turbo-daemon --once --sysfs-root "$ROOT")"
            echo "$OUT"
            echo "$OUT" | jq -e '
              .topology.little == "0-3" and
              .topology.big == "4-7" and
              .topology.all == "0-7" and
              .actions.mglru_enabled == "ok(y)" and
              .actions.vm_swappiness == "ok(100)" and
              .actions.cpuset_background == "ok(0-3)" and
              .actions.cpuset_top_app == "ok(0-7)"
            ' >/dev/null

            # Second appel : verification d'idempotence (doit retourner unchanged)
            OUT2="$(${hwDaemonHost}/bin/android-turbo-daemon --once --sysfs-root "$ROOT")"
            echo "$OUT2" | jq -e '.actions.mglru_enabled == "unchanged(y)" and .actions.cpuset_background == "unchanged(0-3)"' >/dev/null

            touch "$out"
          '';
        } // discoveredChecks;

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
