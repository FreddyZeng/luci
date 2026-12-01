# A PID alone is insufficient when an old owner has exited.
ssr_process_start_time() {
	case "$1" in ''|*[!0-9]*) return 1 ;; esac
	awk '{sub(/^.*\) /, ""); if ($1 != "Z") print $20}' "/proc/$1/stat" 2>/dev/null
}

ssr_listening_pids() {
	local protocol="$1" port="$2" flags
	case "$protocol" in
		tcp) flags=-tlnp ;;
		udp) flags=-ulnp ;;
		*) return 1 ;;
	esac
	netstat "$flags" 2>/dev/null | awk -v proto="$protocol" -v port="$port" '
		$1 ~ ("^" proto "6?$") && $4 ~ (":" port "$") && $NF ~ /^[0-9]+\// {
			split($NF, owner, "/"); print owner[1]
		}'
}

ssr_listeners_ready() {
	local state="$1" protocol port pid born seen
	[ -s "$state" ] || return 1
	while read -r protocol port pid born; do
		[ -n "$born" ] && [ "$(ssr_process_start_time "$pid")" = "$born" ] || return 1
		ssr_listening_pids "$protocol" "$port" | grep -Fxq "$pid" || return 1
		seen=1
	done < "$state"
	[ "$seen" = "1" ]
}
