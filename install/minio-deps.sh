#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARENT_DIR="$(dirname "$SCRIPT_DIR")"
SHARED_DIR="$PARENT_DIR/shared"

if [[ -f "$SHARED_DIR/utils.sh" ]]; then
    source "$SHARED_DIR/utils.sh"
fi

VERBOSE=0
DEBUG=0
CHECK_ONLY=0
FORCE_INSTALL=0

usage() {
    echo "MinIO Dependencies Installer"
    echo "Usage: $0 [OPTIONS]"
    echo ""
    echo "Options:"
    echo "  -v, --verbose      Enable verbose output"
    echo "  -d, --debug        Enable debug output" 
    echo "  -c, --check        Check dependencies only (don't install)"
    echo "  -f, --force        Force reinstall of existing tools"
    echo "  -h, --help         Show this help message"
    echo ""
    echo "Dependencies installed:"
    echo "  - AWS CLI v2 (for S3 operations)"
    echo "  - jq (for JSON processing)"
    echo "  - tar (for archive creation)"
    echo "  - coreutils (for checksums)"
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            -v|--verbose)
                VERBOSE=1
                shift
                ;;
            -d|--debug)
                DEBUG=1
                VERBOSE=1
                shift
                ;;
            -c|--check)
                CHECK_ONLY=1
                shift
                ;;
            -f|--force)
                FORCE_INSTALL=1
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                echo "Error: Unknown option $1"
                usage
                exit 1
                ;;
        esac
    done
}

log_info() {
    echo "[INFO] $*"
}

log_verbose() {
    if [[ $VERBOSE -eq 1 ]]; then
        echo "[VERBOSE] $*"
    fi
}

log_debug() {
    if [[ $DEBUG -eq 1 ]]; then
        echo "[DEBUG] $*"
    fi
}

log_error() {
    echo "[ERROR] $*" >&2
}

check_command() {
    local cmd="$1"
    command -v "$cmd" >/dev/null 2>&1
}

check_root_required() {
    if [[ $EUID -ne 0 ]]; then
        log_error "Root privileges required for installation"
        log_info "Please run with sudo or as root user"
        return 1
    fi
    return 0
}

detect_os() {
    if [[ -f /etc/os-release ]]; then
        source /etc/os-release
        echo "$ID"
    else
        echo "unknown"
    fi
}

get_architecture() {
    local arch
    arch=$(uname -m)
    case "$arch" in
        x86_64) echo "x86_64" ;;
        aarch64|arm64) echo "aarch64" ;;
        *) echo "$arch" ;;
    esac
}

install_aws_cli() {
    log_info "Installing AWS CLI v2..."
    
    if check_command "aws" && [[ $FORCE_INSTALL -eq 0 ]]; then
        log_verbose "AWS CLI already installed, skipping"
        return 0
    fi
    
    local temp_dir
    temp_dir=$(mktemp -d)
    trap "rm -rf '$temp_dir'" EXIT
    
    cd "$temp_dir"
    
    local arch
    arch=$(get_architecture)
    local download_url
    
    case "$arch" in
        x86_64)
            download_url="https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip"
            ;;
        aarch64)
            download_url="https://awscli.amazonaws.com/awscli-exe-linux-aarch64.zip"
            ;;
        *)
            log_error "Unsupported architecture: $arch"
            return 1
            ;;
    esac
    
    log_debug "Downloading AWS CLI from: $download_url"
    
    if ! curl -sL "$download_url" -o "awscliv2.zip"; then
        log_error "Failed to download AWS CLI"
        return 1
    fi
    
    if ! unzip -q awscliv2.zip; then
        log_error "Failed to extract AWS CLI"
        return 1
    fi
    
    if ! ./aws/install --update 2>/dev/null; then
        log_error "Failed to install AWS CLI"
        return 1
    fi
    
    log_verbose "AWS CLI installed successfully"
    return 0
}

install_system_packages() {
    local os_id
    os_id=$(detect_os)
    log_debug "Detected OS: $os_id"
    
    local packages=()
    local missing_packages=()
    
    if ! check_command "jq"; then
        packages+=("jq")
    fi
    
    if ! check_command "tar"; then
        packages+=("tar")
    fi
    
    if ! check_command "sha256sum"; then
        packages+=("coreutils")
    fi
    
    if ! check_command "curl"; then
        packages+=("curl")
    fi
    
    if ! check_command "unzip"; then
        packages+=("unzip")
    fi
    
    if [[ ${#packages[@]} -eq 0 ]]; then
        log_verbose "All system packages already installed"
        return 0
    fi
    
    log_info "Installing system packages: ${packages[*]}"
    
    case "$os_id" in
        ubuntu|debian)
            if ! apt-get update -qq; then
                log_error "Failed to update package list"
                return 1
            fi
            
            if ! apt-get install -y "${packages[@]}"; then
                log_error "Failed to install packages"
                return 1
            fi
            ;;
        centos|rhel|fedora)
            local pkg_manager
            if check_command "dnf"; then
                pkg_manager="dnf"
            elif check_command "yum"; then
                pkg_manager="yum"
            else
                log_error "No supported package manager found"
                return 1
            fi
            
            if ! $pkg_manager install -y "${packages[@]}"; then
                log_error "Failed to install packages"
                return 1
            fi
            ;;
        *)
            log_error "Unsupported OS: $os_id"
            log_info "Please install manually: ${packages[*]}"
            return 1
            ;;
    esac
    
    log_verbose "System packages installed successfully"
    return 0
}

check_dependencies() {
    log_info "Checking MinIO upload dependencies..."
    
    local missing_deps=()
    local status=0
    
    if ! check_command "aws"; then
        missing_deps+=("aws-cli")
        status=1
    else
        local aws_version
        aws_version=$(aws --version 2>&1 | head -1)
        log_verbose "Found: $aws_version"
    fi
    
    if ! check_command "jq"; then
        missing_deps+=("jq")
        status=1
    else
        local jq_version
        jq_version=$(jq --version 2>&1)
        log_verbose "Found: $jq_version"
    fi
    
    if ! check_command "tar"; then
        missing_deps+=("tar")
        status=1
    else
        log_verbose "Found: tar"
    fi
    
    if ! check_command "sha256sum"; then
        missing_deps+=("sha256sum")
        status=1
    else
        log_verbose "Found: sha256sum"
    fi
    
    if [[ $status -eq 0 ]]; then
        log_info "All dependencies are available"
    else
        log_error "Missing dependencies: ${missing_deps[*]}"
        if [[ $CHECK_ONLY -eq 0 ]]; then
            log_info "Run without --check to install missing dependencies"
        fi
    fi
    
    return $status
}

install_dependencies() {
    log_info "Installing MinIO upload dependencies..."
    
    if ! check_root_required; then
        return 1
    fi
    
    if ! install_system_packages; then
        log_error "Failed to install system packages"
        return 1
    fi
    
    if ! install_aws_cli; then
        log_error "Failed to install AWS CLI"
        return 1
    fi
    
    log_info "All dependencies installed successfully"
    return 0
}

main() {
    parse_args "$@"
    
    if [[ $CHECK_ONLY -eq 1 ]]; then
        check_dependencies
        exit $?
    fi
    
    if ! install_dependencies; then
        exit 1
    fi
    
    if ! check_dependencies; then
        log_error "Dependency verification failed after installation"
        exit 1
    fi
    
    log_info "MinIO dependencies setup completed successfully"
}

main "$@"