# Genere automatiquement par hw-probe (hardware-spec.v1) - Ne pas editer a la main
{
  schemaVersion = "hardware-spec.v1";
  slug = "crosscall-core-x5-l771";

  classification = {
    deviceClass = "A_GKI2_TREBLE";
    recommendedGsi = "arm64_bvN";
    gkiBranch = "android13-5.15";
    kmiGeneration = "8";
  };

  device = {
    manufacturer = "Crosscall";
    model = "Core-X5";
    codename = "L771";
    boardPlatform = "trinket";
    hardware = "qcom";
    socVendor = "QTI";
    socModel = "SM6125";
    abi = "arm64-v8a";
    rustTarget = "aarch64-unknown-linux-musl";
    androidRelease = "13";
    sdk = 33;
    firstApiLevel = 30;
    securityPatch = "2026-05-05";
    buildDisplay = "L1874T.6.05.04.FR00";
  };

  treble = {
    enabled = true;
    vndk = 33;
    abUpdate = true;
    virtualAB = true;
    dynamicPartitions = true;
    slotSuffix = "_a";
    hasSuper = true;
    hasInitBoot = true;
    hasVendorBoot = true;
    hasDtbo = true;
    systemFs = "ext4";
    userdataFs = "f2fs";
  };

  cpu = {
    count = 8;
    heterogeneous = true;
    little = {
      cpus = "0-3";
      maxFreqKhz = 1804800;
      capacity = 572;
    };
    big = {
      cpus = "4-7";
      maxFreqKhz = 2016000;
      capacity = 1024;
    };
  };

  kernel = {
    release = "5.15.170-android13-8-g9dcc0c181b48-ab143";
    memTotalKb = 3725164;
    swapTotalKb = 2097148;
    mglruSysfsPresent = false;
    kvmExposed = false;
  };

  display = {
    width = 720;
    height = 1440;
    density = 320;
    maxBrightness = 2047;
    backlights = [ "aw99703-bl" "panel0-backlight" ];
  };

  hardware = {
    i2cDrivers = [ "0-0036:aw99703-bl" "0-0058:aw87xxx_pa" "0-006b:sgm41512_chg" "1-0055:sitronix" "2-0022:fusb302" "2-0028:pn544" ];
    keyModules = [ "aw87xxx_dlkm" "fpc1020_platform_tee" "fusb302_whole" "icnss2" "msm_drm" "msm_kgsl" "nxp_nq330" "qcom_qpnp_qg" "qpnp_smb5_main" "radio_i2c_rtc6226_qca" "rmnet_wlan" "sgm41512_charger" "sgm_double_charger" "sitronix_touch" "sunwave_fp" "wcd937x_dlkm" "wcd937x_slave_dlkm" "wcd9xxx_dlkm" "wlan" "wlan_firmware_service" ];
    gpioKeys = [ "key_cam" "key_sos" "key_talk" "key_torch" "volume_up" ];
    activeIrqs = [ "1.fpc1020" "dp_display_isr" "fsc_interrupt_int_n" "pn544" "sgm_ext_otg_irq" "sgm_mag_chg_irq" "sgm_typec_chg_irq" "st1633i" "wcd937x" ];
    nfc = true;
    fingerprint = true;
    telephony = true;
    vulkan = true;
  };
}
