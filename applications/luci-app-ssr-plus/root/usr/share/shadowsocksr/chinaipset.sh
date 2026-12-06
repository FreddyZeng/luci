#!/bin/sh
china_ip="/etc/ssrplus/china_ssr.txt"
[ -f "$1" ] && china_ip="$1"
[ -r "$china_ip" ] || exit 1

LOCK_FILE="/var/lock/ssr-chinaipset.lock"
TMP_SET="china_tmp_$$"

mkdir -p /var/lock 2>/dev/null
exec 9>"$LOCK_FILE"
tries=0
while ! flock -xn 9 2>/dev/null; do
	tries=$((tries + 1))
	[ "$tries" -ge 30 ] && exit 1
	sleep 1
done

cleanup() {
	ipset destroy "$TMP_SET" 2>/dev/null || true
}
trap cleanup EXIT
trap 'cleanup; exit 129' HUP
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

ipset -! create china hash:net || exit 1
ipset destroy "$TMP_SET" 2>/dev/null || true
{
	printf 'create %s hash:net\n' "$TMP_SET"
	awk -v setname="$TMP_SET" '
		{
			gsub(/\r$/, "")
			sub(/#.*/, "")
			gsub(/^[[:space:]]+|[[:space:]]+$/, "")
			if ($0 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(\/[0-9]+)?$/) {
				printf "add %s %s\n", setname, $0
			}
		}
	' "$china_ip"
} | ipset -! restore || exit 1

ipset swap "$TMP_SET" china || exit 1
ipset destroy "$TMP_SET" 2>/dev/null || true
