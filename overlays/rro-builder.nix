{ pkgs, androidSdk }:

deviceProfile:
let
  inherit (pkgs) lib;
  codename = deviceProfile.device.codename;
  slugSafe = lib.replaceStrings [ "-" "." ] [ "_" "_" ] deviceProfile.slug;
  maxBrightness = toString (
    if deviceProfile.display.maxBrightness > 0 then deviceProfile.display.maxBrightness else 255
  );
  defaultBrightness = toString (
    if deviceProfile.display.maxBrightness > 0
    then builtins.div (deviceProfile.display.maxBrightness * 25) 100
    else 64
  );

  # Mapping standardise des boutons GPIO durcis detectes par hw-probe
  keyLines = lib.concatStringsSep "\n" (
    lib.filter (s: s != "") (map (k:
      if k == "key_sos" then "# GPIO key_sos -> touche programmable F1\nkey 249   F1"
      else if k == "key_talk" then "# GPIO key_talk (PTT) -> touche PTT / ASSIST\nkey 250   VOICE_ASSIST"
      else if k == "key_cam" then "# GPIO key_cam -> declencheur appareil photo\nkey 212   CAMERA"
      else if k == "key_torch" then "# GPIO key_torch -> touche programmable F2\nkey 251   F2"
      else ""
    ) deviceProfile.hardware.gpioKeys)
  );

  androidManifest = ''
    <?xml version="1.0" encoding="utf-8"?>
    <manifest xmlns:android="http://schemas.android.com/apk/res/android"
        package="org.nixfactory.overlay.${slugSafe}"
        android:versionCode="1"
        android:versionName="1.0">
        <application android:hasCode="false" />
        <overlay
            android:targetPackage="android"
            android:isStatic="true"
            android:priority="990"
            android:requiredSystemPropertyName="ro.product.vendor.device"
            android:requiredSystemPropertyValue="${codename}" />
    </manifest>
  '';

  configXml = ''
    <?xml version="1.0" encoding="utf-8"?>
    <resources>
        <!-- Calibre automatiquement depuis ${deviceProfile.slug}.nix -->
        <integer name="config_screenBrightnessSettingMinimum">1</integer>
        <integer name="config_screenBrightnessSettingMaximum">${maxBrightness}</integer>
        <integer name="config_screenBrightnessSettingDefault">${defaultBrightness}</integer>
        <bool name="config_automatic_brightness_available">true</bool>
        <bool name="config_enableAutoPowerModes">true</bool>
        <bool name="config_useDevInputEventForAudioJack">true</bool>
    </resources>
  '';
in
pkgs.stdenvNoCC.mkDerivation {
  pname = "rro-overlay-${deviceProfile.slug}";
  version = "0.1.0";
  dontUnpack = true;

  nativeBuildInputs = [
    pkgs.aapt
    pkgs.apksigner
    pkgs.jdk21_headless
  ];

  buildPhase = ''
    runHook preBuild
    mkdir -p work/res/values out_stage

    cat <<'XML' > work/AndroidManifest.xml
    ${androidManifest}
    XML

    cat <<'XML' > work/res/values/config.xml
    ${configXml}
    XML

    ANDROID_JAR="${androidSdk}/libexec/android-sdk/platforms/android-33/android.jar"
    ZIPALIGN="${androidSdk}/libexec/android-sdk/build-tools/34.0.0/zipalign"

    echo "[RRO] Compilation des ressources via aapt2..."
    aapt2 compile --dir work/res -o work/compiled.zip

    echo "[RRO] Link APK RRO contre android-33/android.jar..."
    aapt2 link \
      -I "$ANDROID_JAR" \
      --manifest work/AndroidManifest.xml \
      --min-sdk-version 30 \
      --target-sdk-version 33 \
      -0 arsc \
      -o work/unsigned.apk \
      work/compiled.zip

    if [ -x "$ZIPALIGN" ]; then
      echo "[RRO] Alignement 4 octets (resources.arsc) via zipalign..."
      "$ZIPALIGN" -f -p 4 work/unsigned.apk work/aligned.apk
    else
      cp work/unsigned.apk work/aligned.apk
    fi

    # Cle ephemere de test sandbox uniquement (pour la production, signer hors /nix/store via SOPS/AGE)
    keytool -genkeypair \
      -keystore work/sandbox-testkey.p12 \
      -storetype PKCS12 \
      -alias nixfactory \
      -keyalg RSA \
      -keysize 2048 \
      -validity 10000 \
      -storepass android \
      -keypass android \
      -dname "CN=NixFactorySandbox,OU=RRO,O=JMJ,C=FR" \
      >/dev/null 2>&1

    echo "[RRO] Signature APK v2/v3 via apksigner..."
    apksigner sign \
      --ks work/sandbox-testkey.p12 \
      --ks-pass pass:android \
      --key-pass pass:android \
      --out "out_stage/NixFactoryOverlay-${codename}.apk" \
      work/aligned.apk

    echo "[RRO] Verification empirique (apksigner verify + aapt2 dump)..."
    apksigner verify --verbose "out_stage/NixFactoryOverlay-${codename}.apk"
    aapt2 dump badging "out_stage/NixFactoryOverlay-${codename}.apk"
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/overlay" "$out/keylayout"
    cp "out_stage/NixFactoryOverlay-${codename}.apk" "$out/overlay/"

    cat <<'KL' > "$out/keylayout/nix-factory-${codename}.kl"
    # KeyLayout declaratif genere depuis ${deviceProfile.slug}.nix
    ${keyLines}
    KL
    runHook postInstall
  '';
}
