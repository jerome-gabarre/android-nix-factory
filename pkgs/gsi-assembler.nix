{ pkgs }:

{
  deviceProfile,
  turboDaemon,
  rroOverlay,
  upstreamGsi ? null,
}:
let
  codename = deviceProfile.device.codename;
  apkName = "NixFactoryOverlay-${codename}.apk";
  klName = "nix-factory-${codename}.kl";
  modeLabel = if upstreamGsi == null then "sandbox-synthetic" else "upstream-gsi";

  initRc = ''
    # Genere declarativement par android-nix-factory pour ${deviceProfile.slug}
    service nix_android_turbo /system/bin/android-turbo-daemon --once
        class late_start
        user root
        group root
        oneshot
        seclabel u:r:su:s0

    on property:sys.boot_completed=1
        start nix_android_turbo
  '';

  manifestJson = builtins.toJSON {
    factory = "android-nix-factory";
    assembly_mode = modeLabel;
    slug = deviceProfile.slug;
    codename = codename;
    device_class = deviceProfile.classification.deviceClass;
    recommended_gsi = deviceProfile.classification.recommendedGsi;
    rust_target = deviceProfile.device.rustTarget;
    selinux_context = "u:object_r:system_file:s0";
    injected_artifacts = [
      { path = "/system/bin/android-turbo-daemon"; mode = "0755"; context = "u:object_r:system_file:s0"; }
      { path = "/system/etc/init/nix-android-turbo.rc"; mode = "0644"; context = "u:object_r:system_file:s0"; }
      { path = "/system/product/overlay/${apkName}"; mode = "0644"; context = "u:object_r:system_file:s0"; }
      { path = "/system/usr/keylayout/${klName}"; mode = "0644"; context = "u:object_r:system_file:s0"; }
      { path = "/system/etc/nix-factory-manifest.json"; mode = "0644"; context = "u:object_r:system_file:s0"; }
    ];
  };
in
pkgs.stdenvNoCC.mkDerivation {
  pname = "gsi-${modeLabel}-${deviceProfile.slug}";
  version = "0.2.0";
  dontUnpack = true;

  nativeBuildInputs = [
    pkgs.e2fsprogs
    pkgs.xz
    pkgs.diffutils
  ];

  buildPhase = ''
    runHook preBuild
    mkdir -p work stage_base/system/bin stage_base/system/etc/init \
             stage_base/system/product/overlay stage_base/system/usr/keylayout \
             inject

    # Contexte SELinux NUL-termine conforme aux xattrs ext4 du noyau Linux/Android
    printf 'u:object_r:system_file:s0\0' > work/ctx_system_file.bin

    install -Dm755 "${turboDaemon}/bin/android-turbo-daemon" inject/android-turbo-daemon
    cat <<'RC' > inject/nix-android-turbo.rc
    ${initRc}
    RC
    chmod 644 inject/nix-android-turbo.rc

    install -Dm644 "${rroOverlay}/overlay/${apkName}" "inject/${apkName}"
    install -Dm644 "${rroOverlay}/keylayout/${klName}" "inject/${klName}"

    cat <<'JSON' > inject/nix-factory-manifest.json
    ${manifestJson}
    JSON
    chmod 644 inject/nix-factory-manifest.json

    ${if upstreamGsi == null then ''
      echo "[GSI-SANDBOX] Creation image ext4 synthetique (32 Mio, inodes 256 octets pour xattrs SELinux)..."
      cat <<'PROP' > stage_base/system/build.prop
      ro.system.build.type=userdebug
      ro.treble.enabled=true
      PROP
      truncate -s 32M work/system.img
      mke2fs -q -t ext4 -I 256 -L system -d stage_base work/system.img
    '' else ''
      echo "[GSI-UPSTREAM] Preparation de l'image GSI amont..."
      case "${upstreamGsi}" in
        *.xz) xz -dc "${upstreamGsi}" > work/system.img ;;
        *)    cp "${upstreamGsi}" work/system.img ;;
      esac
      chmod 644 work/system.img
      truncate -s +128M work/system.img
      e2fsck -fy work/system.img || true
      resize2fs work/system.img
    ''}

    echo "[GSI] Injection declarative rootless (fichiers + modes + uid/gid 0 + security.selinux)..."
    cat <<'DBG' > work/inject.debugfs
    mkdir /system
    mkdir /system/bin
    mkdir /system/etc
    mkdir /system/etc/init
    mkdir /system/product
    mkdir /system/product/overlay
    mkdir /system/usr
    mkdir /system/usr/keylayout
    ea_set -f work/ctx_system_file.bin /system security.selinux
    ea_set -f work/ctx_system_file.bin /system/bin security.selinux
    ea_set -f work/ctx_system_file.bin /system/etc security.selinux
    ea_set -f work/ctx_system_file.bin /system/etc/init security.selinux
    ea_set -f work/ctx_system_file.bin /system/product security.selinux
    ea_set -f work/ctx_system_file.bin /system/product/overlay security.selinux
    ea_set -f work/ctx_system_file.bin /system/usr security.selinux
    ea_set -f work/ctx_system_file.bin /system/usr/keylayout security.selinux
    rm /system/bin/android-turbo-daemon
    write inject/android-turbo-daemon /system/bin/android-turbo-daemon
    sif /system/bin/android-turbo-daemon mode 0100755
    sif /system/bin/android-turbo-daemon uid 0
    sif /system/bin/android-turbo-daemon gid 0
    ea_set -f work/ctx_system_file.bin /system/bin/android-turbo-daemon security.selinux
    rm /system/etc/init/nix-android-turbo.rc
    write inject/nix-android-turbo.rc /system/etc/init/nix-android-turbo.rc
    sif /system/etc/init/nix-android-turbo.rc mode 0100644
    sif /system/etc/init/nix-android-turbo.rc uid 0
    sif /system/etc/init/nix-android-turbo.rc gid 0
    ea_set -f work/ctx_system_file.bin /system/etc/init/nix-android-turbo.rc security.selinux
    rm /system/product/overlay/${apkName}
    write inject/${apkName} /system/product/overlay/${apkName}
    sif /system/product/overlay/${apkName} mode 0100644
    sif /system/product/overlay/${apkName} uid 0
    sif /system/product/overlay/${apkName} gid 0
    ea_set -f work/ctx_system_file.bin /system/product/overlay/${apkName} security.selinux
    rm /system/usr/keylayout/${klName}
    write inject/${klName} /system/usr/keylayout/${klName}
    sif /system/usr/keylayout/${klName} mode 0100644
    sif /system/usr/keylayout/${klName} uid 0
    sif /system/usr/keylayout/${klName} gid 0
    ea_set -f work/ctx_system_file.bin /system/usr/keylayout/${klName} security.selinux
    rm /system/etc/nix-factory-manifest.json
    write inject/nix-factory-manifest.json /system/etc/nix-factory-manifest.json
    sif /system/etc/nix-factory-manifest.json mode 0100644
    sif /system/etc/nix-factory-manifest.json uid 0
    sif /system/etc/nix-factory-manifest.json gid 0
    ea_set -f work/ctx_system_file.bin /system/etc/nix-factory-manifest.json security.selinux
    DBG

    debugfs -w -f work/inject.debugfs work/system.img >/dev/null 2>&1 || true

    echo "[GSI-CHECK] 1/3 Integrite ext4 (e2fsck -fn)..."
    e2fsck -fn work/system.img

    echo "[GSI-CHECK] 2/3 & 3/3 Controle strict Type + Mode + UID/GID 0 + SELinux xattr (octet par octet)..."
    verify_artifact() {
      local target="$1"
      local exp_mode="$2"
      local stat_out
      stat_out="$(debugfs -R "stat $target" work/system.img 2>&1)"

      echo "$stat_out" | grep -q "Type: regular" || {
        echo "[ERREUR] Type non regulier ou absent : $target" >&2
        echo "$stat_out" >&2
        exit 1
      }
      echo "$stat_out" | grep -qE "Mode:[[:space:]]+$exp_mode" || {
        echo "[ERREUR] Mode attendu $exp_mode non respecte sur $target" >&2
        echo "$stat_out" >&2
        exit 1
      }
      echo "$stat_out" | grep -qE "User:[[:space:]]+0[[:space:]]+Group:[[:space:]]+0" || {
        echo "[ERREUR] Proprietaire attendu 0:0 non respecte sur $target" >&2
        echo "$stat_out" >&2
        exit 1
      }

      rm -f work/got_ctx.bin
      debugfs -R "ea_get -f work/got_ctx.bin $target security.selinux" work/system.img >/dev/null 2>&1
      cmp -s work/ctx_system_file.bin work/got_ctx.bin || {
        echo "[ERREUR] Label SELinux security.selinux absent ou corrompu sur $target" >&2
        exit 1
      }
      echo "  [OK] $target (mode=$exp_mode uid=0:0 selinux=u:object_r:system_file:s0 $(echo "$stat_out" | grep -oE 'Size: [0-9]+' | head -n 1))"
    }

    verify_artifact "/system/bin/android-turbo-daemon" "0755"
    verify_artifact "/system/etc/init/nix-android-turbo.rc" "0644"
    verify_artifact "/system/product/overlay/${apkName}" "0644"
    verify_artifact "/system/usr/keylayout/${klName}" "0644"
    verify_artifact "/system/etc/nix-factory-manifest.json" "0644"
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    cp work/system.img "$out/system-${deviceProfile.slug}.img"
    cp inject/nix-factory-manifest.json "$out/manifest.json"
    runHook postInstall
  '';
}
