#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REQUIRED_PACKAGES=("sysstat" "bc" "util-linux" "procps" "iproute2" "ethtool" "smartmontools")
OPTIONAL_PACKAGES=("iotop")

CHECK_MODE=false
INSTALL_MODE=false
VERBOSE=false

usage() {
    cat << EOF
Dependency Installation Script for Health Monitor

USAGE:
    $0 [OPTIONS]

OPTIONS:
    --check         Check if dependencies are installed (default)
    --install       Install missing dependencies
    -v, --verbose   Enable verbose output
    -h, --help      Show this help message

DESCRIPTION:
    Checks for and optionally installs required system monitoring tools.
    Requires sudo privileges for installation.

EOF
}

log_info() {
    echo "[INFO] $*" >&2
}

log_verbose() {
    if [[ "$VERBOSE" == true ]]; then
        echo "[VERBOSE] $*" >&2
    fi
}

log_error() {
    echo "[ERROR] $*" >&2
}

check_os_support() {
    if [[ ! -f /etc/os-release ]]; then
        log_error "Cannot determine OS version"
        return 1
    fi
    
    source /etc/os-release
    
    case "$ID" in
        ubuntu|debian)
            log_verbose "Detected supported OS: $ID $VERSION_ID"
            return 0
            ;;
        *)
            log_error "Unsupported OS: $ID"
            log_error "This script supports Ubuntu/Debian only"
            return 1
            ;;
    esac
}

check_package_manager() {
    if ! command -v apt-get &> /dev/null; then
        log_error "apt-get not found. This script requires a Debian/Ubuntu system."
        return 1
    fi
    
    log_verbose "Package manager: apt-get"
    return 0
}

is_package_installed() {
    local package="$1"
    
    if dpkg -l "$package" 2>/dev/null | grep -q "^ii"; then
        return 0
    else
        return 1
    fi
}

check_command_availability() {
    local package="$1"
    local commands=()
    
    case "$package" in
        sysstat)
            commands=("iostat" "sar" "vmstat")
            ;;
        bc)
            commands=("bc")
            ;;
        util-linux)
            commands=("lsblk" "findmnt")
            ;;
        procps)
            commands=("ps" "top" "free")
            ;;
        iproute2)
            commands=("ip" "ss")
            ;;
        ethtool)
            commands=("ethtool")
            ;;
        smartmontools)
            commands=("smartctl")
            ;;
        iotop)
            commands=("iotop")
            ;;
    esac
    
    local available_count=0
    for cmd in "${commands[@]}"; do
        if command -v "$cmd" &> /dev/null; then
            ((available_count++))
        fi
    done
    
    if [[ ${#commands[@]} -eq 0 ]]; then
        return 0
    fi
    
    if [[ $available_count -eq ${#commands[@]} ]]; then
        return 0
    else
        return 1
    fi
}

check_dependencies() {
    local missing_packages=()
    local missing_commands=()
    
    log_verbose "Checking required packages and commands..."
    
    for package in "${REQUIRED_PACKAGES[@]}"; do
        local package_installed=false
        local commands_available=false
        
        if is_package_installed "$package"; then
            package_installed=true
            log_verbose "Package $package is installed"
        fi
        
        if check_command_availability "$package"; then
            commands_available=true
            log_verbose "Commands for $package are available"
        fi
        
        if [[ "$package_installed" == false && "$commands_available" == false ]]; then
            missing_packages+=("$package")
            log_verbose "Package $package is missing"
        elif [[ "$package_installed" == false && "$commands_available" == true ]]; then
            log_verbose "Package $package not installed but commands are available (possibly from other sources)"
        fi
    done
    
    for package in "${OPTIONAL_PACKAGES[@]}"; do
        if ! is_package_installed "$package" && ! check_command_availability "$package"; then
            log_verbose "Optional package $package is not available"
        else
            log_verbose "Optional package $package is available"
        fi
    done
    
    if [[ ${#missing_packages[@]} -eq 0 ]]; then
        log_info "All required dependencies are available"
        return 0
    else
        log_info "Missing packages: ${missing_packages[*]}"
        return 1
    fi
}

install_dependencies() {
    if [[ $EUID -eq 0 ]]; then
        log_verbose "Running as root"
    elif command -v sudo &> /dev/null; then
        log_verbose "Using sudo for installation"
    else
        log_error "This script requires root privileges or sudo to install packages"
        return 1
    fi
    
    log_info "Updating package list..."
    if [[ $EUID -eq 0 ]]; then
        apt-get update -q
    else
        sudo apt-get update -q
    fi
    
    local packages_to_install=()
    
    for package in "${REQUIRED_PACKAGES[@]}" "${OPTIONAL_PACKAGES[@]}"; do
        if ! is_package_installed "$package" && ! check_command_availability "$package"; then
            packages_to_install+=("$package")
        fi
    done
    
    if [[ ${#packages_to_install[@]} -eq 0 ]]; then
        log_info "No packages need to be installed"
        return 0
    fi
    
    log_info "Installing packages: ${packages_to_install[*]}"
    
    local install_cmd="apt-get install -y"
    for package in "${packages_to_install[@]}"; do
        install_cmd="$install_cmd $package"
    done
    
    if [[ $EUID -eq 0 ]]; then
        eval "$install_cmd"
    else
        sudo $install_cmd
    fi
    
    log_info "Verifying installation..."
    if check_dependencies; then
        log_info "All dependencies installed successfully"
        return 0
    else
        log_error "Some dependencies failed to install properly"
        return 1
    fi
}

validate_installation() {
    log_info "Validating critical commands..."
    
    local critical_commands=("bc" "vmstat" "iostat" "ip" "ss" "ps" "free" "lsblk")
    local missing_critical=()
    
    for cmd in "${critical_commands[@]}"; do
        if ! command -v "$cmd" &> /dev/null; then
            missing_critical+=("$cmd")
        fi
    done
    
    if [[ ${#missing_critical[@]} -gt 0 ]]; then
        log_error "Critical commands still missing: ${missing_critical[*]}"
        log_error "Health monitoring may not work correctly"
        return 1
    fi
    
    log_info "All critical commands are available"
    return 0
}

main() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            --check)
                CHECK_MODE=true
                shift
                ;;
            --install)
                INSTALL_MODE=true
                shift
                ;;
            -v|--verbose)
                VERBOSE=true
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                log_error "Unknown option: $1"
                usage
                exit 1
                ;;
        esac
    done
    
    if [[ "$CHECK_MODE" == false && "$INSTALL_MODE" == false ]]; then
        CHECK_MODE=true
    fi
    
    log_verbose "Starting dependency management..."
    
    check_os_support || exit 1
    check_package_manager || exit 1
    
    if [[ "$CHECK_MODE" == true ]]; then
        if check_dependencies; then
            exit 0
        else
            exit 1
        fi
    fi
    
    if [[ "$INSTALL_MODE" == true ]]; then
        if install_dependencies && validate_installation; then
            log_info "Dependency installation completed successfully"
            exit 0
        else
            log_error "Dependency installation failed"
            exit 1
        fi
    fi
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi