#!/bin/sh
# Managed by Ansible (roles/textfile-collectors). Do not edit on the host.
#
# OOM kills, memory use, pressure (PSI) and disk ownership per LXC container,
# read on the Proxmox host, so the guests need no node_exporter for it.
# Inside a guest /proc/vmstat and /proc/pressure show the host's values, so
# node_exporter there cannot report them; on the host they lack the container.
#
# Kills outside of containers (host processes, VMs) are the kernel's total
# minus the counter of the parent "lxc" cgroup. That counter includes all
# containers and survives their restarts, a sum over the containers would not.
set -eu

cg=${PVE_CGROUP:-/sys/fs/cgroup/lxc}
conf=${PVE_LXC_CONF:-/etc/pve/lxc}
vmstat=${PVE_VMSTAT:-/proc/vmstat}
storage=${PVE_STORAGE_CFG:-/etc/pve/storage.cfg}

# Prints 0 if the file is gone (no container started yet, or just stopped).
oom_kills() {
    n=$(awk '$1 == "oom_kill" { print $2 }' "$1" 2>/dev/null) || n=
    echo "${n:-0}"
}

# A kill between the reads would skew the difference and look like a counter
# reset later on: only trust it if the first and the last read agree.
tries=0
while :; do
    before=$(oom_kills "$cg/memory.events")
    total=$(oom_kills "$vmstat")
    after=$(oom_kills "$cg/memory.events")
    [ "$before" = "$after" ] && break
    tries=$((tries + 1))
    if [ "$tries" -ge 10 ]; then
        echo "oom_kill counters keep changing, giving up" >&2
        exit 1
    fi
done

# One "vmid name" pair per running container.
cts=$(for d in "$cg"/[0-9]*; do
    [ -r "$d/memory.events" ] || continue
    id=${d##*/}
    # Snapshot sections further down repeat the keys, stop at the first one.
    name=$(awk '/^\[/ { exit } $1 == "hostname:" { print $2; exit }' "$conf/$id.conf" 2>/dev/null) || name=
    echo "$id ${name:-unknown}"
done)

echo "# HELP pve_oom_kills_outside_ct_total OOM kills on this host that did not happen in a container."
echo "# TYPE pve_oom_kills_outside_ct_total counter"
echo "pve_oom_kills_outside_ct_total $((total - before))"

# Which container a ZFS dataset belongs to. Its usage is already there, the
# host's node_exporter sees every subvol as a mounted filesystem: join on
# (instance, device). Stopped containers count too, their disks stay mounted.
set -- "$conf"/[0-9]*.conf
if [ -r "$1" ] && [ -r "$storage" ]; then
    echo "# HELP pve_ct_volume_info Container and mount path a ZFS dataset (device) belongs to."
    echo "# TYPE pve_ct_volume_info gauge"
    awk '
        FNR == 1 { file++; snap = 0; vmid = FILENAME; sub(".*/", "", vmid); sub("[.]conf$", "", vmid) }
        file == 1 {
            if ($0 ~ /^[a-z]+:/) id = ($1 == "zfspool:") ? $2 : ""
            else if (id != "" && $1 == "pool") pool[id] = $2
            next
        }
        # Everything below the first section header is a snapshot.
        /^\[/ { snap = 1 }
        snap { next }
        $1 == "hostname:" { names[vmid] = $2 }
        $1 ~ /^(rootfs|mp[0-9]+):$/ {
            n = split($2, opt, ",")
            split(opt[1], vol, ":")
            if (!(vol[1] in pool)) next
            path = "/"
            for (i = 2; i <= n; i++) if (opt[i] ~ /^mp=/) path = substr(opt[i], 4)
            if (length(path) > 1) sub("/+$", "", path)
            dev = pool[vol[1]] "/" vol[2]
            if (!(dev in owner)) { owner[dev] = vmid; paths[dev] = path }
        }
        END {
            for (dev in owner) {
                v = owner[dev]
                printf "pve_ct_volume_info{vmid=\"%s\",name=\"%s\",path=\"%s\",device=\"%s\"} 1\n", v, (v in names) ? names[v] : "unknown", paths[dev], dev
            }
        }' "$storage" "$@" | sort
fi

[ -n "$cts" ] || exit 0

echo "# HELP pve_ct_oom_kills_total OOM kills in this container since it was started."
echo "# TYPE pve_ct_oom_kills_total counter"
echo "$cts" | while read -r id name; do
    printf 'pve_ct_oom_kills_total{vmid="%s",name="%s"} %s\n' "$id" "$name" "$(oom_kills "$cg/$id/memory.events")"
done

echo "# HELP pve_ct_memory_limit_bytes Memory limit of this container, absent if unlimited."
echo "# TYPE pve_ct_memory_limit_bytes gauge"
echo "$cts" | while read -r id name; do
    max=$(cat "$cg/$id/memory.max" 2>/dev/null) || max=max
    [ "$max" = max ] || printf 'pve_ct_memory_limit_bytes{vmid="%s",name="%s"} %s\n' "$id" "$name" "$max"
done

# Page cache is not "used", the kernel drops it before the limit hurts. Active
# cache counts as well: with MGLRU nearly all of it can be listed as active.
# tmpfs (shmem) is in neither of the two and stays in, it cannot be dropped.
echo "# HELP pve_ct_memory_used_bytes Memory used by this container without page cache, tmpfs included."
echo "# TYPE pve_ct_memory_used_bytes gauge"
echo "$cts" | while read -r id name; do
    cur=$(cat "$cg/$id/memory.current" 2>/dev/null) || continue
    cache=$(awk '$1 ~ /^(in)?active_file$/ { s += $2 } END { printf "%.0f", s }' "$cg/$id/memory.stat" 2>/dev/null) || cache=
    used=$((cur - ${cache:-0}))
    [ "$used" -ge 0 ] || used=0
    printf 'pve_ct_memory_used_bytes{vmid="%s",name="%s"} %s\n' "$id" "$name" "$used"
done

for res in memory cpu io; do
    echo "# HELP pve_ct_${res}_pressure_seconds_total Time tasks of this container stalled on $res (some: at least one, full: all)."
    echo "# TYPE pve_ct_${res}_pressure_seconds_total counter"
    echo "$cts" | while read -r id name; do
        awk -v id="$id" -v name="$name" -v res="$res" '{
            sub("total=", "", $NF)
            printf "pve_ct_%s_pressure_seconds_total{vmid=\"%s\",name=\"%s\",kind=\"%s\"} %.6f\n", res, id, name, $1, $NF / 1000000
        }' "$cg/$id/$res.pressure" 2>/dev/null || :
    done
done
