# textfile-collectors

[![CI](https://github.com/Bierchermuesli/ansible-role-textfile-collectors/actions/workflows/ci.yml/badge.svg)](https://github.com/Bierchermuesli/ansible-role-textfile-collectors/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

Publishes extra metrics into node_exporter's textfile directory. Scripts from
[prometheus-community/node-exporter-textfile-collector-scripts][upstream] are
vendored at a pinned commit (see `files/upstream/UPSTREAM.md`), plus a few of
our own. Each collector runs from its own systemd timer and writes its `.prom`
atomically.

It is a curated collection, not a framework. Goals:

- **Maintained**: every collector here runs in production, upstream scripts
  are pinned and updated deliberately, broken ones get fixed or dropped.
- **Lightweight**: a oneshot run per timer tick at `Nice=19` and idle I/O, no
  extra daemon, no extra port. Intervals follow how fast the data changes.
- **No dependencies**: our own collectors are plain shell with coreutils and
  awk, no Python, no jq. Upstream ones that need a tool (`smartctl`, `nvme`)
  name it in the registry and get it installed only where they run.
- **Safe to list everywhere**: collectors check their own preconditions (a
  pool, a spool, a binary) and are skipped and cleaned up where those are
  missing, so fleet-wide lists need no per-host bookkeeping.
- **No stale data**: a failing script leaves the old `.prom` (visible via
  `node_textfile_mtime_seconds`), a removed collector takes its `.prom` with it.

This is what Debian's `prometheus-node-exporter-collectors` package does, minus
its `Depends: prometheus-node-exporter`, which would install Debian's exporter
on hosts where another role (e.g. `prometheus.prometheus.node_exporter`) already
owns `:9100`.

## Requirements

A running node_exporter with the textfile collector enabled, pointed at
`textfile_collectors_dir`. The directory must exist before this role runs.

## Usage

```yaml
- hosts: all
  become: true
  roles:
    - prometheus.prometheus.node_exporter
    - textfile-collectors
```

Pick collectors per host or group:

```yaml
textfile_collectors:
  - apt_info
  - deleted_libraries
  - smartmon
  - zfs_zpool
```

Collectors with a `requires` precondition can be listed everywhere: if the
path is missing the collector is skipped and any leftover units, script and
`.prom` are removed. A host that gains a pool or loses an NVMe self-corrects on
the next run, and the mail queue collectors cost nothing on hosts without a
spool.

Add your own collector without patching the role:

```yaml
textfile_collectors_custom:
  my_thing:
    script: my_thing.sh      # path under the role's files/
    packages: [jq]
    interval: 10min          # omit for run-at-boot only
    apt_hook: true           # optional, also run after apt update / dpkg
    requires: /run/my_thing.sock   # optional
    requires_command: "my_thing --version | grep -q 2."   # optional
    env: {MY_THING_VERBOSE: "1"}   # optional, Environment= in the unit
```

`textfile_collectors_custom` merges recursively, so a host can tweak one key
of a built-in collector:

```yaml
textfile_collectors_custom:
  avahi:
    env: {AVAHI_PER_HOST: "1"}
```

## Variables

| Variable | Default | |
|---|---|---|
| `textfile_collectors` | `[apt_info, deleted_libraries, postfix_queue]` | collectors to run |
| `textfile_collectors_dir` | `node_exporter_textfile_dir` or `/var/lib/node_exporter` | where `.prom` files land |
| `textfile_collectors_lib_dir` | `/usr/local/lib/textfile-collectors` | installed scripts |
| `textfile_collectors_randomized_delay` | `5min` | timer jitter |
| `textfile_collectors_registry` | see defaults | built-in collectors |
| `textfile_collectors_custom` | `{}` | merged over the registry |
| `textfile_collectors_dnsbl_addresses` | `[]` | `dnsbl`: public sending addresses, empty = all global addresses of the host |
| `textfile_collectors_dnsbl_zones` | ZEN (v4+v6), SpamCop, PSBL, Mailspike | `dnsbl`: `zone[:families]`, families `4`, `6` or `46` (default `4`) |

## Collectors

| name | what it answers | needs |
|---|---|---|
| `apt_info` | pending/held upgrades per origin, reboot required, apt cache age | `dpkg-query`, `apt-cache` (no Python) |
| `deleted_libraries` | processes still mapping deleted libs, i.e. restart needed | `grep`, `awk` (no Python) |
| `smartmon` | SMART attributes and self-test results | `smartmontools`, real disks |
| `nvme_metrics` | NVMe wear, spare, media errors | `nvme-cli` >= 2.4 |
| `zfs_zpool` | pool health/capacity, dataset usage | zfsutils, a pool |
| `zram` | compressed/used bytes per zram device | a zram device |
| `postfix_queue` | queue depth and age of oldest message | postfix spool |
| `dma_queue` | same for hosts relaying via dma | dma spool |
| `pve_lxc` | OOM kills, memory use and memory/CPU/IO pressure per LXC container, which container a ZFS dataset belongs to, OOM kills outside of containers | a Proxmox host, cgroup v2 |
| `avahi` | services/hosts an mDNS reflector sees per interface, UDP/5353 firewall counters | [ansible-role-avahi], iptables rules commented `mDNS reflector` |
| `clean_shutdown` | time of the last orderly systemd shutdown, to tell a reboot from a crash | persistent textfile dir |
| `dnsbl` | sending addresses listed on DNS blocklists (Spamhaus ZEN, SpamCop, PSBL, Mailspike), opt-in, set `textfile_collectors_dnsbl_addresses` behind SNAT | `dig`, a resolver Spamhaus answers |
| `pdns_auth` | PowerDNS Authoritative answers per qtype (incl. AXFR/IXFR) and response size histogram, which its native `/metrics` lacks | `pdns_control` |

## Dashboards

Import and pick your Prometheus-compatible datasource in the
`DS_PROMETHEUS` variable.

- `contrib/dashboards/apt.json`: fleet view of `apt_info`. Pending and
  security upgrades, reboots, held packages and apt cache age per host, their
  history, and the installed-package mix per repository origin.
- `contrib/dashboards/avahi.json`: health of the mDNS reflector collector,
  services and hosts per interface, UDP/5353 traffic, and a per-host table
  (needs `AVAHI_PER_HOST=1`).
- `contrib/dashboards/disks.json`: SMART health, bad-sector and CRC counters,
  temperatures, NVMe wear, spin-ups per day and standby state per disk, from
  `smartmon` and `nvme_metrics`.
- `contrib/dashboards/pve_lxc.json`: all LXC containers at a glance from
  `pve_lxc`. Memory against the limit, memory, CPU and IO pressure, OOM kills and disk
  usage per container.
- `contrib/dashboards/zram.json`: fill, compression ratio, RAM footprint and
  swap context per host and device.
- `contrib/dashboards/zfs.json`: ARC and pool state from node_exporter's zfs
  collector, plus pool capacity, fragmentation and dataset sizes from
  `zfs_zpool`.

`apt.json`, `avahi.json`, `disks.json` and `pve_lxc.json` are classic dashboard JSON (import via the UI or
API). `zram.json` and `zfs.json` are `dashboard.grafana.app/v2` resource
manifests for Grafana 12+; import them with `gcx dashboards create -f`.

## Alerts

`defaults/main/alerts.yml` ships vmalert/Prometheus rule groups for every
collector: apt (security upgrades pending for a week, reboot required,
stale cache, services still using replaced libraries), SMART and NVMe
health, disks woken too often, zpool capacity, zram, postfix and dma queues, OOM kills, container memory and disks on Proxmox hosts, avahi. Merge the list into
your own:

```yaml
# playbook that configures vmalert
vars_files:
  - roles/textfile-collectors/defaults/main/alerts.yml
```

```yaml
# host_vars of the vmalert host
textfile_collectors_alert_selector: 'job!="node_clients"'   # optional extra matchers
vmalert_rules: "{{ my_rule_groups + textfile_collectors_alert_rules }}"
```

Thresholds are overridable variables (`textfile_collectors_alert_*`), listed at the top of the file. They are read with `default()` on purpose: play-level `vars_files` would otherwise outrank your host_vars.

## Notes

- Output is written by `/usr/local/bin/textfile-collect` via mktemp+mv. A
  failing script leaves the previous `.prom` in place, so its
  `node_textfile_mtime_seconds` goes stale instead of the metrics vanishing.
  Alert on staleness, not on absence.
- Disabling a collector removes its units, script and `.prom`. A leftover
  file would keep exporting its last values forever.
- `apt_info` reports what the apt cache knows, it does not run `apt update`.
  Pair it with `APT::Periodic::Update-Package-Lists`. It has no periodic
  timer: an apt hook (`/etc/apt/apt.conf.d/99textfile-apt_info`) runs it after
  every `apt update` and dpkg run, manual ones included, plus once at boot. If
  apt stops running, `apt_package_cache_timestamp_seconds` freezes and
  `AptCacheStale` fires.
- `apt_info` is our own shell script (`files/apt_info.sh`), not upstream's
  `apt_info.py`. The Python version is a poor fit for counting a handful of
  upgrades: python-apt builds a Python object for every package in the
  archive (~60k on Raspbian) and walks them several times. On a Pi 1 that is
  ~1 min of CPU per run (cache load 5 s, the walks 49 s) and it needs
  `python3-prometheus-client` on every host. The shell version reads the same
  data from `dpkg-query` and `apt-cache policy`: 25 s on the Pi 1, ~2 s on a
  laptop, no Python. Same metric names, labels and values, compared sample for
  sample against `apt_info.py` on Debian 12, 13 and sid hosts with security,
  updates and third-party origins pending. Differences: no phased-update
  filter (Debian and Raspbian don't phase) and no `--exclude`.
  Both are slow if apt itself is: a `/regex/` pin in `preferences.d` made
  every `apt-cache policy` take 187 s instead of 1 s on that Pi. Pin exact
  package names.
- `deleted_libraries` is our own shell script too (`files/deleted_libraries.sh`).
  Upstream's `deleted_libraries.py` has an indentation bug (still on master):
  the counting is nested under "first time this process is seen", so it only
  records the **first** deleted library of each process. On a laptop after
  upgrades it reported 3 libraries / 15 process-library pairs where there were
  14 / 75. The shell version counts all of them and matches upstream with the
  indentation fixed, sample for sample, under mawk and gawk. Expect higher
  numbers than before, not more stale processes.
- `clean_shutdown` has no timer schedule (`on_stop: true` in the registry).
  Its timer arms the unit at boot (`RemainAfterExit`), and the script runs as
  `ExecStop` when systemd stops it in an orderly shutdown or reboot. A crash,
  hard reset or power loss never stops it, so
  `node_boot_time_seconds - node_clean_shutdown_timestamp_seconds` is a few
  seconds after a clean reboot and large (or the series absent) after an
  unclean one. On a RAM overlay root the marker does not survive the reboot.
- Upstream scripts are Apache-2.0, see `files/upstream/UPSTREAM.md` for the
  pinned commit and local patches.

[upstream]: https://github.com/prometheus-community/node-exporter-textfile-collector-scripts
[ansible-role-avahi]: https://github.com/Bierchermuesli/ansible-role-avahi
