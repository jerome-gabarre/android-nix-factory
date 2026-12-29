use std::env;
use std::fs;
use std::path::{Path, PathBuf};

struct Topology {
    little: String,
    big: String,
    all: String,
    mem_total_mb: u64,
}

fn join_root(root: &Path, rel: &str) -> PathBuf {
    root.join(rel.trim_start_matches('/'))
}

fn read_trim(path: &Path) -> String {
    fs::read_to_string(path)
        .map(|s| s.trim_matches(|c: char| c.is_whitespace() || c == '\0').to_string())
        .unwrap_or_default()
}

fn format_range(cpus: &[u32]) -> String {
    if cpus.is_empty() {
        return String::new();
    }
    let contiguous = cpus.windows(2).all(|w| w[1] == w[0] + 1);
    if contiguous && cpus.len() > 1 {
        format!("{}-{}", cpus[0], cpus[cpus.len() - 1])
    } else {
        cpus.iter()
            .map(|c| c.to_string())
            .collect::<Vec<_>>()
            .join(",")
    }
}

fn detect_topology(root: &Path) -> Topology {
    let mut cores: Vec<(u32, u64)> = Vec::new();
    let cpu_dir = join_root(root, "sys/devices/system/cpu");

    if let Ok(entries) = fs::read_dir(&cpu_dir) {
        for e in entries.flatten() {
            let name = e.file_name().to_string_lossy().into_owned();
            if let Some(id_s) = name.strip_prefix("cpu") {
                if let Ok(id) = id_s.parse::<u32>() {
                    let base = cpu_dir.join(format!("cpu{id}"));
                    let cap = read_trim(&base.join("cpu_capacity"))
                        .parse::<u64>()
                        .unwrap_or(0);
                    let freq = read_trim(&base.join("cpufreq/cpuinfo_max_freq"))
                        .parse::<u64>()
                        .unwrap_or(0);
                    let score = if cap > 0 { cap } else { freq };
                    cores.push((id, score));
                }
            }
        }
    }
    cores.sort_by_key(|c| c.0);

    let max_score = cores.iter().map(|c| c.1).max().unwrap_or(0);
    let threshold = (max_score * 85) / 100;

    let mut little_ids = Vec::new();
    let mut big_ids = Vec::new();
    let all_ids: Vec<u32> = cores.iter().map(|c| c.0).collect();

    for (id, score) in &cores {
        if max_score > 0 && *score >= threshold {
            big_ids.push(*id);
        } else {
            little_ids.push(*id);
        }
    }

    if little_ids.is_empty() && big_ids.len() >= 2 {
        let mid = big_ids.len() / 2;
        little_ids = big_ids.split_off(mid);
    }

    let mut mem_kb = 0u64;
    if let Ok(mi) = fs::read_to_string(join_root(root, "proc/meminfo")) {
        for line in mi.lines() {
            if line.starts_with("MemTotal:") {
                if let Some(v) = line.split_whitespace().nth(1) {
                    mem_kb = v.parse::<u64>().unwrap_or(0);
                }
                break;
            }
        }
    }

    Topology {
        little: format_range(&little_ids),
        big: format_range(&big_ids),
        all: format_range(&all_ids),
        mem_total_mb: mem_kb / 1024,
    }
}

fn apply_write(root: &Path, rel_path: &str, value: &str, dry_run: bool) -> String {
    if dry_run {
        return format!("dry_run({value})");
    }
    let full = join_root(root, rel_path);
    if !full.exists() {
        return "missing".to_string();
    }
    if read_trim(&full) == value {
        return format!("unchanged({value})");
    }
    match fs::write(&full, value) {
        Ok(_) => format!("ok({value})"),
        Err(e) => format!("err({})", e.kind()),
    }
}

fn json_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            c => out.push(c),
        }
    }
    out
}

fn main() {
    let args: Vec<String> = env::args().collect();
    let mut dry_run = false;
    let mut sysfs_root = PathBuf::from("/");

    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--dry-run" => dry_run = true,
            "--once" => {}
            "--sysfs-root" => {
                if i + 1 < args.len() {
                    sysfs_root = PathBuf::from(&args[i + 1]);
                    i += 1;
                }
            }
            _ => {}
        }
        i += 1;
    }

    let topo = detect_topology(&sysfs_root);
    let swappiness = if topo.mem_total_mb <= 4200 { "100" } else { "60" };

    let mglru_en = apply_write(&sysfs_root, "sys/kernel/mm/lru_gen/enabled", "y", dry_run);
    let mglru_ttl = apply_write(&sysfs_root, "sys/kernel/mm/lru_gen/min_ttl_ms", "1000", dry_run);
    let vm_swap = apply_write(&sysfs_root, "proc/sys/vm/swappiness", swappiness, dry_run);
    let vm_pclust = apply_write(&sysfs_root, "proc/sys/vm/page-cluster", "0", dry_run);
    let vm_vfs = apply_write(&sysfs_root, "proc/sys/vm/vfs_cache_pressure", "50", dry_run);

    let bg_cpus = if !topo.little.is_empty() {
        apply_write(&sysfs_root, "dev/cpuset/background/cpus", &topo.little, dry_run)
    } else {
        "skipped".to_string()
    };
    let sysbg_cpus = if !topo.little.is_empty() {
        apply_write(&sysfs_root, "dev/cpuset/system-background/cpus", &topo.little, dry_run)
    } else {
        "skipped".to_string()
    };
    let top_cpus = if !topo.all.is_empty() {
        apply_write(&sysfs_root, "dev/cpuset/top-app/cpus", &topo.all, dry_run)
    } else {
        "skipped".to_string()
    };

    println!(
        "{{\"daemon\":\"android-turbo-daemon\",\"dry_run\":{},\"sysfs_root\":\"{}\",\"mem_total_mb\":{},\"topology\":{{\"little\":\"{}\",\"big\":\"{}\",\"all\":\"{}\"}},\"actions\":{{\"mglru_enabled\":\"{}\",\"mglru_min_ttl_ms\":\"{}\",\"vm_swappiness\":\"{}\",\"vm_page_cluster\":\"{}\",\"vm_vfs_cache_pressure\":\"{}\",\"cpuset_background\":\"{}\",\"cpuset_system_background\":\"{}\",\"cpuset_top_app\":\"{}\"}}}}",
        dry_run,
        json_escape(&sysfs_root.to_string_lossy()),
        topo.mem_total_mb,
        json_escape(&topo.little),
        json_escape(&topo.big),
        json_escape(&topo.all),
        json_escape(&mglru_en),
        json_escape(&mglru_ttl),
        json_escape(&vm_swap),
        json_escape(&vm_pclust),
        json_escape(&vm_vfs),
        json_escape(&bg_cpus),
        json_escape(&sysbg_cpus),
        json_escape(&top_cpus),
    );
}
