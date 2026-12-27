#!/bin/bash
# BEGIN shared image_mirror.sh (keep in sync with scripts/image_mirror.sh)
#!/bin/sh
# Shared POSIX helpers for node-first image downloads.
# Existing callers pass their CDN and upstream URLs after the node candidate.

: "${DUFS_MIRROR_BASE:=${ONECLICKVIRT_IMAGE_MIRROR_URL:-https://www.spiritlhl.com}}"

image_mirror_system() {
    _mirror_name=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr '-' '_')
    for _mirror_os in rockylinux almalinux openwrt openeuler opensuse archlinux debian ubuntu alpine centos oracle fedora gentoo kali void freebsd devuan windows macos; do
        case "$_mirror_name" in
            *"$_mirror_os"*) printf '%s\n' "$_mirror_os"; return 0 ;;
        esac
    done
    printf '%s\n' misc
}

image_mirror_arch() {
    _mirror_name=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
    case "$_mirror_name" in
        *arm64*|*aarch64*) printf '%s\n' arm64 ;;
        *armv7*|*armhf*|*arm_*) printf '%s\n' arm ;;
        *) printf '%s\n' amd64 ;;
    esac
}

image_mirror_path_for_release() {
    _mirror_repo=$1
    _mirror_tag=$2
    _mirror_asset=$3
    case "$_mirror_repo" in
        template) printf 'pve/kvm/macos/amd64/%s\n' "$_mirror_asset"; return 0 ;;
        pve_kvm_images|kvm_images) _mirror_root=pve/kvm ;;
        pve_lxc_images|lxc_amd64_images|lxc_arm_images) _mirror_root=pve/lxc ;;
        incus_images|lxd_images)
            _mirror_kind=lxc
            case "$(printf '%s %s' "$_mirror_tag" "$_mirror_asset" | tr '[:upper:]' '[:lower:]')" in *kvm*) _mirror_kind=kvm ;; esac
            _mirror_root=${_mirror_repo%_images}/$_mirror_kind
            ;;
        docker|containerd|podman) _mirror_root=runtime/$_mirror_repo ;;
        *) return 1 ;;
    esac
    printf '%s/%s/%s/%s\n' "$_mirror_root" "$(image_mirror_system "$_mirror_asset")" "$(image_mirror_arch "$_mirror_asset")" "$_mirror_asset"
}

image_mirror_url() {
    [ "${ONECLICKVIRT_IMAGE_MIRROR_DISABLE:-false}" != true ] || return 0
    printf '%s/%s\n' "${DUFS_MIRROR_BASE%/}" "${1#/}"
}

# Print node URL, then every supplied CDN/upstream URL in the original order.
image_mirror_candidates_for_release() {
    _mirror_path=$(image_mirror_path_for_release "$1" "$2" "$3") || return 1
    image_mirror_url "$_mirror_path"
    shift 3
    for _mirror_url in "$@"; do
        [ -n "$_mirror_url" ] && printf '%s\n' "$_mirror_url"
    done
}

# Infer a release candidate list from an original URL.  CDN wrappers used by
# existing scripts often contain the GitHub URL after the CDN prefix; those
# wrappers are retained after the node candidate.
image_mirror_candidates_for_url() {
    _mirror_url=$1
    case "$_mirror_url" in
        *https://github.com/oneclickvirt/*/releases/download/*)
            _mirror_origin=${_mirror_url#*https://github.com/oneclickvirt/}
            _mirror_repo=${_mirror_origin%%/*}
            _mirror_release=${_mirror_origin#*/releases/download/}
            _mirror_tag=${_mirror_release%%/*}
            _mirror_asset=${_mirror_release#*/}
            if _mirror_path=$(image_mirror_path_for_release "$_mirror_repo" "$_mirror_tag" "$_mirror_asset"); then
                image_mirror_url "$_mirror_path"
            fi
            printf '%s\n' "$_mirror_url"
            _mirror_canonical="https://github.com/oneclickvirt/${_mirror_origin}"
            [ "$_mirror_canonical" = "$_mirror_url" ] || printf '%s\n' "$_mirror_canonical"
            ;;
        *https://cnb.cool/oneclickvirt/template/-/git/raw/*/macos/*)
            _mirror_asset=${_mirror_url##*/}
            image_mirror_url "pve/kvm/macos/amd64/$_mirror_asset"
            printf '%s\n' "$_mirror_url"
            _mirror_canonical="https://cnb.cool/oneclickvirt/template/-/git/raw/${_mirror_url#*https://cnb.cool/oneclickvirt/template/-/git/raw/}"
            [ "$_mirror_canonical" = "$_mirror_url" ] || printf '%s\n' "$_mirror_canonical"
            ;;
        *https://cnb.cool/oneclickvirt/template/-/lfs/*)
            _mirror_canonical="https://cnb.cool/oneclickvirt/template/-/lfs/${_mirror_url#*https://cnb.cool/oneclickvirt/template/-/lfs/}"
            image_mirror_url "__mirror/resolve?source=$_mirror_canonical"
            printf '%s\n' "$_mirror_url"
            [ "$_mirror_canonical" = "$_mirror_url" ] || printf '%s\n' "$_mirror_canonical"
            ;;
        *)
            printf '%s\n' "$_mirror_url"
            if [ -n "${cdn_success_url:-}" ]; then
                case "$_mirror_url" in
                    "$cdn_success_url"https://*) printf '%s\n' "${_mirror_url#"$cdn_success_url"}" ;;
                esac
            fi
            ;;
    esac
}

# Download with the node first.  The output is replaced only after a complete
# successful transfer; callers retain their historical fallback URLs.
image_mirror_download_release() (
    _mirror_output=$1
    _mirror_repo=$2
    _mirror_tag=$3
    _mirror_asset=$4
    shift 4
    image_mirror_download_candidates "$_mirror_output" <<EOF_CANDIDATES
$(image_mirror_candidates_for_release "$_mirror_repo" "$_mirror_tag" "$_mirror_asset" "$@")
EOF_CANDIDATES
)

image_mirror_download_url() (
    _mirror_output=$1
    _mirror_url=$2
    shift 2
    image_mirror_download_candidates "$_mirror_output" "$@" <<EOF_CANDIDATES
$(image_mirror_candidates_for_url "$_mirror_url")
EOF_CANDIDATES
)

# A subshell owns its temporary-file trap, leaving the caller's traps intact.
image_mirror_download_candidates() (
    _mirror_output=$1
    _mirror_attempts=${2:-4}
    _mirror_delay=1
    shift "$#"
    _mirror_seen='|'
    while IFS= read -r _mirror_candidate; do
        [ -n "$_mirror_candidate" ] || continue
        case "$_mirror_seen" in *"|$_mirror_candidate|"*) continue ;; esac
        _mirror_seen="$_mirror_seen$_mirror_candidate|"
        set -- "$@" "$_mirror_candidate"
    done

    _mirror_tmp=$(mktemp "${_mirror_output}.dufs.XXXXXX") || return 1
    trap 'rm -f -- "$_mirror_tmp"' 0
    trap 'exit 130' INT
    trap 'exit 143' TERM
    _mirror_unreachable=false
    while [ "$_mirror_attempts" -gt 0 ] && [ "$#" -gt 0 ]; do
        # Each candidate gets one attempt before any transient failures are retried.
        for _mirror_candidate do
            shift
            case "$_mirror_candidate" in
                "${DUFS_MIRROR_BASE%/}/"*)
                    [ "$_mirror_unreachable" = false ] || continue
                    _mirror_primary=true
                    _mirror_connect=${DUFS_MIRROR_CONNECT_TIMEOUT:-3}
                    _mirror_idle=${DUFS_MIRROR_IDLE_TIMEOUT:-10}
                    ;;
                *)
                    _mirror_primary=false
                    _mirror_connect=${DUFS_FALLBACK_CONNECT_TIMEOUT:-8}
                    _mirror_idle=${DUFS_FALLBACK_IDLE_TIMEOUT:-20}
                    ;;
            esac

            printf '[image-mirror] trying %s\n' "$_mirror_candidate" >&2
            if _mirror_http=$(curl -fL --retry 0 --connect-timeout "$_mirror_connect" \
                --speed-time "$_mirror_idle" --speed-limit 1024 \
                --max-time "${DUFS_DOWNLOAD_MAX_TIME:-86400}" -w '%{http_code}' \
                -o "$_mirror_tmp" -- "$_mirror_candidate"); then
                if [ -s "$_mirror_tmp" ] &&
                    ! LC_ALL=C head -c 512 "$_mirror_tmp" | LC_ALL=C grep -aEiq '<!doctype[[:space:]]+html|<html([[:space:]>]|$)'; then
                    mv -f -- "$_mirror_tmp" "$_mirror_output"
                    return $?
                fi
                printf '[image-mirror] empty or HTML response from %s\n' "$_mirror_candidate" >&2
            else
                _mirror_rc=$?
                if [ "$_mirror_primary" = true ]; then
                    case "$_mirror_rc" in
                        5|6|7|28|35|60) _mirror_unreachable=true ;;
                    esac
                else
                    case "$_mirror_rc:$_mirror_http" in
                        5:*|6:*|7:*|18:*|28:*|35:*|52:*|55:*|56:*|22:408|22:429|22:5??)
                            set -- "$@" "$_mirror_candidate"
                            ;;
                    esac
                fi
            fi
            rm -f -- "$_mirror_tmp"
        done
        _mirror_attempts=$((_mirror_attempts - 1))
        if [ "$_mirror_attempts" -gt 0 ] && [ "$#" -gt 0 ]; then
            sleep "$_mirror_delay"
            _mirror_delay=$((_mirror_delay * 2))
        fi
    done
    printf '[image-mirror] all candidates failed for %s\n' "$_mirror_output" >&2
    return 1
)
# END shared image_mirror.sh
# from
# https://github.com/oneclickvirt/containerd
# 2026.08.30

# Usage:
# ./onecontainerd.sh <name> <cpu> <memory_mb> <password> <sshport> <startport> <endport> [independent_ipv6:y/n] [system] [disk_gb]

set -euo pipefail

_red() { echo -e "\033[31m\033[01m$*\033[0m"; }
_green() { echo -e "\033[32m\033[01m$*\033[0m"; }
_yellow() { echo -e "\033[33m\033[01m$*\033[0m"; }
_blue() { echo -e "\033[36m\033[01m$*\033[0m"; }
export DEBIAN_FRONTEND=noninteractive
if [[ "${ONECLICKVIRT_TESTING:-}" != "1" ]]; then
    export PATH="/usr/local/bin:/usr/bin:/bin:$PATH"
fi
SCRIPT_SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ "${ONECLICKVIRT_TESTING:-}" != "1" ]] && [ "$(id -u)" != "0" ]; then
    _red "This script must be run as root" 1>&2
    exit 1
fi

# ======== 参数 ========
name="${1:-test}"
cpu="${2:-1}"
memory="${3:-512}"
passwd="${4:-}"
sshport="${5:-25000}"
startport="${6:-34975}"
endport="${7:-35000}"
independent_ipv6="${8:-N}"
system="${9:-debian}"
disk="${10:-0}"

generate_password() {
    local password=""
    if command -v openssl >/dev/null 2>&1; then
        password=$(openssl rand -hex 16 2>/dev/null || true)
    fi
    if [[ -z "$password" ]] && [[ -r /dev/urandom ]] && command -v od >/dev/null 2>&1; then
        password=$(od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')
    fi
    if [[ -z "$password" ]]; then
        password=$(printf '%s%s' "$(date +%s%N)" "$RANDOM" | md5sum 2>/dev/null | awk '{print substr($1,1,32)}')
    fi
    if [[ -z "$password" ]]; then
        password="${RANDOM}${RANDOM}${RANDOM}${RANDOM}"
    fi
    printf '%s\n' "${password:0:32}"
}

valid_nonnegative_integer() { [[ "$1" =~ ^[0-9]+$ ]]; }
valid_positive_integer() { [[ "$1" =~ ^[1-9][0-9]*$ ]]; }
valid_cpu_value() {
    [[ "$1" =~ ^([0-9]+([.][0-9]+)?|[.][0-9]+)$ ]] || return 1
    [[ "$1" =~ ^0*([.]0*)?$ ]] && return 1
    return 0
}
print_supported_container_systems() {
    _yellow "Supported system values: ubuntu / debian / alpine / almalinux / rockylinux / openeuler"
    _yellow "Supported version aliases: ubuntu22, ubuntu22.04, ubuntu/22.04, debian12, debian/12, alpine/latest, almalinux9, alma9, rockylinux9, rocky9, openeuler22.03, openeuler/22.03"
}
normalize_container_system() {
    local raw="${1:-}"
    local compact
    compact=$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]' | sed -E 's#[/:._-]##g')
    case "$compact" in
        ubuntu|ubuntu22|ubuntu2204)
            printf 'ubuntu\n'
            ;;
        debian|debian12)
            printf 'debian\n'
            ;;
        alpine|alpinelatest)
            printf 'alpine\n'
            ;;
        almalinux|almalinux9|alma|alma9)
            printf 'almalinux\n'
            ;;
        rockylinux|rockylinux9|rocky|rocky9)
            printf 'rockylinux\n'
            ;;
        openeuler|openeuler22|openeuler2203)
            printf 'openeuler\n'
            ;;
        *)
            return 1
            ;;
    esac
}
valid_port() {
    [[ "$1" =~ ^[0-9]+$ ]] || return 1
    local port_num=$((10#$1))
    (( port_num >= 1 && port_num <= 65535 ))
}

validate_inputs() {
    if [[ ! "$name" =~ ^[a-zA-Z][a-zA-Z0-9_.-]*$ ]]; then
        _red "Invalid container name '${name}'. Use letters, numbers, dots, underscores, or hyphens; start with a letter."
        exit 1
    fi
    if [[ -z "$passwd" ]]; then
        passwd=$(generate_password)
        _yellow "No password provided, generated a random root password."
    fi
    if [[ "$passwd" == *$'\n'* || "$passwd" == *$'\r'* ]]; then
        _red "Invalid password: newline characters are not supported."
        exit 1
    fi
    if ! valid_cpu_value "$cpu"; then
        _red "Invalid CPU value '${cpu}'. Expected a positive number, e.g. 1 or 0.5."
        exit 1
    fi
    if ! valid_positive_integer "$memory"; then
        _red "Invalid memory '${memory}'. Expected a positive integer in MB."
        exit 1
    fi
    if ! valid_port "$sshport" || ! valid_port "$startport" || ! valid_port "$endport"; then
        _red "Invalid port. sshport/startport/endport must be in 1-65535."
        exit 1
    fi
    sshport=$((10#$sshport))
    startport=$((10#$startport))
    endport=$((10#$endport))
    if (( startport > endport )); then
        _red "Invalid port range: startport (${startport}) must be <= endport (${endport})."
        exit 1
    fi
    if (( sshport >= startport && sshport <= endport )); then
        _red "Invalid port mapping: sshport (${sshport}) overlaps the public port range (${startport}-${endport})."
        exit 1
    fi
    local requested_system="$system"
    local normalized_system
    if ! normalized_system=$(normalize_container_system "$requested_system"); then
        _red "Unsupported container system '${requested_system}'."
        print_supported_container_systems
        exit 1
    fi
    if [[ "$(printf '%s' "$requested_system" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" != "$normalized_system" ]]; then
        _blue "Normalized container system '${requested_system}' to '${normalized_system}'"
    fi
    system="$normalized_system"
    if ! valid_nonnegative_integer "$disk"; then
        _red "Invalid disk limit '${disk}'. Expected a non-negative integer in GB."
        exit 1
    fi
    case "${independent_ipv6,,}" in
        y|yes|true|1) independent_ipv6="y" ;;
        *) independent_ipv6="n" ;;
    esac
}

validate_inputs

# ======== 系统检测 ========
REGEX=("debian" "ubuntu" "centos|red hat|kernel|oracle linux|alma|rocky" "'amazon linux'" "fedora" "arch" "alpine")
RELEASE=("Debian" "Ubuntu" "CentOS" "CentOS" "Fedora" "Arch" "Alpine")
# shellcheck disable=SC2034
PACKAGE_UPDATE=(
    "! apt-get update && apt-get --fix-broken install -y && apt-get update"
    "apt-get update"
    "yum -y update"
    "yum -y update"
    "yum -y update"
    "pacman -Sy"
    "apk update"
)
PACKAGE_INSTALL=(
    "apt-get -y install"
    "apt-get -y install"
    "yum -y install"
    "yum -y install"
    "yum -y install"
    "pacman -Sy --noconfirm"
    "apk add --no-cache"
)

CMD=(
    "$(grep -i pretty_name /etc/os-release 2>/dev/null | cut -d \" -f2 || true)"
    "$(hostnamectl 2>/dev/null | grep -i system | cut -d : -f2 || true)"
    "$(lsb_release -sd 2>/dev/null || true)"
    "$(grep -i description /etc/lsb-release 2>/dev/null | cut -d \" -f2 || true)"
    "$(grep . /etc/redhat-release 2>/dev/null || true)"
    "$(grep . /etc/issue 2>/dev/null | cut -d \\ -f1 | sed '/^[ ]*$/d' || true)"
    "$(grep . /etc/alpine-release 2>/dev/null || true)"
)
SYSTEM=""
SYS="${CMD[0]}"
[[ -n $SYS ]] || SYS="${CMD[1]}"
[[ -n $SYS ]] || SYS="${CMD[2]}"
[[ -n $SYS ]] || SYS="${CMD[3]}"
[[ -n $SYS ]] || SYS="${CMD[4]}"
[[ -n $SYS ]] || SYS="${CMD[5]}"
[[ -n $SYS ]] || SYS="${CMD[6]}"
if [[ "${ONECLICKVIRT_TESTING:-}" == "1" ]]; then
    SYSTEM="${CONTAINERD_TEST_HOST_SYSTEM:-Debian}"
    int=0
else
    for ((int = 0; int < ${#REGEX[@]}; int++)); do
        if [[ $(echo "$SYS" | tr '[:upper:]' '[:lower:]') =~ ${REGEX[int]} ]]; then
            SYSTEM="${RELEASE[int]}"
            [[ -n $SYSTEM ]] && break
        fi
    done
fi
if [[ -z "$SYSTEM" ]]; then
    _red "ERROR: The script does not support the current system!"
    exit 1
fi

# ======== 架构及 CDN ========
ARCH_UNAME=$(uname -m)
case "$ARCH_UNAME" in
    x86_64)  ARCH_TYPE="amd64" ;;
    aarch64) ARCH_TYPE="arm64" ;;
    *)       ARCH_TYPE="amd64" ;;
esac
# 读取安装时保存的架构
if [[ -f /usr/local/bin/containerd_arch ]]; then
    ARCH_TYPE=$(cat /usr/local/bin/containerd_arch)
fi

# CDN
WITHOUTCDN_UPPER=$(echo "${WITHOUTCDN:-}" | tr '[:lower:]' '[:upper:]')
WITHOUT_CDN="false"
if [[ "$WITHOUTCDN_UPPER" == "TRUE" ]]; then
    WITHOUT_CDN="true"
fi

cdn_urls=("https://cdn0.spiritlhl.top/" "http://cdn1.spiritlhl.net/" "http://cdn2.spiritlhl.net/" "http://cdn3.spiritlhl.net/" "http://cdn4.spiritlhl.net/")
cdn_success_url=""

check_cdn() {
    local o_url=$1
    local shuffled_cdn_urls=("${cdn_urls[@]}")
    if command -v shuf >/dev/null 2>&1; then
        mapfile -t shuffled_cdn_urls < <(printf '%s\n' "${cdn_urls[@]}" | shuf)
    fi
    for cdn_url in "${shuffled_cdn_urls[@]}"; do
        if curl -4 -sL -k "${cdn_url}${o_url}" --max-time 6 | grep -q "success" >/dev/null 2>&1; then
            export cdn_success_url="$cdn_url"
            return
        fi
        sleep 0.5
    done
    export cdn_success_url=""
}

check_cdn_file() {
    if [[ "$WITHOUT_CDN" == "true" ]]; then
        export cdn_success_url=""
        _yellow "WITHOUTCDN=TRUE detected, CDN acceleration disabled"
        return
    fi
    check_cdn "https://raw.githubusercontent.com/spiritLHLS/ecs/main/back/test"
    if [ -n "$cdn_success_url" ]; then
        _yellow "CDN available, using CDN: $cdn_success_url"
    else
        _yellow "No CDN available, using direct connection"
    fi
}

check_cdn_file

# ======== 检查 btrfs 存储驱动支持 ========
check_storage_driver() {
    btrfs_support="N"
    storage_driver="overlayfs"
    if [ -f /usr/local/bin/containerd_storage_driver ]; then
        storage_driver=$(cat /usr/local/bin/containerd_storage_driver)
    fi
    if [ "$storage_driver" = "btrfs" ]; then
        btrfs_support="Y"
        _green "Detected btrfs snapshotter, disk size limitation is supported"
        _green "检测到 btrfs 快照器，支持硬盘大小限制"
    else
        btrfs_support="N"
        if [ "$disk" != "0" ]; then
            _yellow "Current snapshotter ($storage_driver) does not support disk size limitation, ignoring disk parameter"
            _yellow "当前快照器（${storage_driver}）不支持硬盘大小限制，忽略硬盘参数"
            disk="0"
        fi
    fi
}

check_storage_driver

# ======== 公网 IP 检测 ========
IPV4=""
check_ipv4() {
    local API_NET=("https://ip.sb" "https://ipget.net" "https://ip.ping0.cc" "https://ip4.seeip.org" "https://api.my-ip.io/ip" "https://ipv4.icanhazip.com" "https://api.ipify.org")
    for p in "${API_NET[@]}"; do
        local response
        response=$(curl -s4m8 "$p" 2>/dev/null | tr -d '[:space:]' || true)
        if [[ -n "$response" ]] && echo "$response" | grep -qE '^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$'; then
            IPV4="$response"
            return 0
        fi
        sleep 0.5
    done
    # fallback：从路由获取本机 IP
    IPV4=$(ip route get 8.8.8.8 2>/dev/null | awk 'NR==1{for(i=1;i<=NF;i++) if($i=="src") print $(i+1)}' || true)
}

if [[ "${ONECLICKVIRT_TESTING:-}" == "1" ]]; then
    IPV4="${CONTAINERD_TEST_IPV4:-192.0.2.1}"
else
    check_ipv4
fi

# ======== 检查 nerdctl ========
if ! command -v nerdctl >/dev/null 2>&1 && [[ ! -x /usr/local/bin/nerdctl ]]; then
    _red "nerdctl not found. Please run containerdinstall.sh first."
    exit 1
fi

# ======== IPv6 检测 ========
IPV6_ENABLED=false
containerd_ipv6_ready() {
    local network_mode ndp_required ready_required state_dir cni_config
    state_dir="${CONTAINERD_IPV6_STATE_DIR:-/usr/local/bin}"
    cni_config="${CONTAINERD_CNI_IPV6_CONFIG:-/etc/cni/net.d/11-containerd-ipv6.conflist}"
    [[ -f "${state_dir}/containerd_ipv6_enabled" ]] || return 1
    [[ "$(cat "${state_dir}/containerd_ipv6_enabled" 2>/dev/null)" == "true" ]] || return 1
    [[ -s "${state_dir}/containerd_ipv6_subnet" ]] || return 1
    [[ -f "$cni_config" ]] || return 1
    command -v nerdctl >/dev/null 2>&1 || return 1
    network_mode=$(tr -d '[:space:]' <"${state_dir}/containerd_ipv6_network_mode" 2>/dev/null || true)
    # Older installations have no NDP state file, so retain their existing
    # responder requirement. New NAT66 and routed non-Ethernet installations
    # explicitly record false and must not be downgraded to IPv4.
    ndp_required=true
    if [[ -s "${state_dir}/containerd_ipv6_ndp_required" ]]; then
        ndp_required=$(tr -d '[:space:]' <"${state_dir}/containerd_ipv6_ndp_required" 2>/dev/null || true)
    fi
    if [[ "$network_mode" != "nat" && "$ndp_required" != "false" ]]; then
        [[ "$(nerdctl inspect -f '{{.State.Status}}' ndpresponder 2>/dev/null || true)" == "running" ]] || return 1
        # New installers write this marker only after ndpresponder has opened
        # its capture socket. Missing markers retain compatibility with an
        # already-working installation created by an older release.
        ready_required=false
        if [[ -s "${state_dir}/containerd_ipv6_ndp_ready_required" ]]; then
            ready_required=$(tr -d '[:space:]' <"${state_dir}/containerd_ipv6_ndp_ready_required" 2>/dev/null || true)
        fi
        [[ "$ready_required" != true || -s "${state_dir}/containerd_ipv6_ndp_ready" ]] || return 1
    fi
    return 0
}
if containerd_ipv6_ready; then
    IPV6_ENABLED=true
else
    _yellow "Independent IPv6 is not ready; using the managed IPv4 CNI network"
fi

# ======== lxcfs 检测（提供 /proc 虚假值） ========
lxcfs_volume_args=()
for dir in /var/lib/lxcfs/proc /var/lib/lxcfs; do
    if [[ -d "$dir/proc" ]]; then
        lxcfs_volume_args=(
            -v "${dir}/proc/cpuinfo:/proc/cpuinfo:rw"
            -v "${dir}/proc/diskstats:/proc/diskstats:rw"
            -v "${dir}/proc/meminfo:/proc/meminfo:rw"
            -v "${dir}/proc/stat:/proc/stat:rw"
            -v "${dir}/proc/uptime:/proc/uptime:rw"
        )
        break
    fi
done

# ======== 下载并加载镜像 ========
get_arch() {
    echo "$ARCH_TYPE"
}

get_platform() {
    case "$(get_arch)" in
        amd64) echo "linux/amd64" ;;
        arm64) echo "linux/arm64" ;;
        arm)   echo "linux/arm/v7" ;;
        *)     echo "linux/amd64" ;;
    esac
}

image_ref_exists() {
    local img="$1"
    nerdctl image inspect "$img" >/dev/null 2>&1 || \
        nerdctl image inspect "docker.io/$img" >/dev/null 2>&1
}

repair_oci_archive_platform() {
    local tar_gz_path="$1"
    local platform="$2"
    local platform_path arch variant=""
    if [[ "$platform" != linux/* ]]; then
        _yellow "Unsupported image platform: $platform"
        return 1
    fi
    platform_path="${platform#linux/}"
    arch="${platform_path%%/*}"
    if [[ "$platform_path" == */* ]]; then
        variant="${platform_path#*/}"
        if [[ "$variant" == */* || -z "$variant" ]]; then
            _yellow "Unsupported image platform variant: $platform"
            return 1
        fi
    fi
    local validator="${CONTAINERD_ARCHIVE_VALIDATOR:-${SCRIPT_SOURCE_DIR}/validate_image_archive.py}"
    local validator_tmp=""
    if [[ ! -s "$validator" ]]; then
        validator="/root/scripts/validate_image_archive.py"
    fi
    if [[ ! -s "$validator" ]]; then
        validator="/tmp/oneclickvirt-validate-image-archive.py"
        validator_tmp="${validator}.tmp.$$"
        local validator_url="https://raw.githubusercontent.com/oneclickvirt/containerd/main/scripts/validate_image_archive.py"
        if ! curl -fsSL --connect-timeout 10 --max-time 60 "$validator_url" -o "$validator_tmp" || \
           [[ ! -s "$validator_tmp" ]]; then
            rm -f "$validator_tmp"
            _yellow "Image archive validator is unavailable; refusing to load an unverified archive"
            return 1
        fi
        mv -f "$validator_tmp" "$validator"
        chmod 700 "$validator"
    fi
    if ! command -v python3 >/dev/null 2>&1; then
        _yellow "python3 not available; refusing to load an unverified archive"
        return 1
    fi
    local validator_args=(--archive "$tar_gz_path" --arch "$arch")
    if [[ -n "$variant" ]]; then
        validator_args+=(--variant "$variant")
    fi
    python3 "$validator" "${validator_args[@]}"
}

load_image_archive() {
    local tar_path="$1"
    local platform="$2"

    # Validate and repair platform metadata before handing the archive to the
    # runtime. A malformed descriptor must never reach nerdctl: older versions
    # turn a null digest into a misleading blobs/sha256/null lookup.
    if ! repair_oci_archive_platform "$tar_path" "$platform"; then
        _yellow "Image archive validation failed for ${tar_path}; refusing to load it"
        return 1
    fi

    # Step 2: Try nerdctl load with explicit --platform
    if nerdctl load --platform="$platform" --input="$tar_path"; then
        return 0
    fi

    # Step 3: Try nerdctl load with --all-platforms (may pick the only one available)
    _yellow "nerdctl load --platform failed, trying --all-platforms..."
    if nerdctl load --all-platforms --input="$tar_path"; then
        return 0
    fi

    # Step 4: Fall back to ctr import with explicit --platform
    _yellow "nerdctl load --all-platforms also failed, trying ctr import with --local and explicit platform..."
    if command -v ctr >/dev/null 2>&1; then
        # ctr images import doesn't handle .tar.gz directly; decompress first
        local tmp_tar="${tar_path%.gz}"
        if [[ "$tar_path" == *.gz ]]; then
            gzip -dc "$tar_path" > "$tmp_tar"
            if ctr images import --local --platform "$platform" "$tmp_tar"; then
                rm -f "$tmp_tar"
                return 0
            fi
            rm -f "$tmp_tar"
        elif ctr images import --local --platform "$platform" "$tar_path"; then
            return 0
        fi
    fi

    return 1
}

download_and_load_image() {
    local system_type="$1"
    local arch
    arch=$(get_arch)
    local platform
    platform=$(get_platform)
    local tar_filename="spiritlhl_${system_type}_${arch}.tar.gz"
    # 本仓库 tar 包加载后的标准镜像名（docker.io/spiritlhl/<sys>:latest）
    local canonical_image="spiritlhl/${system_type}:latest"
    # 默认优先使用 GitHub Releases 离线包。公开仓库当前没有 GHCR Packages，
    # 只有显式设置 CONTAINERD_IMAGE_REGISTRY 时才启用 registry 回退。
    local image_registry="${CONTAINERD_IMAGE_REGISTRY:-}"
    local release_base="${CONTAINERD_IMAGE_RELEASE_BASE:-https://github.com/oneclickvirt/containerd/releases/download}"

    # 检查镜像是否已存在
    if image_ref_exists "${canonical_image}"; then
        _green "Image ${canonical_image} already exists, skipping download"
        export image_name="${canonical_image}"
        return 0
    fi

    local release_url="${release_base%/}/${system_type}/${tar_filename}"
    local download_url="$release_url"
    if [[ -n "$cdn_success_url" && "$release_url" == https://github.com/* ]]; then
        download_url="${cdn_success_url}${release_url}"
    fi
    _yellow "Downloading image tarball: $download_url"

    if image_mirror_download_url "/tmp/${tar_filename}" "$download_url" && \
       [[ -f "/tmp/${tar_filename}" ]] && [[ -s "/tmp/${tar_filename}" ]]; then
        _yellow "Loading image from tar..."
        if load_image_archive "/tmp/${tar_filename}" "$platform"; then
            rm -f "/tmp/${tar_filename}"
            # 确保最终使用统一镜像名。不同 nerdctl 版本可能保存为 docker.io/spiritlhl/...
            if image_ref_exists "${canonical_image}"; then
                :
            elif image_ref_exists "docker.io/${canonical_image}"; then
                nerdctl tag "docker.io/${canonical_image}" "${canonical_image}" 2>/dev/null || true
            fi
            export image_name="${canonical_image}"
            _green "Image loaded: ${image_name}"
            return 0
        else
            _yellow "Failed to load tar, removing..."
            rm -f "/tmp/${tar_filename}"
        fi
    else
        _yellow "CDN/direct download failed for ${download_url}"
        rm -f "/tmp/${tar_filename}" 2>/dev/null
    fi

    # Registry 回退只在显式指定 CONTAINERD_IMAGE_REGISTRY 时启用，避免默认 GHCR 403/404 拖慢并误导。
    if [[ -n "$image_registry" ]]; then
        local primary_image="${image_registry}:${system_type}"
        local arch_image="${image_registry}:${system_type}-${arch}"
        local pull_candidates=("$primary_image" "$arch_image")
        local remote_image
        for remote_image in "${pull_candidates[@]}"; do
            _yellow "Trying to pull image: $remote_image"
            if nerdctl pull --platform="$platform" "$remote_image"; then
                nerdctl tag "$remote_image" "${canonical_image}" 2>/dev/null || true
                export image_name="${canonical_image}"
                _green "Image pulled: ${remote_image}"
                return 0
            fi
        done
    fi

    _red "Failed to obtain image for ${system_type}"
    exit 1
}

# ======== 持久化 iptables/ip6tables 规则 ========
persist_iptables_rules() {
    if [[ "${ONECLICKVIRT_TESTING:-}" == "1" ]]; then
        _green "iptables/ip6tables persistence skipped in test mode"
        return 0
    fi
    mkdir -p /etc/iptables 2>/dev/null || true
    if command -v iptables-save >/dev/null 2>&1; then
        iptables-save > /etc/iptables/rules.v4 2>/dev/null || true
    fi
    if command -v ip6tables-save >/dev/null 2>&1; then
        ip6tables-save > /etc/iptables/rules.v6 2>/dev/null || true
    fi
    if [[ "$SYSTEM" == "Debian" || "$SYSTEM" == "Ubuntu" ]]; then
        if ! command -v netfilter-persistent >/dev/null 2>&1; then
            ${PACKAGE_INSTALL[int]} iptables-persistent 2>/dev/null || true
        fi
        if command -v systemctl >/dev/null 2>&1; then
            systemctl enable netfilter-persistent 2>/dev/null || true
            systemctl restart netfilter-persistent 2>/dev/null || true
        fi
    elif [[ "$SYSTEM" == "CentOS" || "$SYSTEM" == "Fedora" ]]; then
        service iptables save 2>/dev/null || \
            iptables-save > /etc/sysconfig/iptables 2>/dev/null || true
    fi
    _green "iptables/ip6tables rules persisted"
}

# ======== 下载 SSH 初始化脚本 ========
download_ssh_scripts() {
    local cname="$1"
    local sys_type="$2"

    local base_url="${cdn_success_url}https://raw.githubusercontent.com/oneclickvirt/containerd/main/scripts"
    local ssh_script_dir="${CONTAINERD_SSH_SCRIPT_DIR:-$SCRIPT_SOURCE_DIR}"
    local local_script=""
    local target_script=""

    if [[ "$sys_type" == "alpine" ]]; then
        local_script="${ssh_script_dir}/ssh_sh.sh"
        target_script="/tmp/ssh_sh.sh"
    else
        local_script="${ssh_script_dir}/ssh_bash.sh"
        target_script="/tmp/ssh_bash.sh"
    fi

    rm -f -- "$target_script"
    if [[ -s "$local_script" ]]; then
        cp "$local_script" "$target_script" || return 1
    else
        if ! curl -fsSL --connect-timeout 10 --max-time 30 \
            "${base_url}/$(basename "$target_script")" -o "$target_script" 2>/dev/null; then
            rm -f -- "$target_script"
            _yellow "SSH initialization script is unavailable; verifying the image's built-in SSH service"
            return 0
        fi
    fi

    if [[ ! -s "$target_script" ]]; then
        rm -f -- "$target_script"
        _yellow "SSH initialization script is empty; verifying the image's built-in SSH service"
        return 0
    fi
    if ! nerdctl cp "$target_script" "${cname}:/$(basename "$target_script")" 2>/dev/null; then
        rm -f -- "$target_script"
        return 1
    fi
    rm -f -- "$target_script"
}

set_container_root_password() {
    local cname="$1"
    local sys_type="$2"
    local password="$3"
    # shellcheck disable=SC2016
    if [[ "$sys_type" == "alpine" ]]; then
        nerdctl exec "$cname" sh -c 'printf "%s:%s\n" root "$1" | chpasswd' _ "$password"
    else
        nerdctl exec "$cname" bash -c 'printf "%s:%s\n" root "$1" | chpasswd' _ "$password"
    fi
}

ensure_container_sshd() {
    local cname="$1"
    local sys_type="$2"
    local command_line
    command_line='command -v sshd >/dev/null 2>&1 || exit 1; (pgrep -x sshd >/dev/null 2>&1 || pidof sshd >/dev/null 2>&1 || service ssh start >/dev/null 2>&1 || service sshd start >/dev/null 2>&1 || /usr/sbin/sshd); pgrep -x sshd >/dev/null 2>&1 || pidof sshd >/dev/null 2>&1'
    if [[ "$sys_type" == "alpine" ]]; then
        nerdctl exec "$cname" sh -c "$command_line"
    else
        nerdctl exec "$cname" bash -c "$command_line"
    fi
}

list_used_host_ports() {
    if command -v ss >/dev/null 2>&1; then
        ss -H -ltn 2>/dev/null | awk '{
            addr=$4
            sub(/.*:/, "", addr)
            if (addr ~ /^[0-9]+$/) print addr
        }' || true
    elif command -v netstat >/dev/null 2>&1; then
        netstat -ltn 2>/dev/null | awk 'NR > 2 {
            addr=$4
            sub(/.*:/, "", addr)
            if (addr ~ /^[0-9]+$/) print addr
        }' || true
    fi

    nerdctl ps -a --format '{{.Ports}}' 2>/dev/null \
        | tr ',' '\n' \
        | sed -nE 's/.*:([0-9]+)->.*/\1/p' || true
}

check_container_name_available() {
    if nerdctl ps -a --format '{{.Names}}' 2>/dev/null | grep -Fxq "$name"; then
        _red "Container name '${name}' already exists."
        exit 1
    fi
}

check_port_conflicts() {
    local used_ports
    used_ports=" $(list_used_host_ports | sort -n | uniq | tr '\n' ' ') "
    local conflicts=()
    local port

    for ((port = startport; port <= endport; port++)); do
        if [[ "$used_ports" == *" ${port} "* ]]; then
            conflicts+=("$port")
        fi
    done
    if [[ "$used_ports" == *" ${sshport} "* ]]; then
        conflicts+=("$sshport")
    fi

    if [[ "${#conflicts[@]}" -gt 0 ]]; then
        _red "Host port conflict detected: ${conflicts[*]}"
        _yellow "Please choose another sshport or public port range."
        exit 1
    fi
}

# Keep an allocation after CNI releases its lease on stop. Hold the lock until
# creation finishes, including the second name check, to serialize script users.
enable_containerd_static_ipv6() {
    python3 - "${CONTAINERD_CNI_IPV6_CONFIG:-/etc/cni/net.d/11-containerd-ipv6.conflist}" "${CONTAINERD_IPV6_STATE_DIR:-/usr/local/bin}/containerd_ipv6_subnet" <<'PYCAPS'
import fcntl
import ipaddress
import json
import os
from pathlib import Path
import stat
import sys
import tempfile

path, state = map(Path, sys.argv[1:])
if path.is_symlink():
    sys.exit('Refusing to change a symlinked CNI configuration')
with path.with_suffix(path.suffix + '.ocv.lock').open('a') as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    config = json.loads(path.read_text())
    subnet = ipaddress.IPv6Network(state.read_text().strip(), strict=True)
    bridges = [p for p in config.get('plugins', []) if p.get('type') == 'bridge' and p.get('bridge') == 'ctn-br1' and p.get('ipam', {}).get('type') == 'host-local']
    if config.get('name') != 'containerd-ipv6' or len(bridges) != 1:
        sys.exit('CNI configuration is not the managed containerd IPv6 bridge')
    bridge = bridges[0]
    ranges = bridge['ipam'].get('ranges', [])
    if not any(ipaddress.ip_network(r['subnet']) == subnet for group in ranges for r in group):
        sys.exit('CNI subnet differs from recorded containerd IPv6 subnet')
    capabilities = bridge.setdefault('capabilities', {})
    if capabilities.get('ips') is not True:
        capabilities['ips'] = True
        mode = stat.S_IMODE(path.stat().st_mode)
        fd, temp = tempfile.mkstemp(prefix=path.name + '.', dir=path.parent)
        try:
            with os.fdopen(fd, 'w') as f:
                os.fchmod(f.fileno(), mode)
                json.dump(config, f, indent=2)
                f.write('\n')
                f.flush()
                os.fsync(f.fileno())
            os.replace(temp, path)
        finally:
            if os.path.exists(temp):
                os.unlink(temp)
PYCAPS
}

reserve_containerd_ipv6() {
    local state_dir="${CONTAINERD_IPV6_STATE_DIR:-/usr/local/bin}"
    local allocation_dir="${CONTAINERD_IPV6_ALLOCATION_DIR:-/var/lib/oneclickvirt/containerd-ipv6}"
    command -v python3 >/dev/null 2>&1 && command -v flock >/dev/null 2>&1 || {
        _red "Persistent IPv6 allocation requires python3 and flock"
        return 1
    }
    local run_help
    run_help=$(nerdctl run --help 2>/dev/null) || return 1
    grep -Eq -- '(^|[[:space:]])--ip6([=[:space:]]|$)' <<<"$run_help" || {
        _red "This nerdctl does not support --ip6; refusing an unstable IPv6 allocation"
        return 1
    }
    mkdir -p -- "$allocation_dir" || return 1
    chmod 700 "$allocation_dir" || return 1
    exec 9>"$allocation_dir/.lock"
    # BusyBox flock has no -w; both BusyBox and util-linux support -n.
    local lock_attempt locked=false
    for ((lock_attempt = 0; lock_attempt < 60; lock_attempt++)); do
        if flock -n 9; then
            locked=true
            break
        fi
        sleep 1
    done
    if [[ "$locked" != true ]]; then
        _red "Timed out waiting for the IPv6 allocation lock" >&2
        return 1
    fi
    check_container_name_available
    enable_containerd_static_ipv6 || return 1
    python3 - "$state_dir/containerd_ipv6_subnet" "$allocation_dir" "$name" "${CONTAINERD_CNI_LEASE_DIR:-/var/lib/cni/networks/containerd-ipv6}" <<'PYSTATIC'
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import sys

subnet_file, allocation_dir, name, lease_dir = sys.argv[1:]
network = ipaddress.IPv6Network(Path(subnet_file).read_text().strip(), strict=True)
root = Path(allocation_dir)
record = root / (name + '.json')
reserved = set()
for p in root.glob('*.json'):
    data = json.loads(p.read_text())
    address = ipaddress.IPv6Address(data['address'])
    if p != record:
        reserved.add(address)
# Running allocations made outside this script must also be excluded.
leases = Path(lease_dir)
if leases.exists():
    for p in leases.iterdir():
        try:
            reserved.add(ipaddress.IPv6Address(p.name))
        except ValueError:
            pass
if record.exists():
    data = json.loads(record.read_text())
    address = ipaddress.IPv6Address(data['address'])
    if data['subnet'] == str(network) and address in network and address not in reserved:
        print(address)
        sys.exit(0)
# Skip the subnet address and the CNI gateway (first host). A bounded search
# also handles small/exhausted subnets without traversing an IPv6 address space.
size = network.num_addresses - 2
if size <= 0:
    sys.exit('IPv6 subnet has no usable addresses beyond its gateway')
seed = int.from_bytes(hashlib.sha256((str(network) + ':' + name).encode()).digest(), 'big')
for attempt in range(min(size, 1024)):
    address = network.network_address + 2 + (seed + attempt) % size
    if address in reserved:
        continue
    temp = record.with_suffix('.tmp')
    fd = os.open(temp, os.O_CREAT | os.O_TRUNC | os.O_WRONLY, 0o600)
    with os.fdopen(fd, 'w') as f:
        json.dump({'subnet': str(network), 'address': str(address)}, f)
        f.flush()
        os.fsync(f.fileno())
    os.replace(temp, record)
    print(address)
    break
else:
    sys.exit('No unreserved IPv6 address found within allocation budget')
PYSTATIC
}

# ======== 主逻辑 ========
container_created=false
build_succeeded=false
success_record_tmp=""
cleanup_failed_container() {
    local status=$?
    if [[ -n "$success_record_tmp" ]]; then
        rm -f -- "$success_record_tmp"
    fi
    if [[ "$container_created" == true && "$build_succeeded" != true ]] && command -v nerdctl >/dev/null 2>&1; then
        nerdctl rm -f "$name" >/dev/null 2>&1 || true
    fi
    return "$status"
}
trap cleanup_failed_container EXIT

main() {
    _blue "Creating container: name=${name} cpu=${cpu} memory=${memory}MB system=${system}"
    _blue "SSH port: ${sshport}  port range: ${startport}-${endport}  IPv6: ${independent_ipv6}"

    check_container_name_available
    check_port_conflicts
    rm -f -- "$name" || return 1

    # 下载/加载镜像
    download_and_load_image "$system"

    # 网络选项
    local net_args=(--network containerd-net)
    local ipv6_env_args=()
    if [[ "${independent_ipv6,,}" == "y" ]] && [[ "$IPV6_ENABLED" == "true" ]]; then
        local static_ipv6
        # Do not use command substitution for the locking function: it would
        # release FD 9 in a subshell before nerdctl creates the container.
        local allocation_output
        allocation_output=$(mktemp) || return 1
        if ! reserve_containerd_ipv6 >"$allocation_output"; then
            cat "$allocation_output" >&2
            rm -f -- "$allocation_output"
            return 1
        fi
        static_ipv6=$(tail -n 1 "$allocation_output")
        rm -f -- "$allocation_output"
        net_args=(--network containerd-ipv6 --ip6 "$static_ipv6")
        ipv6_env_args=(-e IPV6_ENABLED=true)
    fi

    # 存储限制选项
    # nerdctl + containerd btrfs 快照器支持 --storage-opt size=Xg
    local storage_args=()
    local snapshotter_args=()
    if [[ "$disk" -gt 0 ]]; then
        if [ "$btrfs_support" = "Y" ]; then
            snapshotter_args=(--snapshotter btrfs)
            storage_args=(--storage-opt "size=${disk}g")
            _green "Disk size limitation enabled: ${disk}GB (btrfs snapshotter)"
            _green "已启用硬盘大小限制：${disk}GB（使用 btrfs 快照器）"
        else
            _yellow "Disk size limitation requires btrfs snapshotter, but current snapshotter is: $storage_driver"
            _yellow "硬盘大小限制需要 btrfs 快照器，当前快照器为: $storage_driver"
            _yellow "Please reinstall with disk limitation support enabled (choose 'y' for disk limit in the installer)"
            _yellow "请重新安装时选择启用硬盘限制支持（安装脚本中选择 'y'）"
            disk="0"
        fi
    fi

    # 运行容器（--pull=never 确保使用本地已加载的镜像，不尝试远程拉取）
    if ! nerdctl run -d \
        --pull=never \
        --cpus="${cpu}" \
        --memory="${memory}m" \
        --name "${name}" \
        "${net_args[@]}" \
        -p "${sshport}:22" \
        -p "${startport}-${endport}:${startport}-${endport}" \
        --cap-add=MKNOD \
        --restart always \
        "${snapshotter_args[@]}" \
        "${storage_args[@]}" \
        "${lxcfs_volume_args[@]}" \
        "${ipv6_env_args[@]}" \
        -e ROOT_PASSWORD="${passwd}" \
        "${image_name}"; then
        if nerdctl ps -a --format '{{.Names}}' 2>/dev/null | grep -Fxq "$name"; then
            container_created=true
        fi
        _red "Failed to create container ${name}"
        return 1
    fi
    container_created=true

    _green "Container ${name} started; completing required configuration"
    sleep 3

    # ======== 补充防火墙 NAT/FORWARD 规则（防止系统未自动添加） ========
    local fw_backend="iptables"
    if [[ -f /usr/local/bin/containerd_firewall_backend ]]; then
        fw_backend=$(cat /usr/local/bin/containerd_firewall_backend)
    fi

    if [[ "$fw_backend" == "nftables" ]] && command -v nft >/dev/null 2>&1; then
        # 确保 nftables IPv4 表存在
        if ! nft list table ip containerd >/dev/null 2>&1; then
            nft add table ip containerd 2>/dev/null || true
            nft add chain ip containerd postrouting '{ type nat hook postrouting priority srcnat; policy accept; }' 2>/dev/null || true
            nft add rule ip containerd postrouting ip saddr 172.20.0.0/16 ip daddr != 172.20.0.0/16 masquerade 2>/dev/null || true
            nft add chain ip containerd forward '{ type filter hook forward priority filter; policy accept; }' 2>/dev/null || true
            nft add rule ip containerd forward ip saddr 172.20.0.0/16 accept 2>/dev/null || true
            nft add rule ip containerd forward ip daddr 172.20.0.0/16 accept 2>/dev/null || true
        fi
        # IPv6 规则（仅当使用 IPv6 网络时）
        if [[ "${independent_ipv6,,}" == "y" ]]; then
            if ! nft list table ip6 containerd >/dev/null 2>&1; then
                nft add table ip6 containerd 2>/dev/null || true
                nft add chain ip6 containerd forward '{ type filter hook forward priority filter; policy accept; }' 2>/dev/null || true
                nft add rule ip6 containerd forward iifname "ctn-br1" accept 2>/dev/null || true
                nft add rule ip6 containerd forward oifname "ctn-br1" accept 2>/dev/null || true
            fi
            if [[ -f /usr/local/bin/containerd_ipv6_subnet ]]; then
                local ipv6_subnet
                ipv6_subnet=$(cat /usr/local/bin/containerd_ipv6_subnet)
                if ! nft list chain ip6 containerd forward 2>/dev/null | grep -q "$ipv6_subnet"; then
                    nft add rule ip6 containerd forward ip6 saddr "$ipv6_subnet" accept 2>/dev/null || true
                    nft add rule ip6 containerd forward ip6 daddr "$ipv6_subnet" accept 2>/dev/null || true
                fi
            fi
        fi
    elif command -v iptables >/dev/null 2>&1; then
        # 回退使用 iptables
        iptables -t nat -C POSTROUTING -s 172.20.0.0/16 ! -d 172.20.0.0/16 -j MASQUERADE 2>/dev/null || \
            iptables -t nat -A POSTROUTING -s 172.20.0.0/16 ! -d 172.20.0.0/16 -j MASQUERADE 2>/dev/null || true
        iptables -C FORWARD -s 172.20.0.0/16 -j ACCEPT 2>/dev/null || \
            iptables -A FORWARD -s 172.20.0.0/16 -j ACCEPT 2>/dev/null || true
        iptables -C FORWARD -d 172.20.0.0/16 -j ACCEPT 2>/dev/null || \
            iptables -A FORWARD -d 172.20.0.0/16 -j ACCEPT 2>/dev/null || true
        # IPv6 FORWARD（仅当使用 IPv6 网络时）
        if [[ "${independent_ipv6,,}" == "y" ]] && command -v ip6tables >/dev/null 2>&1; then
            ip6tables -C FORWARD -i ctn-br1 -j ACCEPT 2>/dev/null || \
                ip6tables -A FORWARD -i ctn-br1 -j ACCEPT 2>/dev/null || true
            ip6tables -C FORWARD -o ctn-br1 -j ACCEPT 2>/dev/null || \
                ip6tables -A FORWARD -o ctn-br1 -j ACCEPT 2>/dev/null || true
            if [[ -f /usr/local/bin/containerd_ipv6_subnet ]]; then
                local ipv6_subnet
                ipv6_subnet=$(cat /usr/local/bin/containerd_ipv6_subnet)
                ip6tables -C FORWARD -s "${ipv6_subnet}" -j ACCEPT 2>/dev/null || \
                    ip6tables -A FORWARD -s "${ipv6_subnet}" -j ACCEPT 2>/dev/null || true
                ip6tables -C FORWARD -d "${ipv6_subnet}" -j ACCEPT 2>/dev/null || \
                    ip6tables -A FORWARD -d "${ipv6_subnet}" -j ACCEPT 2>/dev/null || true
            fi
        fi
        # 持久化 iptables/ip6tables 规则
        persist_iptables_rules
    fi

    # 下载并执行 SSH 初始化脚本
    if ! download_ssh_scripts "$name" "$system"; then
        _red "Failed to install the SSH initialization script in ${name}"
        return 1
    fi

    if [[ "$system" == "alpine" ]]; then
        if nerdctl exec "${name}" test -f /ssh_sh.sh 2>/dev/null; then
            nerdctl exec "${name}" sh /ssh_sh.sh "$passwd" 2>/dev/null || return 1
        else
            # 镜像内置 entrypoint 处理 SSH，无需外部脚本
            _yellow "ssh_sh.sh not found in container, relying on built-in entrypoint"
        fi
    else
        if nerdctl exec "${name}" test -f /ssh_bash.sh 2>/dev/null; then
            nerdctl exec "${name}" bash /ssh_bash.sh "$passwd" 2>/dev/null || return 1
        else
            _yellow "ssh_bash.sh not found in container, relying on built-in entrypoint"
        fi
    fi

    if ! set_container_root_password "$name" "$system" "$passwd"; then
        _red "Failed to set the root password in ${name}"
        return 1
    fi
    if ! ensure_container_sshd "$name" "$system"; then
        _red "sshd did not become ready in ${name}"
        return 1
    fi

    sleep 2

    local record="$name $sshport $passwd $cpu $memory $startport $endport $disk"
    success_record_tmp="${name}.tmp.$$"
    if ! printf '%s\n' "$record" >"$success_record_tmp" || ! mv -f -- "$success_record_tmp" "$name"; then
        _red "Failed to write the success record for ${name}"
        return 1
    fi
    success_record_tmp=""
    build_succeeded=true
    printf '%s\n' "$record"

    # ======== 显示连接信息 ========
    echo
    _green "======================================================"
    _green "  Container Info:"
    _green "  Name:    ${name}"
    _green "  System:  ${system}"
    _green "  CPU:     ${cpu}   Memory: ${memory}MB   Disk: ${disk}GB"
    if [[ -n "$IPV4" ]]; then
        _green "  SSH:     ssh root@${IPV4} -p ${sshport}"
    else
        _green "  SSH port: ${sshport}  (connect via host public IP)"
    fi
    _green "  Password: ${passwd}"
    _green "  Ports:   ${startport}-${endport} → ${startport}-${endport} (NAT)"
    if [[ "${independent_ipv6,,}" == "y" ]] && [[ "$IPV6_ENABLED" == "true" ]]; then
        _green "  IPv6:    Independent public IPv6 address assigned"
    fi
    _green "======================================================"
}

main "$@"
