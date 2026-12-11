#!/bin/sh
_switch_server="${1:-$switch_server}"
. $IPKG_INSTROOT/etc/init.d/shadowsocksr
switch_server="$_switch_server"

STAGE_DIR="/tmp/dnsmasq-ssrplus.stage.$$"
cleanup() {
	rm -rf "$STAGE_DIR"
}
trap cleanup EXIT
trap 'cleanup; exit 129' HUP
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

mkdir -p "$STAGE_DIR" "$TMP_DNSMASQ_PATH" || exit 1

dns_port="$(resolve_dns_port)"

clean_domains() {
	local file="$1"
	[ -r "$file" ] || return 0
	awk '{
		gsub(/\r$/, "")
		sub(/#.*/, "")
		gsub(/^[[:space:]]+|[[:space:]]+$/, "")
		if ($0 != "" && $0 !~ /[[:space:]\/]/) print $0
	}' "$file"
}

filter_conf() {
	local src="$1" excl_file="$2" dst="$3" rewrite_port="$4"
	[ -f "$src" ] || return 0
	awk -v excl_file="$excl_file" -v rewrite_port="$rewrite_port" '
		BEGIN {
			has_excl = 0
			while ((getline l < excl_file) > 0) {
				gsub(/\r$/, "", l)
				sub(/#.*/, "", l)
				gsub(/^[[:space:]]+|[[:space:]]+$/, "", l)
				sub(/^\.+/, "", l)
				if (l != "") {
					excl[tolower(l)] = 1
					has_excl = 1
				}
			}
			close(excl_file)
		}
		{
			line = $0
			gsub(/\r$/, "", line)
			drop = 0
			if (has_excl) {
				n = split(line, parts, "/")
				if (n >= 3 && parts[1] ~ /^(server|ipset|address)=$/) {
					for (i = 2; i < n; i++) {
						d = tolower(parts[i])
						while (d != "") {
							if (d in excl) {
								drop = 1
								break
							}
							dot = index(d, ".")
							if (dot == 0) break
							d = substr(d, dot + 1)
						}
						if (drop) break
					}
				}
			}
			if (drop) next
			if (rewrite_port != "" && line ~ /^server=\/.*\/127\.0\.0\.1#5335$/) {
				sub(/#5335$/, "#" rewrite_port, line)
			}
			print line
		}
	' "$src" > "$dst" || return 1
}

run_mode="$(uci_get_by_type global run_mode router)"
global_server="$(uci_get_by_type global global_server nil)"
active_server="${switch_server:-$global_server}"
netflix_server="$(uci_get_by_type global netflix_server nil)"
netflix_port=""
if [ "$netflix_server" != "nil" ]; then
	if [ "$netflix_server" = "$active_server" ] || [ "$netflix_server" = "same" ]; then
		netflix_port="$dns_port"
	else
		netflix_port="$tmp_shunt_dns_port"
	fi
fi

rewrite_port=""
[ "$dns_port" != "5335" ] && rewrite_port="$dns_port"

{
	clean_domains /etc/ssrplus/black.list
	clean_domains /etc/ssrplus/white.list
	clean_domains /etc/ssrplus/deny.list
	if [ -n "$netflix_port" ]; then
		clean_domains /etc/ssrplus/netflix.list
	fi
} > "$STAGE_DIR/gfw.excl" || exit 1

if [ "$run_mode" = "oversea" ]; then
	filter_conf /etc/ssrplus/oversea_list.conf "$STAGE_DIR/gfw.excl" "$STAGE_DIR/oversea_list.conf" "$rewrite_port" || exit 1
else
	filter_conf /etc/ssrplus/gfw_list.conf "$STAGE_DIR/gfw.excl" "$STAGE_DIR/gfw_list.conf" "$rewrite_port" || exit 1
	filter_conf /etc/ssrplus/gfw_base.conf "$STAGE_DIR/gfw.excl" "$STAGE_DIR/gfw_base.conf" "$rewrite_port" || exit 1
fi

if [ -n "$netflix_port" ]; then
	clean_domains /etc/ssrplus/netflix.list | awk -v p="$netflix_port" '{
		printf "server=/%s/127.0.0.1#%s\nipset=/%s/netflix\n", $0, p, $0
	}' > "$STAGE_DIR/netflix_forward.conf" || exit 1
fi

clean_domains /etc/ssrplus/black.list | awk -v p="$dns_port" '{
	printf "server=/%s/127.0.0.1#%s\nipset=/%s/blacklist\n", $0, p, $0
}' > "$STAGE_DIR/blacklist_forward.conf" || exit 1

clean_domains /etc/ssrplus/white.list | awk '{
	printf "ipset=/%s/whitelist\n", $0
}' > "$STAGE_DIR/whitelist_forward.conf" || exit 1

clean_domains /etc/ssrplus/deny.list | awk '{
	printf "address=/%s/\n", $0
}' > "$STAGE_DIR/denylist.conf" || exit 1

if [ "$(uci_get_by_type global adblock 0)" = "1" ] && [ -f /etc/ssrplus/ad.conf ]; then
	{
		clean_domains /etc/ssrplus/black.list
		clean_domains /etc/ssrplus/white.list
		clean_domains /etc/ssrplus/deny.list
		clean_domains /etc/ssrplus/netflix.list
	} > "$STAGE_DIR/ad.excl" || exit 1
	filter_conf /etc/ssrplus/ad.conf "$STAGE_DIR/ad.excl" "$STAGE_DIR/ad.conf" "" || exit 1
fi

# Scrub any stale non-.conf temporary files left in the live conf-dir
for f in "$TMP_DNSMASQ_PATH"/*; do
	[ -e "$f" ] || continue
	case "$f" in
		*.conf) ;;
		*) rm -rf "$f" ;;
	esac
done

# Atomically install staged managed .conf files (preserving chinadns_*.conf)
for name in gfw_list.conf gfw_base.conf oversea_list.conf netflix_forward.conf blacklist_forward.conf whitelist_forward.conf denylist.conf ad.conf; do
	if [ -f "$STAGE_DIR/$name" ]; then
		mv -f "$STAGE_DIR/$name" "$TMP_DNSMASQ_PATH/$name" || exit 1
	else
		rm -f "$TMP_DNSMASQ_PATH/$name"
	fi
done
