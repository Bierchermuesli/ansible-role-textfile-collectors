#!/usr/bin/env bash
# Managed by Ansible (roles/textfile-collectors). Do not edit on the host.
#
# Is one of our sending addresses on a DNS blocklist? A state, not an event,
# so nothing in the mail logs shows it until outgoing mail starts bouncing.
#
# DNSBL_ADDRESSES: space separated IPv4/IPv6 addresses to check. Give the
#   public ones the host sends from: behind SNAT the local address is useless.
#   Empty: every global address of the host.
# DNSBL_ZONES: space separated zone[:families], families 4, 6 or 46 (default
#   4; most lists have no IPv6 data).
#
# Answers 127.255.255.x are list errors (Spamhaus refuses big public
# resolvers and answers that way), not listings: dnsbl_query_error, not
# dnsbl_listed. Some refusals come back as a plain NXDOMAIN, which looks
# like "not listed": so every zone is first asked for 127.0.0.2, which a
# list must always contain (RFC 5782). A zone failing that self test gives
# dnsbl_query_error 1 for every address. Both are 0/1 gauges.
set -euo pipefail

zones=${DNSBL_ZONES:-"zen.spamhaus.org:46 bl.spamcop.net psbl.surriel.com bl.mailspike.net"}
addresses=${DNSBL_ADDRESSES:-}
if [ -z "$addresses" ]; then
    addresses=$(ip -o addr show scope global | awk '{ sub(/\/.*/, "", $4); print $4 }' | tr '\n' ' ')
fi

# query <reversed address> <zone>: prints "listed", "clean" or "error"
query() {
    local out status answer
    # NXDOMAIN = not listed; SERVFAIL, REFUSED or a timeout = error
    out=$(dig +time=3 +tries=2 +noall +comments +answer A "$1.$2." 2>/dev/null) || out=""
    status=$(grep -o 'status: [A-Z]*' <<<"$out" | head -1 | cut -d' ' -f2) || status=""
    answer=$(awk '$4 == "A" { print $5 }' <<<"$out")
    if [ "$status" != NOERROR ] && [ "$status" != NXDOMAIN ]; then
        echo error
    elif grep -q '^127\.255\.255\.' <<<"$answer"; then
        echo error
    elif grep -q '^127\.' <<<"$answer"; then
        echo listed
    else
        echo clean
    fi
}

# RFC 5782 self test per zone, once
declare -A zone_ok
for spec in $zones; do
    zone=${spec%%:*}
    zone_ok[$zone]=0
    [ "$(query 2.0.0.127 "$zone")" = listed ] && zone_ok[$zone]=1
done

# 1.2.3.4 -> 4.3.2.1, IPv6 -> 32 reversed nibbles
reverse() {
    python3 -c 'import ipaddress, sys; print(ipaddress.ip_address(sys.argv[1]).reverse_pointer.rsplit(".", 2)[0])' "$1"
}

echo "# HELP dnsbl_listed 1 if the address is listed on the blocklist zone."
echo "# TYPE dnsbl_listed gauge"
errors=()
for addr in $addresses; do
    fam=4
    [[ "$addr" == *:* ]] && fam=6
    rev=$(reverse "$addr")
    for spec in $zones; do
        zone=${spec%%:*}
        fams=4
        [[ "$spec" == *:* ]] && fams=${spec#*:}
        [[ "$fams" == *"$fam"* ]] || continue
        listed=0
        err=0
        if [ "${zone_ok[$zone]}" != 1 ]; then
            err=1
        else
            case $(query "$rev" "$zone") in
                listed) listed=1 ;;
                error) err=1 ;;
            esac
        fi
        printf 'dnsbl_listed{zone="%s",address="%s"} %d\n' "$zone" "$addr" "$listed"
        errors+=("$(printf 'dnsbl_query_error{zone="%s",address="%s"} %d' "$zone" "$addr" "$err")")
    done
done

echo "# HELP dnsbl_query_error 1 if the blocklist query failed or the list refused it."
echo "# TYPE dnsbl_query_error gauge"
printf '%s\n' "${errors[@]}"
echo "# HELP dnsbl_last_run_timestamp_seconds Time of the last check."
echo "# TYPE dnsbl_last_run_timestamp_seconds gauge"
echo "dnsbl_last_run_timestamp_seconds $(date +%s)"
