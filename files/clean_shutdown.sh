#!/bin/sh
# Managed by Ansible (roles/textfile-collectors). Do not edit on the host.
#
# Runs as ExecStop of an armed oneshot unit (registry `on_stop: true`), so it
# only fires when systemd stops the unit in an orderly shutdown or reboot. A
# crash, hard reset or power loss leaves the previous timestamp behind.
# UnexpectedReboot compares it against node_boot_time_seconds.
set -eu

cat <<METRICS
# HELP node_clean_shutdown_timestamp_seconds Time of the last orderly systemd shutdown.
# TYPE node_clean_shutdown_timestamp_seconds gauge
node_clean_shutdown_timestamp_seconds $(date +%s)
METRICS
