#!/bin/sh
# import-link.sh - impor node dari teks tempel (link akun), thin wrapper import-sub.sh
# Pemakaian: import-link.sh "<teks>"   (atau: printf '%s' "<teks>" | import-link.sh)
# Menulis teks ke file temp lalu memanggil import-sub.sh dengan file itu;
# output JSON {added, skipped, errors} diteruskan apa adanya ke stdout.
# Parser (vless://, vmess://, trojan://, ss://, blob base64) TIDAK
# diduplikasi — semuanya di import-sub.sh. Dipakai tombol "Import Akun"
# di LuCI Node (textarea modal). Butuh: import-sub.sh, jq.
# v1.0.0-23.

LIBEXEC="${TMW_LIBEXEC:-/usr/libexec/tunnel-multiwan}"

TEXT="$1"
if [ -z "$TEXT" ] && [ ! -t 0 ]; then
	TEXT="$(cat)"
fi
[ -n "$TEXT" ] || { echo '{"added":0,"skipped":0,"errors":["tidak ada teks/link"]}' ; exit 1; }

W="$(mktemp -d /tmp/tmw-link.XXXXXX)" || exit 1
trap 'rm -rf "$W"' EXIT INT TERM
printf '%s' "$TEXT" > "$W/links.txt"

"$LIBEXEC/import-sub.sh" "$W/links.txt"
exit $?
