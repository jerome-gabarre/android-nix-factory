use std::collections::BTreeMap;
use std::env;
use std::fs;
use std::path::Path;
use std::process::Command;
use std::thread;

#[derive(Default)]
struct CpuCluster {
    cpus: Vec<u32>,
    max_freq_khz: u64,
    capacity: u64,
    l1d: String,
    l2: String,
}

#[derive(Default)]
struct CpuInfo {
    count: usize,
    features: String,
    little: CpuCluster,
    big: CpuCluster,
    is_heterogeneous: bool,
}

#[derive(Default)]
struct KernelMemInfo {
    uid: u32,
    kernel_release: String,
    mem_total_kb: u64,
    mem_avail_kb: u64,
    swap_total_kb: u64,
    swap_free_kb: u64,
    mglru_sysfs_present: bool,
    mglru_enabled: String,
    kvm_exposed: bool,
    config_gz_readable: bool,
    fdt_readable: bool,
    devicetree_readable: bool,
    debugfs_readable: bool,
    soc_family: String,
    soc_machine: String,
    soc_id: String,
    soc_revision: String,
}

#[derive(Default)]
struct StorageInfo {
    block_devices: Vec<String>,
    userdata_fs: String,
    system_fs: String,
    by_name_count: usize,
    has_init_boot: bool,
    has_vendor_boot: bool,
    has_super: bool,
    has_dtbo: bool,
}

#[derive(Default)]
struct HardwareBusInfo {
    i2c_drivers: Vec<String>,
    soundwire_devices: Vec<String>,
    slimbus_devices: Vec<String>,
    backlights: Vec<String>,
    key_modules: Vec<String>,
    gpio_keys: Vec<String>,
    active_irqs: Vec<String>,
    modules_count: usize,
}

#[derive(Default)]
struct DisplayFeatureInfo {
    width: u32,
    height: u32,
    density: u32,
    refresh_hz: String,
    max_brightness: u32,
    gles_renderer: String,
    features_count: usize,
    has_nfc: bool,
    has_fingerprint: bool,
    has_telephony: bool,
    has_vulkan: bool,
}

#[derive(Default)]
struct OemBatteryInfo {
    present: bool,
    rated_mah: u64,
    cap_100_mah: u64,
    soh_pct: u64,
    total_charge: u64,
    total_discharge: u64,
    plugged_in: u64,
    crash_count: u64,
    panic_crash: u64,
}

struct HardwareSpec {
    slug: String,
    manufacturer: String,
    model: String,
    codename: String,
    board_platform: String,
    hardware: String,
    soc_vendor: String,
    soc_model: String,
    abi: String,
    rust_target: String,
    android_release: String,
    sdk: u32,
    first_api_level: u32,
    security_patch: String,
    build_display: String,
    build_fingerprint: String,
    treble_enabled: bool,
    vndk_version: u32,
    ab_update: bool,
    virtual_ab: bool,
    dynamic_partitions: bool,
    slot_suffix: String,
    flash_locked: String,
    verified_boot_state: String,
    oem_unlock_allowed: bool,
    fstab_suffix: String,
    device_class: String,
    recommended_gsi: String,
    gki_branch: String,
    kmi_generation: String,
    locked_probes: Vec<String>,
    cpu: CpuInfo,
    kmem: KernelMemInfo,
    storage: StorageInfo,
    buses: HardwareBusInfo,
    display: DisplayFeatureInfo,
    oem_batt: OemBatteryInfo,
}

fn read_trim(path: &str) -> String {
    fs::read_to_string(path)
        .map(|s| s.trim_matches(|c: char| c.is_whitespace() || c == '\0').to_string())
        .unwrap_or_default()
}

fn run_cmd(bin: &str, args: &[&str]) -> String {
    Command::new(bin)
        .args(args)
        .output()
        .map(|o| String::from_utf8_lossy(&o.stdout).into_owned())
        .unwrap_or_default()
}

fn parse_getprop() -> BTreeMap<String, String> {
    let raw = run_cmd("getprop", &[]);
    let mut map = BTreeMap::new();
    for line in raw.lines() {
        if let Some(rest) = line.strip_prefix('[') {
            if let Some((k, vpart)) = rest.split_once("]: [") {
                if let Some(v) = vpart.strip_suffix(']') {
                    map.insert(k.to_string(), v.to_string());
                }
            }
        }
    }
    map
}

fn prop<'a>(props: &'a BTreeMap<String, String>, key: &str) -> &'a str {
    props.get(key).map(|s| s.as_str()).unwrap_or("")
}

fn collect_cpu() -> CpuInfo {
    let mut info = CpuInfo::default();
    let mut cores: Vec<(u32, u64, u64, String, String)> = Vec::new();

    if let Ok(entries) = fs::read_dir("/sys/devices/system/cpu") {
        for entry in entries.flatten() {
            let fname = entry.file_name().to_string_lossy().into_owned();
            if let Some(num_str) = fname.strip_prefix("cpu") {
                if let Ok(id) = num_str.parse::<u32>() {
                    let base = format!("/sys/devices/system/cpu/cpu{id}");
                    let maxf = read_trim(&format!("{base}/cpufreq/cpuinfo_max_freq"))
                        .parse::<u64>()
                        .unwrap_or(0);
                    let cap = read_trim(&format!("{base}/cpu_capacity"))
                        .parse::<u64>()
                        .unwrap_or(0);
                    let l1d = read_trim(&format!("{base}/cache/index0/size"));
                    let l2 = read_trim(&format!("{base}/cache/index2/size"));
                    cores.push((id, maxf, cap, l1d, l2));
                }
            }
        }
    }
    cores.sort_by_key(|c| c.0);
    info.count = cores.len();

    let max_score = cores
        .iter()
        .map(|c| if c.2 > 0 { c.2 } else { c.1 })
        .max()
        .unwrap_or(0);
    let threshold = (max_score * 85) / 100;

    for (id, maxf, cap, l1d, l2) in &cores {
        let score = if *cap > 0 { *cap } else { *maxf };
        if max_score > 0 && score >= threshold {
            info.big.cpus.push(*id);
            if *maxf > info.big.max_freq_khz {
                info.big.max_freq_khz = *maxf;
            }
            if *cap > info.big.capacity {
                info.big.capacity = *cap;
            }
            if info.big.l1d.is_empty() && !l1d.is_empty() {
                info.big.l1d = l1d.clone();
            }
            if info.big.l2.is_empty() && !l2.is_empty() {
                info.big.l2 = l2.clone();
            }
        } else {
            info.little.cpus.push(*id);
            if *maxf > info.little.max_freq_khz {
                info.little.max_freq_khz = *maxf;
            }
            if *cap > info.little.capacity {
                info.little.capacity = *cap;
            }
            if info.little.l1d.is_empty() && !l1d.is_empty() {
                info.little.l1d = l1d.clone();
            }
            if info.little.l2.is_empty() && !l2.is_empty() {
                info.little.l2 = l2.clone();
            }
        }
    }

    info.is_heterogeneous = !info.little.cpus.is_empty() && !info.big.cpus.is_empty();
    if info.little.cpus.is_empty() && info.big.cpus.len() >= 2 {
        // Processeur homogene : repartition 50/50 pour garder le contrat little/big
        let mid = info.big.cpus.len() / 2;
        info.little.cpus = info.big.cpus.split_off(mid);
        info.little.max_freq_khz = info.big.max_freq_khz;
        info.little.capacity = info.big.capacity;
        info.little.l1d = info.big.l1d.clone();
        info.little.l2 = info.big.l2.clone();
    }

    if let Ok(cpuinfo) = fs::read_to_string("/proc/cpuinfo") {
        for line in cpuinfo.lines() {
            if let Some((_, rhs)) = line.split_once(':') {
                if line.starts_with("Features") || line.starts_with("flags") {
                    info.features = rhs.trim().to_string();
                    break;
                }
            }
        }
    }
    info
}

fn collect_kernel_mem() -> KernelMemInfo {
    let mut km = KernelMemInfo::default();

    if let Ok(status) = fs::read_to_string("/proc/self/status") {
        for line in status.lines() {
            if let Some(rest) = line.strip_prefix("Uid:") {
                if let Some(first) = rest.split_whitespace().next() {
                    km.uid = first.parse::<u32>().unwrap_or(2000);
                }
                break;
            }
        }
    }

    km.kernel_release = read_trim("/proc/sys/kernel/osrelease");
    if km.kernel_release.is_empty() {
        km.kernel_release = run_cmd("uname", &["-r"]).trim().to_string();
    }

    if let Ok(meminfo) = fs::read_to_string("/proc/meminfo") {
        for line in meminfo.lines() {
            let mut parts = line.split_whitespace();
            if let (Some(k), Some(v)) = (parts.next(), parts.next()) {
                let val = v.parse::<u64>().unwrap_or(0);
                match k {
                    "MemTotal:" => km.mem_total_kb = val,
                    "MemAvailable:" => km.mem_avail_kb = val,
                    "SwapTotal:" => km.swap_total_kb = val,
                    "SwapFree:" => km.swap_free_kb = val,
                    _ => {}
                }
            }
        }
    }

    let lru_path = "/sys/kernel/mm/lru_gen/enabled";
    km.mglru_sysfs_present = Path::new(lru_path).exists();
    km.mglru_enabled = read_trim(lru_path);

    km.kvm_exposed = Path::new("/dev/kvm").exists();
    km.config_gz_readable = fs::File::open("/proc/config.gz").is_ok();
    km.fdt_readable = fs::File::open("/sys/firmware/fdt").is_ok();
    km.devicetree_readable = fs::File::open("/sys/firmware/devicetree/base/compatible").is_ok()
        || fs::File::open("/proc/device-tree/compatible").is_ok();
    km.debugfs_readable = fs::read_dir("/sys/kernel/debug")
        .map(|mut d| d.next().is_some())
        .unwrap_or(false);

    km.soc_family = read_trim("/sys/devices/soc0/family");
    km.soc_machine = read_trim("/sys/devices/soc0/machine");
    km.soc_id = read_trim("/sys/devices/soc0/soc_id");
    km.soc_revision = read_trim("/sys/devices/soc0/revision");
    km
}

fn collect_storage() -> StorageInfo {
    let mut st = StorageInfo::default();
    if let Ok(entries) = fs::read_dir("/sys/block") {
        for e in entries.flatten() {
            let name = e.file_name().to_string_lossy().into_owned();
            if name.starts_with("mmcblk") || name.starts_with("sd") || name.starts_with("nvme") {
                st.block_devices.push(name);
            }
        }
    }
    st.block_devices.sort();

    for dir in [
        "/dev/block/by-name",
        "/dev/block/bootdevice/by-name",
    ] {
        if let Ok(entries) = fs::read_dir(dir) {
            let mut count = 0;
            for e in entries.flatten() {
                count += 1;
                let n = e.file_name().to_string_lossy().into_owned();
                if n.starts_with("init_boot") {
                    st.has_init_boot = true;
                } else if n.starts_with("vendor_boot") {
                    st.has_vendor_boot = true;
                } else if n == "super" {
                    st.has_super = true;
                } else if n.starts_with("dtbo") {
                    st.has_dtbo = true;
                }
            }
            if count > 0 {
                st.by_name_count = count;
                break;
            }
        }
    }

    if let Ok(mounts) = fs::read_to_string("/proc/mounts") {
        for line in mounts.lines() {
            let p: Vec<&str> = line.split_whitespace().collect();
            if p.len() >= 3 {
                if p[1] == "/" && st.system_fs.is_empty() {
                    st.system_fs = p[2].to_string();
                } else if p[1] == "/data" && st.userdata_fs.is_empty() {
                    st.userdata_fs = p[2].to_string();
                }
            }
        }
    }
    st
}

fn collect_buses() -> HardwareBusInfo {
    let mut b = HardwareBusInfo::default();

    if let Ok(entries) = fs::read_dir("/sys/bus/i2c/devices") {
        for e in entries.flatten() {
            let dev = e.file_name().to_string_lossy().into_owned();
            let drv_link = e.path().join("driver");
            if let Ok(target) = fs::read_link(&drv_link) {
                if let Some(dname) = target.file_name() {
                    b.i2c_drivers
                        .push(format!("{dev}:{}", dname.to_string_lossy()));
                }
            }
        }
    }
    b.i2c_drivers.sort();

    for (path, dest) in [
        ("/sys/bus/soundwire/devices", &mut b.soundwire_devices),
        ("/sys/bus/slimbus/devices", &mut b.slimbus_devices),
        ("/sys/class/backlight", &mut b.backlights),
    ] {
        if let Ok(entries) = fs::read_dir(path) {
            for e in entries.flatten() {
                dest.push(e.file_name().to_string_lossy().into_owned());
            }
            dest.sort();
        }
    }

    let mod_patterns = [
        "sitronix", "goodix", "synaptics", "fpc1020", "sunwave", "nxp_", "pn544",
        "radio_", "wcd9", "aw87", "aw99", "sgm4", "sgm_double", "fusb302",
        "qpnp_smb", "qcom_qpnp_qg", "wlan", "icnss", "msm_drm", "msm_kgsl",
    ];
    if let Ok(mods) = fs::read_to_string("/proc/modules") {
        for line in mods.lines() {
            b.modules_count += 1;
            if let Some(mname) = line.split_whitespace().next() {
                let low = mname.to_ascii_lowercase();
                if mod_patterns.iter().any(|pat| low.contains(pat)) {
                    b.key_modules.push(mname.to_string());
                }
            }
        }
    }
    b.key_modules.sort();

    if let Ok(irqs) = fs::read_to_string("/proc/interrupts") {
        for line in irqs.lines() {
            if let Some(last) = line.split_whitespace().last() {
                let low = last.to_ascii_lowercase();
                if low.starts_with("key_") || low == "volume_up" || low == "volume_down" {
                    b.gpio_keys.push(last.to_string());
                }
                if low.contains("st1633")
                    || low.contains("touch")
                    || low.contains("fpc1020")
                    || low.contains("pn544")
                    || low.contains("sgm_")
                    || low.contains("fsc_interrupt")
                    || low.contains("dp_display")
                    || low.contains("wcd9")
                {
                    b.active_irqs.push(last.to_string());
                }
            }
        }
    }
    b.gpio_keys.sort();
    b.gpio_keys.dedup();
    b.active_irqs.sort();
    b.active_irqs.dedup();
    b
}

fn collect_display_features() -> DisplayFeatureInfo {
    let mut df = DisplayFeatureInfo::default();

    let sz = run_cmd("wm", &["size"]);
    for line in sz.lines() {
        if let Some((_, rhs)) = line.split_once(':') {
            if let Some((w, h)) = rhs.trim().split_once('x') {
                df.width = w.trim().parse().unwrap_or(0);
                df.height = h.trim().parse().unwrap_or(0);
            }
        }
    }

    let dens = run_cmd("wm", &["density"]);
    for line in dens.lines() {
        if let Some((_, rhs)) = line.split_once(':') {
            if let Ok(v) = rhs.trim().parse::<u32>() {
                df.density = v;
            }
        }
    }

    let sf = run_cmd("dumpsys", &["SurfaceFlinger"]);
    for line in sf.lines() {
        let t = line.trim();
        if t.starts_with("GLES:") && df.gles_renderer.is_empty() {
            df.gles_renderer = t.trim_start_matches("GLES:").trim().to_string();
        } else if t.starts_with("refresh-rate") && df.refresh_hz.is_empty() {
            if let Some((_, rhs)) = t.split_once(':') {
                df.refresh_hz = rhs.trim().to_string();
            }
        } else if let Some(idx) = t.find("MaxBrightness:") {
            let num: String = t[idx + 14..]
                .chars()
                .take_while(|c| c.is_ascii_digit())
                .collect();
            if let Ok(mb) = num.parse::<u32>() {
                df.max_brightness = mb;
            }
        }
    }

    let feats = run_cmd("pm", &["list", "features"]);
    for line in feats.lines() {
        if let Some(f) = line.strip_prefix("feature:") {
            df.features_count += 1;
            match f.trim() {
                "android.hardware.nfc" => df.has_nfc = true,
                "android.hardware.fingerprint" => df.has_fingerprint = true,
                "android.hardware.telephony" => df.has_telephony = true,
                s if s.starts_with("android.hardware.vulkan.version") => df.has_vulkan = true,
                _ => {}
            }
        }
    }
    df
}

fn format_cpu_list(cpus: &[u32]) -> String {
    if cpus.is_empty() {
        return String::new();
    }
    let first = cpus[0];
    let last = *cpus.last().unwrap();
    let contiguous = cpus.windows(2).all(|w| w[1] == w[0] + 1);
    if contiguous && cpus.len() > 1 {
        format!("{first}-{last}")
    } else {
        cpus.iter()
            .map(|c| c.to_string())
            .collect::<Vec<_>>()
            .join(",")
    }
}

fn slugify(s: &str) -> String {
    let mut out = String::new();
    let mut prev_dash = false;
    for ch in s.chars() {
        if ch.is_ascii_alphanumeric() {
            out.push(ch.to_ascii_lowercase());
            prev_dash = false;
        } else if !prev_dash && !out.is_empty() {
            out.push('-');
            prev_dash = true;
        }
    }
    out.trim_end_matches('-').to_string()
}

fn parse_gki(release: &str) -> (String, String) {
    // Exemple : 5.15.170-android13-8-g9dcc0c181b48-ab143
    let parts: Vec<&str> = release.split('-').collect();
    if parts.len() >= 3 && parts[1].starts_with("android") {
        let ver_short: Vec<&str> = parts[0].split('.').collect();
        let maj_min = if ver_short.len() >= 2 {
            format!("{}.{}", ver_short[0], ver_short[1])
        } else {
            parts[0].to_string()
        };
        return (format!("{}-{}", parts[1], maj_min), parts[2].to_string());
    }
    ("non-gki".to_string(), "none".to_string())
}

fn build_spec() -> HardwareSpec {
    let (props, cpu, kmem, storage, buses, display) = thread::scope(|s| {
        let t_props = s.spawn(parse_getprop);
        let t_cpu = s.spawn(collect_cpu);
        let t_kmem = s.spawn(collect_kernel_mem);
        let t_storage = s.spawn(collect_storage);
        let t_buses = s.spawn(collect_buses);
        let t_disp = s.spawn(collect_display_features);
        (
            t_props.join().unwrap_or_default(),
            t_cpu.join().unwrap_or_default(),
            t_kmem.join().unwrap_or_default(),
            t_storage.join().unwrap_or_default(),
            t_buses.join().unwrap_or_default(),
            t_disp.join().unwrap_or_default(),
        )
    });

    let manufacturer = prop(&props, "ro.product.manufacturer").to_string();
    let model = prop(&props, "ro.product.model").to_string();
    let codename = prop(&props, "ro.product.device").to_string();
    let abi = prop(&props, "ro.product.cpu.abi").to_string();
    let rust_target = match abi.as_str() {
        "arm64-v8a" => "aarch64-unknown-linux-musl",
        _ => "armv7-unknown-linux-musleabihf",
    }
    .to_string();

    let treble_enabled = prop(&props, "ro.treble.enabled") == "true";
    let vndk_version = prop(&props, "ro.vndk.version").parse::<u32>().unwrap_or(0);
    let ab_update = prop(&props, "ro.build.ab_update") == "true";
    let virtual_ab = prop(&props, "ro.virtual_ab.enabled") == "true";
    let dynamic_partitions = prop(&props, "ro.boot.dynamic_partitions") == "true";

    let (gki_branch, kmi_generation) = parse_gki(&kmem.kernel_release);
    let is_gki2 = gki_branch != "non-gki";

    let device_class = if treble_enabled && is_gki2 {
        "A_GKI2_TREBLE"
    } else if treble_enabled {
        "B_TREBLE_LEGACY"
    } else {
        "C_PRE_TREBLE_LEGACY"
    }
    .to_string();

    let recommended_gsi = if !treble_enabled {
        "none_pre_treble".to_string()
    } else {
        let arch_tag = match abi.as_str() {
            "arm64-v8a" => "arm64",
            "armeabi-v7a" => "arm",
            _ => "a64",
        };
        let slot_tag = if ab_update { "b" } else { "a" };
        format!("{arch_tag}_{slot_tag}vN")
    };

    let mut locked_probes = Vec::new();
    if kmem.uid != 0 {
        if !kmem.devicetree_readable {
            locked_probes.push("device-tree".to_string());
        }
        if !kmem.fdt_readable {
            locked_probes.push("fdt.dtb".to_string());
        }
        if !kmem.debugfs_readable {
            locked_probes.push("debugfs".to_string());
        }
    }

    let rated = prop(&props, "persist.sys.cc.battery.rated_cap")
        .parse::<u64>()
        .or_else(|_| prop(&props, "ro.hmct.battery.health.rated_cap").parse::<u64>())
        .unwrap_or(0);
    let cap100 = prop(&props, "persist.sys.cc.battery.cap_100")
        .parse::<u64>()
        .unwrap_or(0);
    let tchg = prop(&props, "persist.sys.cc.battery.total_charge")
        .parse::<u64>()
        .unwrap_or(0);
    let tdis = prop(&props, "persist.sys.cc.battery.total_discharge")
        .parse::<u64>()
        .unwrap_or(0);
    let oem_batt = OemBatteryInfo {
        present: rated > 0 || cap100 > 0 || tchg > 0,
        rated_mah: rated,
        cap_100_mah: cap100,
        soh_pct: if rated > 0 && cap100 > 0 {
            (cap100 * 100) / rated
        } else {
            0
        },
        total_charge: tchg,
        total_discharge: tdis,
        plugged_in: prop(&props, "persist.sys.cc.battery.plugged_in")
            .parse()
            .unwrap_or(0),
        crash_count: prop(&props, "persist.sys.crash.count")
            .parse()
            .unwrap_or(0),
        panic_crash: prop(&props, "persist.sys.panic.crash")
            .parse()
            .unwrap_or(0),
    };

    let slug = slugify(&format!("{manufacturer}-{model}-{codename}"));

    HardwareSpec {
        slug: if slug.is_empty() {
            "unknown-device".to_string()
        } else {
            slug
        },
        manufacturer,
        model,
        codename,
        board_platform: prop(&props, "ro.board.platform").to_string(),
        hardware: prop(&props, "ro.hardware").to_string(),
        soc_vendor: prop(&props, "ro.soc.manufacturer").to_string(),
        soc_model: if !prop(&props, "ro.soc.model").is_empty() {
            prop(&props, "ro.soc.model").to_string()
        } else {
            kmem.soc_machine.clone()
        },
        abi,
        rust_target,
        android_release: prop(&props, "ro.build.version.release").to_string(),
        sdk: prop(&props, "ro.build.version.sdk").parse().unwrap_or(0),
        first_api_level: prop(&props, "ro.product.first_api_level")
            .parse()
            .unwrap_or(0),
        security_patch: prop(&props, "ro.build.version.security_patch").to_string(),
        build_display: prop(&props, "ro.build.display.id").to_string(),
        build_fingerprint: prop(&props, "ro.build.fingerprint").to_string(),
        treble_enabled,
        vndk_version,
        ab_update,
        virtual_ab,
        dynamic_partitions,
        slot_suffix: prop(&props, "ro.boot.slot_suffix").to_string(),
        flash_locked: prop(&props, "ro.boot.flash.locked").to_string(),
        verified_boot_state: prop(&props, "ro.boot.verifiedbootstate").to_string(),
        oem_unlock_allowed: prop(&props, "sys.oem_unlock_allowed") == "1",
        fstab_suffix: prop(&props, "ro.boot.fstab_suffix").to_string(),
        device_class,
        recommended_gsi,
        gki_branch,
        kmi_generation,
        locked_probes,
        cpu,
        kmem,
        storage,
        buses,
        display,
        oem_batt,
    }
}

fn json_str(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn json_str_list(items: &[String]) -> String {
    let inner = items
        .iter()
        .map(|s| json_str(s))
        .collect::<Vec<_>>()
        .join(", ");
    format!("[{inner}]")
}

fn nix_str(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    let mut chars = s.chars().peekable();
    while let Some(ch) = chars.next() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '$' if chars.peek() == Some(&'{') => out.push_str("\\$"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn nix_str_list(items: &[String]) -> String {
    if items.is_empty() {
        return "[ ]".to_string();
    }
    let inner = items
        .iter()
        .map(|s| nix_str(s))
        .collect::<Vec<_>>()
        .join(" ");
    format!("[ {inner} ]")
}

fn render_json(sp: &HardwareSpec) -> String {
    format!(
        r#"{{
  "schema_version": "hardware-spec.v1",
  "slug": {},
  "classification": {{
    "class": {},
    "recommended_gsi": {},
    "gki_branch": {},
    "kmi_generation": {},
    "probe_uid": {},
    "locked_probes": {}
  }},
  "identity": {{
    "manufacturer": {},
    "model": {},
    "codename": {},
    "board_platform": {},
    "hardware": {},
    "soc_vendor": {},
    "soc_model": {},
    "soc_family": {},
    "soc_id": {},
    "soc_revision": {},
    "abi": {},
    "rust_target": {},
    "android_release": {},
    "sdk": {},
    "first_api_level": {},
    "security_patch": {},
    "build_display": {},
    "build_fingerprint": {}
  }},
  "treble_boot": {{
    "treble_enabled": {},
    "vndk_version": {},
    "ab_update": {},
    "virtual_ab": {},
    "dynamic_partitions": {},
    "slot_suffix": {},
    "flash_locked": {},
    "verified_boot_state": {},
    "oem_unlock_allowed": {},
    "fstab_suffix": {}
  }},
  "cpu": {{
    "count": {},
    "heterogeneous": {},
    "features": {},
    "little": {{ "cpus": {}, "max_freq_khz": {}, "capacity": {}, "l1d": {}, "l2": {} }},
    "big": {{ "cpus": {}, "max_freq_khz": {}, "capacity": {}, "l1d": {}, "l2": {} }}
  }},
  "kernel_memory": {{
    "release": {},
    "mem_total_kb": {},
    "mem_available_kb": {},
    "swap_total_kb": {},
    "swap_free_kb": {},
    "mglru_sysfs_present": {},
    "mglru_enabled": {},
    "kvm_exposed": {},
    "config_gz_readable": {},
    "fdt_readable": {}
  }},
  "storage": {{
    "block_devices": {},
    "system_fs": {},
    "userdata_fs": {},
    "by_name_count": {},
    "has_super": {},
    "has_init_boot": {},
    "has_vendor_boot": {},
    "has_dtbo": {}
  }},
  "display": {{
    "width": {},
    "height": {},
    "density": {},
    "refresh_hz": {},
    "max_brightness": {},
    "gles_renderer": {},
    "backlights": {}
  }},
  "buses_and_drivers": {{
    "i2c_drivers": {},
    "soundwire_devices": {},
    "slimbus_devices": {},
    "modules_count": {},
    "key_modules": {},
    "gpio_keys": {},
    "active_irqs": {}
  }},
  "capabilities": {{
    "features_count": {},
    "nfc": {},
    "fingerprint": {},
    "telephony": {},
    "vulkan": {}
  }},
  "oem_battery_telemetry": {{
    "present": {},
    "rated_mah": {},
    "cap_100_mah": {},
    "soh_pct": {},
    "total_charge": {},
    "total_discharge": {},
    "plugged_in": {},
    "crash_count": {},
    "panic_crash": {}
  }}
}}
"#,
        json_str(&sp.slug),
        json_str(&sp.device_class),
        json_str(&sp.recommended_gsi),
        json_str(&sp.gki_branch),
        json_str(&sp.kmi_generation),
        sp.kmem.uid,
        json_str_list(&sp.locked_probes),
        json_str(&sp.manufacturer),
        json_str(&sp.model),
        json_str(&sp.codename),
        json_str(&sp.board_platform),
        json_str(&sp.hardware),
        json_str(&sp.soc_vendor),
        json_str(&sp.soc_model),
        json_str(&sp.kmem.soc_family),
        json_str(&sp.kmem.soc_id),
        json_str(&sp.kmem.soc_revision),
        json_str(&sp.abi),
        json_str(&sp.rust_target),
        json_str(&sp.android_release),
        sp.sdk,
        sp.first_api_level,
        json_str(&sp.security_patch),
        json_str(&sp.build_display),
        json_str(&sp.build_fingerprint),
        sp.treble_enabled,
        sp.vndk_version,
        sp.ab_update,
        sp.virtual_ab,
        sp.dynamic_partitions,
        json_str(&sp.slot_suffix),
        json_str(&sp.flash_locked),
        json_str(&sp.verified_boot_state),
        sp.oem_unlock_allowed,
        json_str(&sp.fstab_suffix),
        sp.cpu.count,
        sp.cpu.is_heterogeneous,
        json_str(&sp.cpu.features),
        json_str(&format_cpu_list(&sp.cpu.little.cpus)),
        sp.cpu.little.max_freq_khz,
        sp.cpu.little.capacity,
        json_str(&sp.cpu.little.l1d),
        json_str(&sp.cpu.little.l2),
        json_str(&format_cpu_list(&sp.cpu.big.cpus)),
        sp.cpu.big.max_freq_khz,
        sp.cpu.big.capacity,
        json_str(&sp.cpu.big.l1d),
        json_str(&sp.cpu.big.l2),
        json_str(&sp.kmem.kernel_release),
        sp.kmem.mem_total_kb,
        sp.kmem.mem_avail_kb,
        sp.kmem.swap_total_kb,
        sp.kmem.swap_free_kb,
        sp.kmem.mglru_sysfs_present,
        json_str(&sp.kmem.mglru_enabled),
        sp.kmem.kvm_exposed,
        sp.kmem.config_gz_readable,
        sp.kmem.fdt_readable,
        json_str_list(&sp.storage.block_devices),
        json_str(&sp.storage.system_fs),
        json_str(&sp.storage.userdata_fs),
        sp.storage.by_name_count,
        sp.storage.has_super,
        sp.storage.has_init_boot,
        sp.storage.has_vendor_boot,
        sp.storage.has_dtbo,
        sp.display.width,
        sp.display.height,
        sp.display.density,
        json_str(&sp.display.refresh_hz),
        sp.display.max_brightness,
        json_str(&sp.display.gles_renderer),
        json_str_list(&sp.buses.backlights),
        json_str_list(&sp.buses.i2c_drivers),
        json_str_list(&sp.buses.soundwire_devices),
        json_str_list(&sp.buses.slimbus_devices),
        sp.buses.modules_count,
        json_str_list(&sp.buses.key_modules),
        json_str_list(&sp.buses.gpio_keys),
        json_str_list(&sp.buses.active_irqs),
        sp.display.features_count,
        sp.display.has_nfc,
        sp.display.has_fingerprint,
        sp.display.has_telephony,
        sp.display.has_vulkan,
        sp.oem_batt.present,
        sp.oem_batt.rated_mah,
        sp.oem_batt.cap_100_mah,
        sp.oem_batt.soh_pct,
        sp.oem_batt.total_charge,
        sp.oem_batt.total_discharge,
        sp.oem_batt.plugged_in,
        sp.oem_batt.crash_count,
        sp.oem_batt.panic_crash,
    )
}

fn render_nix(sp: &HardwareSpec) -> String {
    format!(
        r#"# Genere automatiquement par hw-probe (hardware-spec.v1) - Ne pas editer a la main
{{
  schemaVersion = "hardware-spec.v1";
  slug = {};

  classification = {{
    deviceClass = {};
    recommendedGsi = {};
    gkiBranch = {};
    kmiGeneration = {};
  }};

  device = {{
    manufacturer = {};
    model = {};
    codename = {};
    boardPlatform = {};
    hardware = {};
    socVendor = {};
    socModel = {};
    abi = {};
    rustTarget = {};
    androidRelease = {};
    sdk = {};
    firstApiLevel = {};
    securityPatch = {};
    buildDisplay = {};
  }};

  treble = {{
    enabled = {};
    vndk = {};
    abUpdate = {};
    virtualAB = {};
    dynamicPartitions = {};
    slotSuffix = {};
    hasSuper = {};
    hasInitBoot = {};
    hasVendorBoot = {};
    hasDtbo = {};
    systemFs = {};
    userdataFs = {};
  }};

  cpu = {{
    count = {};
    heterogeneous = {};
    little = {{
      cpus = {};
      maxFreqKhz = {};
      capacity = {};
    }};
    big = {{
      cpus = {};
      maxFreqKhz = {};
      capacity = {};
    }};
  }};

  kernel = {{
    release = {};
    memTotalKb = {};
    swapTotalKb = {};
    mglruSysfsPresent = {};
    kvmExposed = {};
  }};

  display = {{
    width = {};
    height = {};
    density = {};
    maxBrightness = {};
    backlights = {};
  }};

  hardware = {{
    i2cDrivers = {};
    keyModules = {};
    gpioKeys = {};
    activeIrqs = {};
    nfc = {};
    fingerprint = {};
    telephony = {};
    vulkan = {};
  }};
}}
"#,
        nix_str(&sp.slug),
        nix_str(&sp.device_class),
        nix_str(&sp.recommended_gsi),
        nix_str(&sp.gki_branch),
        nix_str(&sp.kmi_generation),
        nix_str(&sp.manufacturer),
        nix_str(&sp.model),
        nix_str(&sp.codename),
        nix_str(&sp.board_platform),
        nix_str(&sp.hardware),
        nix_str(&sp.soc_vendor),
        nix_str(&sp.soc_model),
        nix_str(&sp.abi),
        nix_str(&sp.rust_target),
        nix_str(&sp.android_release),
        sp.sdk,
        sp.first_api_level,
        nix_str(&sp.security_patch),
        nix_str(&sp.build_display),
        sp.treble_enabled,
        sp.vndk_version,
        sp.ab_update,
        sp.virtual_ab,
        sp.dynamic_partitions,
        nix_str(&sp.slot_suffix),
        sp.storage.has_super,
        sp.storage.has_init_boot,
        sp.storage.has_vendor_boot,
        sp.storage.has_dtbo,
        nix_str(&sp.storage.system_fs),
        nix_str(&sp.storage.userdata_fs),
        sp.cpu.count,
        sp.cpu.is_heterogeneous,
        nix_str(&format_cpu_list(&sp.cpu.little.cpus)),
        sp.cpu.little.max_freq_khz,
        sp.cpu.little.capacity,
        nix_str(&format_cpu_list(&sp.cpu.big.cpus)),
        sp.cpu.big.max_freq_khz,
        sp.cpu.big.capacity,
        nix_str(&sp.kmem.kernel_release),
        sp.kmem.mem_total_kb,
        sp.kmem.swap_total_kb,
        sp.kmem.mglru_sysfs_present,
        sp.kmem.kvm_exposed,
        sp.display.width,
        sp.display.height,
        sp.display.density,
        sp.display.max_brightness,
        nix_str_list(&sp.buses.backlights),
        nix_str_list(&sp.buses.i2c_drivers),
        nix_str_list(&sp.buses.key_modules),
        nix_str_list(&sp.buses.gpio_keys),
        nix_str_list(&sp.buses.active_irqs),
        sp.display.has_nfc,
        sp.display.has_fingerprint,
        sp.display.has_telephony,
        sp.display.has_vulkan,
    )
}

fn main() {
    let args: Vec<String> = env::args().collect();
    let mut mode_json = false;
    let mut mode_nix = false;
    let mut print_slug = false;
    let mut out_dir: Option<String> = None;

    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--json" => mode_json = true,
            "--nix" => mode_nix = true,
            "--print-slug" => print_slug = true,
            "--out-dir" => {
                if i + 1 < args.len() {
                    out_dir = Some(args[i + 1].clone());
                    i += 1;
                }
            }
            _ => {}
        }
        i += 1;
    }

    let spec = build_spec();

    if let Some(dir) = out_dir {
        if let Err(e) = fs::create_dir_all(&dir) {
            eprintln!("[ERREUR] Impossible de creer {dir} : {e}");
            std::process::exit(1);
        }
        let json_path = format!("{dir}/hardware-spec.v1.json");
        let nix_path = format!("{dir}/device-profile.nix");
        if let Err(e) = fs::write(&json_path, render_json(&spec)) {
            eprintln!("[ERREUR] Ecriture {json_path} : {e}");
            std::process::exit(1);
        }
        if let Err(e) = fs::write(&nix_path, render_nix(&spec)) {
            eprintln!("[ERREUR] Ecriture {nix_path} : {e}");
            std::process::exit(1);
        }
        if print_slug {
            println!("{}", spec.slug);
        }
        return;
    }

    if mode_nix {
        print!("{}", render_nix(&spec));
    } else if mode_json || !print_slug {
        print!("{}", render_json(&spec));
    } else {
        println!("{}", spec.slug);
    }
}