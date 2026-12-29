# android-nix-factory

Usine de build 100 % déclarative (**Nix Flakes** + **Rust statique `musl`**) pour l'introspection matérielle, l'optimisation bas niveau et l'assemblage reproductible d'images **Android Project Treble (GSI)** et noyaux **GKI 2.0**, sans recompilation complète d'AOSP.

## Pipeline
1. **Introspection (`hw-probe`)** : binaire Rust statique (`aarch64` / `armv7`, zéro dépendance) générant un contrat matériel neutre `hardware-spec.v1.json` et un profil Nix auto-découvert `devices/<slug>/<slug>.nix`.
2. **Adaptation matérielle (`rro-builder.nix` & `hw-daemon-rs`)** : compilation/signature d'overlays RRO (`aapt2`/`zipalign`/`apksigner`), mapping boutons GPIO (`.kl`) et démon système Rust idempotent (MGLRU, ZRAM, `cpuset` big.LITTLE).
3. **Assemblage (`gsi-assembler.nix`)** : injection rootless dans une image `system.img` (`ext4` via `debugfs`) avec permissions POSIX, `uid/gid 0`, attributs étendus SELinux (`security.selinux`) et contrôle d'intégrité automatisé (`nix flake check`).
