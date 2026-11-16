#!/usr/bin/env bash
# Prints the ERC-8021 (Schema 0) attribution suffix for BUILDER_CODE, as hex without 0x, or nothing when
# BUILDER_CODE is not set. Several codes: join them with commas. The same bytes as sdk/attribution.ts.
#
#   data = calldata + suffix
#   cast send "$HOOK" "$(cast calldata 'settle((address,address,uint24,int24,address))' "$KEY")$(script/suffix.sh)"
set -eu
codes="${BUILDER_CODE:-}"
[ -n "$codes" ] || exit 0
case "$codes" in *[!\ -~]*) echo "BUILDER_CODE must be 7-bit ASCII" >&2; exit 1 ;; esac
[ "${#codes}" -le 255 ] || { echo "BUILDER_CODE is longer than 255 bytes" >&2; exit 1; }
printf '%s%02x00%s\n' "$(printf '%s' "$codes" | xxd -p | tr -d '\n')" "${#codes}" "80218021802180218021802180218021"
