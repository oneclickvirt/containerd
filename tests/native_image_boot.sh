#!/usr/bin/env bash
# Exercise the actual release archive in a private containerd namespace.
set -euo pipefail
archive=${1:?expected release archive}
image=${2:?expected image reference}
platform="linux/${3:?expected architecture}"
namespace="verify-guest-$$-$RANDOM"
client() { ctr --namespace "$namespace" "$@"; }
cleanup() {
    local id
    for id in check a b; do
        client tasks rm --force "$id" >/dev/null 2>&1 || true
        client containers rm "$id" >/dev/null 2>&1 || true
    done
    client images list -q | while read -r id; do client images rm --sync "$id"; done
    ctr namespaces rm "$namespace"
}
fingerprint() {
    local deadline=$((SECONDS + 90))
    until client tasks exec --exec-id "check-$RANDOM" "$1" /bin/sh -ec '
        test -s /etc/os-release
        test -s /etc/ssh/ssh_host_ed25519_key
        grep -Eq ":0016 .* 0A " /proc/net/tcp /proc/net/tcp6
        sha256sum /etc/ssh/ssh_host_ed25519_key.pub
    '; do
        if (( SECONDS >= deadline )); then
            echo "Guest SSH unavailable on $platform" >&2
            return 1
        fi
        sleep 2
    done
}
ctr namespaces create "$namespace"
trap cleanup EXIT
client images import --platform "$platform" "$archive"
# shellcheck disable=SC2016 # Expand file paths in the guest.
client run --platform "$platform" --rm "$image" check /bin/sh -ec '
    for file in /etc/ssh/ssh_host_*; do
        if [ -e "$file" ]; then echo "Image contains a host key" >&2; exit 1; fi
    done'
client run --platform "$platform" -d "$image" a
first=$(fingerprint a)
client tasks rm --force a
client tasks start -d a
restarted=$(fingerprint a)
[[ -n $first && $first == "$restarted" ]] || { echo 'Host key changed after restart' >&2; exit 1; }
client run --platform "$platform" -d "$image" b
second=$(fingerprint b)
[[ -n $second && $first != "$second" ]] || { echo 'Guests share a host key' >&2; exit 1; }
echo "$platform guest boot, SSH, restart and host key isolation passed"
