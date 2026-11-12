#!/usr/bin/env bash
# Managed by Ansible (roles/textfile-collectors). Do not edit on the host.
#
# PowerDNS Authoritative: answers per qtype and the response size histogram.
# pdns keeps both (the API calls them response-by-qtype / response-sizes) but
# its native /metrics only exports flat counters (PowerDNS/pdns#15719), so we
# read them over the control socket. No API key needed, only root.
#
# Rcodes are not repeated here: /metrics already has noerror_packets,
# nxdomain_packets, servfail_packets and unauth_packets.
#
# All values are counters since the last pdns start; they reset on restart.
set -euo pipefail

ctl=${PDNS_CONTROL:-pdns_control}

qtypes=$("$ctl" qtypes)
sizes=$("$ctl" respsizes)

echo "# HELP pdns_auth_answers_by_qtype_total Answers sent, per query type (pdns_control qtypes)."
echo "# TYPE pdns_auth_answers_by_qtype_total counter"
printf '%s\n' "$qtypes" | awk 'NF == 2 && $2 ~ /^[0-9]+$/ {
    printf "pdns_auth_answers_by_qtype_total{qtype=\"%s\"} %s\n", $1, $2
}'

# respsizes prints "<upper bound> <count>" per bucket, non-cumulative and only
# for buckets that were hit. Turned into a cumulative histogram here.
echo "# HELP pdns_auth_response_size_bytes Size of answers sent (pdns_control respsizes)."
echo "# TYPE pdns_auth_response_size_bytes histogram"
printf '%s\n' "$sizes" | awk 'NF == 2 && $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/' | sort -n | awk '
    { cum += $2; printf "pdns_auth_response_size_bytes_bucket{le=\"%s\"} %d\n", $1, cum }
    END {
        printf "pdns_auth_response_size_bytes_bucket{le=\"+Inf\"} %d\n", cum
        printf "pdns_auth_response_size_bytes_count %d\n", cum
    }'
