#!/usr/bin/env bash
set -euo pipefail

if ! command -v python3 >/dev/null 2>&1 || ! python3 -c 'import sys; sys.exit(sys.version_info < (3, 8))'; then
    printf '%s\n' 'Требуется Python 3.8 или новее.' >&2
    exit 1
fi

if [[ -n ${BASH_SOURCE[0]:-} ]]; then
    root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
    if [[ -f "$root/script.py" && -f "$root/app/version" ]]; then
        exec python3 "$root/script.py" "$@"
    fi
fi

if ! command -v curl >/dev/null 2>&1; then
    printf '%s\n' 'Требуется curl.' >&2
    exit 1
fi

temp="$(mktemp -d)"
trap 'rm -f -- "$temp/script.py"; rmdir -- "$temp"' EXIT
curl -fsSL --retry 2 --connect-timeout 15 --max-time 120 'https://raw.githubusercontent.com/RegentsVoice/wakfu-russian-localization/main/script.py' -o "$temp/script.py"
python3 "$temp/script.py" --remote "$@"
