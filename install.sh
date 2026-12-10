#!/usr/bin/env bash
set -euo pipefail

REPO_OWNER="notCorwin"
REPO_NAME="Motionpaper"
DEFAULT_BRANCH="master"
REPO_URL="https://github.com/${REPO_OWNER}/${REPO_NAME}.git"
RELEASE_BASE_URL="https://github.com/${REPO_OWNER}/${REPO_NAME}/releases"

APP_NAME="Motionpaper"
ARCHIVE_NAME="${APP_NAME}.tar.gz"
CHECKSUM_NAME="${ARCHIVE_NAME}.sha256"
DISPLAY_NAME="Motionpaper"
BUNDLE_ID="local.motionpaper.app"
MIN_MACOS_MAJOR=14

INSTALL_DIR="${INSTALL_DIR:-/Applications}"
VERSION=""
FROM_SOURCE=0
LAUNCH_APP=1
UNINSTALL=0

TMP_DIR=""

info() {
    printf '==> %s\n' "$*"
}

warn() {
    printf 'Warning: %s\n' "$*" >&2
}

die() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<EOF
${DISPLAY_NAME} installer

Usage:
  curl -fsSL https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${DEFAULT_BRANCH}/install.sh | bash
  curl -fsSL https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${DEFAULT_BRANCH}/install.sh | bash -s -- [options]
  ./install.sh [options]

Options:
  --version <ver>        Install a specific release version (e.g. v1.2.0)
  --dir <path>           Target Applications directory (default: /Applications)
  --from-source          Build from source locally (requires Xcode Command Line Tools)
  --no-launch            Install without launching ${DISPLAY_NAME} afterwards
  --uninstall            Quit and remove ${APP_NAME}.app from the target directory
  -h, --help             Show this help message

Environment variables:
  INSTALL_DIR            Default target directory (overridden by --dir)
  CODESIGN_IDENTITY      Optional codesign identity when using --from-source
  MOTIONPAPER_ARCHS      Optional architectures to build when using --from-source (default: host arch)
EOF
}

cleanup() {
    if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --version)
                [[ $# -ge 2 ]] || die "--version requires an argument"
                VERSION="$2"
                shift 2
                ;;
            --version=*)
                VERSION="${1#*=}"
                [[ -n "$VERSION" ]] || die "--version requires a non-empty value"
                shift
                ;;
            --dir|--install-dir)
                [[ $# -ge 2 ]] || die "$1 requires an argument"
                INSTALL_DIR="$2"
                shift 2
                ;;
            --dir=*|--install-dir=*)
                INSTALL_DIR="${1#*=}"
                [[ -n "$INSTALL_DIR" ]] || die "--dir requires a non-empty value"
                shift
                ;;
            --from-source|--source)
                FROM_SOURCE=1
                shift
                ;;
            --no-launch|--no-open)
                LAUNCH_APP=0
                shift
                ;;
            --uninstall)
                UNINSTALL=1
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                die "Unknown option: $1 (run with --help for usage)"
                ;;
        esac
    done
}

check_macos() {
    if [[ "$(uname -s)" != "Darwin" ]]; then
        die "${DISPLAY_NAME} only supports macOS."
    fi

    local macos_ver macos_major
    macos_ver="$(sw_vers -productVersion 2>/dev/null || echo "")"
    macos_major="${macos_ver%%.*}"
    if [[ -n "$macos_major" && "$macos_major" -lt "$MIN_MACOS_MAJOR" ]]; then
        die "${DISPLAY_NAME} requires macOS ${MIN_MACOS_MAJOR}.0 or later (detected ${macos_ver})."
    fi
}

require_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "Required command '$1' not found.${2:+ $2}"
}

normalize_release_tag() {
    local v="$1"
    if [[ "$v" == v* ]]; then
        printf '%s\n' "$v"
    else
        printf 'v%s\n' "$v"
    fi
}

detect_local_repo() {
    local script_path="${BASH_SOURCE[0]:-}"
    if [[ -z "$script_path" || ! -f "$script_path" ]]; then
        return 1
    fi
    local script_dir candidate
    script_dir="$(cd "$(dirname "$script_path")" && pwd)"
    for candidate in "$script_dir" "$(cd "${script_dir}/.." && pwd)"; do
        if [[ -f "${candidate}/Package.swift" && -f "${candidate}/scripts/build-app.sh" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

needs_sudo_for_install() {
    local target_app="$1"
    if [[ -e "$target_app" ]]; then
        [[ ! -w "$target_app" || ! -w "$INSTALL_DIR" ]]
        return
    fi
    if [[ -d "$INSTALL_DIR" ]]; then
        [[ ! -w "$INSTALL_DIR" ]]
        return
    fi
    local parent_dir
    parent_dir="$(dirname "$INSTALL_DIR")"
    [[ ! -w "$parent_dir" ]]
}

run_privileged() {
    local use_sudo="$1"
    shift
    if [[ "$use_sudo" -eq 1 ]]; then
        if [[ ! -t 0 ]] && ! sudo -n true 2>/dev/null; then
            die "Administrator permission is required to modify '${INSTALL_DIR}', but stdin is not interactive. Re-run with '--dir \"\$HOME/Applications\"' or run the script interactively."
        fi
        sudo "$@"
    else
        "$@"
    fi
}

stop_running_app() {
    local target_app="${1:-}"
    local pids=""

    if [[ -n "$target_app" ]]; then
        pids="$(pgrep -f "^${target_app}/Contents/MacOS/${APP_NAME}" 2>/dev/null || true)"
    else
        pids="$(pgrep -x "$APP_NAME" 2>/dev/null || true)"
    fi

    if [[ -z "$pids" ]]; then
        return 0
    fi

    info "Stopping running ${DISPLAY_NAME}..."
    if [[ -z "$target_app" ]]; then
        osascript -e "tell application id \"${BUNDLE_ID}\" to quit" >/dev/null 2>&1 || true
    else
        kill -TERM $pids 2>/dev/null || true
    fi

    local i
    for i in 1 2 3 4 5 6; do
        if [[ -n "$target_app" ]]; then
            pids="$(pgrep -f "^${target_app}/Contents/MacOS/${APP_NAME}" 2>/dev/null || true)"
        else
            pids="$(pgrep -x "$APP_NAME" 2>/dev/null || true)"
        fi
        [[ -z "$pids" ]] && return 0
        sleep 0.5
    done

    kill -TERM $pids 2>/dev/null || true
    sleep 1

    if [[ -n "$target_app" ]]; then
        pids="$(pgrep -f "^${target_app}/Contents/MacOS/${APP_NAME}" 2>/dev/null || true)"
    else
        pids="$(pgrep -x "$APP_NAME" 2>/dev/null || true)"
    fi
    if [[ -n "$pids" ]]; then
        kill -KILL $pids 2>/dev/null || true
        sleep 0.5
    fi
}

install_app_bundle() {
    local source_app="$1"
    local target_app="${INSTALL_DIR}/${APP_NAME}.app"
    local use_sudo=0

    [[ -d "$source_app" ]] || die "App bundle not found at: ${source_app}"

    if needs_sudo_for_install "$target_app"; then
        use_sudo=1
        info "Administrator permission required to write to ${INSTALL_DIR}"
    fi

    if [[ "$LAUNCH_APP" -eq 1 ]]; then
        stop_running_app
    else
        stop_running_app "$target_app"
    fi

    info "Installing ${APP_NAME}.app to ${INSTALL_DIR}..."
    run_privileged "$use_sudo" mkdir -p "$INSTALL_DIR"
    if [[ -e "$target_app" ]]; then
        run_privileged "$use_sudo" rm -rf "$target_app"
    fi
    run_privileged "$use_sudo" ditto "$source_app" "$target_app"
    run_privileged "$use_sudo" xattr -dr com.apple.quarantine "$target_app" 2>/dev/null || true

    local installed_version=""
    if [[ -f "${target_app}/Contents/Info.plist" ]]; then
        installed_version="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${target_app}/Contents/Info.plist" 2>/dev/null || true)"
    fi

    if [[ -n "$installed_version" ]]; then
        info "Installed ${DISPLAY_NAME} v${installed_version} at ${target_app}"
    else
        info "Installed ${DISPLAY_NAME} at ${target_app}"
    fi

    if [[ "$LAUNCH_APP" -eq 1 ]]; then
        info "Launching ${DISPLAY_NAME}..."
        open "$target_app"
    fi

    cat <<EOF

Done!
- App path: ${target_app}
- Launch anytime: open "${target_app}"
EOF
}

uninstall_app() {
    local target_app="${INSTALL_DIR}/${APP_NAME}.app"
    stop_running_app "$target_app"

    if [[ ! -e "$target_app" ]]; then
        info "${target_app} is not installed."
        return 0
    fi

    local use_sudo=0
    if needs_sudo_for_install "$target_app"; then
        use_sudo=1
        info "Administrator permission required to remove ${target_app}"
    fi

    info "Removing ${target_app}..."
    run_privileged "$use_sudo" rm -rf "$target_app"
    info "Uninstalled ${DISPLAY_NAME}."
}

install_from_release() {
    require_cmd curl
    require_cmd tar
    require_cmd ditto

    local download_base label
    if [[ -n "$VERSION" ]]; then
        local tag
        tag="$(normalize_release_tag "$VERSION")"
        download_base="${RELEASE_BASE_URL}/download/${tag}"
        label="${tag}"
    else
        download_base="${RELEASE_BASE_URL}/latest/download"
        label="latest release"
    fi

    TMP_DIR="$(mktemp -d)"
    local archive_path="${TMP_DIR}/${ARCHIVE_NAME}"
    local checksum_path="${TMP_DIR}/${CHECKSUM_NAME}"
    local extract_dir="${TMP_DIR}/extract"
    mkdir -p "$extract_dir"

    info "Downloading ${DISPLAY_NAME} (${label})..."
    if ! curl -fsSL --retry 3 --retry-delay 1 -o "$archive_path" "${download_base}/${ARCHIVE_NAME}"; then
        die "Failed to download ${download_base}/${ARCHIVE_NAME}. Check the version or try --from-source."
    fi

    if command -v shasum >/dev/null 2>&1 && curl -fsSL -o "$checksum_path" "${download_base}/${CHECKSUM_NAME}" 2>/dev/null; then
        local expected actual
        expected="$(awk 'NR==1 { print $1 }' "$checksum_path")"
        actual="$(shasum -a 256 "$archive_path" | awk '{ print $1 }')"
        if [[ -n "$expected" && "$expected" != "$actual" ]]; then
            die "SHA-256 checksum mismatch for ${ARCHIVE_NAME} (expected ${expected}, got ${actual})."
        fi
        info "Verified SHA-256 checksum."
    fi

    info "Extracting ${ARCHIVE_NAME}..."
    tar -xzf "$archive_path" -C "$extract_dir"

    local app_path="${extract_dir}/${APP_NAME}.app"
    [[ -d "$app_path" ]] || die "Expected ${APP_NAME}.app inside ${ARCHIVE_NAME}."
    install_app_bundle "$app_path"
}

install_from_source() {
    if ! xcode-select -p >/dev/null 2>&1; then
        die "Xcode Command Line Tools are required for --from-source. Install them with: xcode-select --install"
    fi
    require_cmd swift "Install Xcode Command Line Tools with: xcode-select --install"
    require_cmd iconutil
    require_cmd codesign
    require_cmd ditto

    local repo_dir=""
    if [[ -z "$VERSION" ]] && repo_dir="$(detect_local_repo)"; then
        info "Building ${DISPLAY_NAME} from local repository (${repo_dir})..."
    else
        require_cmd git "Install Xcode Command Line Tools with: xcode-select --install"
        TMP_DIR="$(mktemp -d)"
        repo_dir="${TMP_DIR}/${REPO_NAME}"
        if [[ -n "$VERSION" ]]; then
            info "Cloning ${REPO_OWNER}/${REPO_NAME} (${VERSION})..."
            git clone --depth 1 --branch "$VERSION" "$REPO_URL" "$repo_dir"
        else
            info "Cloning ${REPO_OWNER}/${REPO_NAME}..."
            git clone --depth 1 "$REPO_URL" "$repo_dir"
        fi
    fi

    local build_archs="${MOTIONPAPER_ARCHS:-$(uname -m)}"
    local gh_repo="${GITHUB_REPOSITORY:-}"
    if [[ -z "$gh_repo" ]] && ! git -C "$repo_dir" remote get-url origin >/dev/null 2>&1; then
        gh_repo="${REPO_OWNER}/${REPO_NAME}"
    fi

    MOTIONPAPER_ARCHS="$build_archs" GITHUB_REPOSITORY="$gh_repo" sh "${repo_dir}/scripts/build-app.sh" release
    install_app_bundle "${repo_dir}/dist/${APP_NAME}.app"
}

main() {
    parse_args "$@"
    if [[ "$INSTALL_DIR" != "/" ]]; then
        INSTALL_DIR="${INSTALL_DIR%/}"
    fi
    check_macos

    if [[ "$UNINSTALL" -eq 1 ]]; then
        uninstall_app
        exit 0
    fi

    if [[ "$FROM_SOURCE" -eq 1 ]]; then
        install_from_source
    else
        install_from_release
    fi
}

main "$@"
