#!/bin/sh
# functions-stub.sh — subset minimal /lib/functions.sh OpenWrt untuk tes di host.
# Mendukung: config_load, config_get, config_get_bool, config_foreach,
# config_list_foreach. Env: TMW_CONFIG_FILE, TMW_DHCP_FILE.
# Dipakai via TMW_FUNCTIONS=... gen-config.sh (bukan di router).

_CFG_FILE="${TMW_CONFIG_FILE:-/etc/config/tunnel-multiwan}"

config_load() {
	case "$1" in
		tunnel-multiwan) _CFG_FILE="${TMW_CONFIG_FILE:-/etc/config/tunnel-multiwan}" ;;
		dhcp) _CFG_FILE="${TMW_DHCP_FILE:-/dev/null}" ;;
		*) _CFG_FILE="/dev/null" ;;
	esac
	[ -f "$_CFG_FILE" ] || return 1
	return 0
}

# _section_block <nama> — cetak isi blok section (tanpa baris "config ...")
_section_block() {
	awk -v name="$1" '
		/^config[ \t]/ {
			if (insec) exit
			s = $0; sub(/^config[ \t]+[^ \t]+[ \t]+/, "", s); gsub(/['\''"]/, "", s)
			if (s == name) insec = 1
			next
		}
		insec { print }
	' "$_CFG_FILE"
}

# _unquote <string> — hapus quote pembungkus '...' atau "..."
_unquote() {
	local s="$1"
	case "$s" in
		\'*\') s="${s#\'}"; s="${s%\'}";;
		\"*\") s="${s#\"}"; s="${s%\"}";;
	esac
	printf '%s' "$s"
}

config_get() {
	# $1=var $2=section $3=option $4=default
	local __val __rc
	__val="$(_section_block "$2" | awk -v opt="$3" '
		$1 == "option" && $2 == opt {
			s = $0; sub(/^[ \t]*option[ \t]+[^ \t]+[ \t]+/, "", s); print s; found=1; exit
		}
		END { if (!found) exit 1 }
	')"
	__rc=$?
	if [ "$__rc" -ne 0 ]; then
		eval "$1=\"\$4\""
	else
		__val="$(_unquote "$__val")"
		eval "$1=\"\$__val\""
	fi
}

config_get_bool() {
	# $1=var $2=section $3=option $4=default -> 1 atau 0
	local __v
	config_get __v "$2" "$3" "$4"
	case "$__v" in
		1|on|true|yes|enabled) __v=1 ;;
		*) __v=0 ;;
	esac
	eval "$1=\"\$__v\""
}

config_foreach() {
	# $1=function $2=type — panggil function dengan nama section, sesuai urutan file
	local _fn="$1" _type="$2" _list _sec
	_list="$(mktemp)"
	awk -v type="$_type" '
		/^config[ \t]/ {
			t = $2; s = $0; sub(/^config[ \t]+[^ \t]+[ \t]+/, "", s); gsub(/['\''"]/, "", s)
			if (t == type) print s
		}
	' "$_CFG_FILE" > "$_list"
	while IFS= read -r _sec; do
		[ -n "$_sec" ] && "$_fn" "$_sec"
	done < "$_list"
	rm -f "$_list"
}

config_list_foreach() {
	# $1=section $2=option $3=function
	local _sec="$1" _opt="$2" _fn="$3" _list _val
	_list="$(mktemp)"
	_section_block "$_sec" | awk -v opt="$_opt" '
		$1 == "list" && $2 == opt {
			s = $0; sub(/^[ \t]*list[ \t]+[^ \t]+[ \t]+/, "", s); print s
		}
	' > "$_list"
	while IFS= read -r _val; do
		[ -n "$_val" ] && "$_fn" "$(_unquote "$_val")"
	done < "$_list"
	rm -f "$_list"
}
