#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REQUIRED_PACKAGES=("jq" "yq" "curl" "openssl" "bc")
OPTIONAL_PACKAGES=("helm")

CHECK_MODE=false
INSTALL_MODE=false
VERBOSE=false

usage() {
    cat << EOF
Kubernetes Layer Dependencies Installation Script

USAGE:
    $0 [OPTIONS]

OPTIONS:
    --check         Check if dependencies are installed (default)
    --install       Install missing dependencies
    -v, --verbose   Enable verbose output
    -h, --help      Show this help message

DESCRIPTION:
    Checks for and optionally installs required tools for Kubernetes monitoring.
    Validates k0s/kubectl access and required monitoring utilities.

REQUIRED TOOLS:
    - k0s or kubectl (Kubernetes API access)
    - jq (JSON processing)
    - yq (YAML processing) 
    - curl (HTTP requests)
    - openssl (Certificate validation)
    - bc (Mathematical calculations)

OPTIONAL TOOLS:
    - helm (Helm chart monitoring)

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

check_k8s_access() {
    log_verbose "Checking Kubernetes access..."
    
    local kubectl_cmd=""
    local k8s_accessible=false
    
    # Check k0s first (preferred for this environment)
    if command -v k0s &> /dev/null; then
        log_verbose "Found k0s command"
        if sudo k0s kubectl version --client &>/dev/null; then
            kubectl_cmd="sudo k0s kubectl"
            k8s_accessible=true
            log_verbose "k0s kubectl access confirmed"
        else
            log_verbose "k0s found but kubectl access failed"
        fi
    fi
    
    # Fallback to regular kubectl
    if [[ "$k8s_accessible" == false ]] && command -v kubectl &> /dev/null; then
        log_verbose "Found kubectl command"
        if kubectl version --client &>/dev/null; then
            kubectl_cmd="kubectl"
            log_verbose "kubectl access confirmed"
            
            # Test actual cluster access
            if kubectl cluster-info &>/dev/null; then
                k8s_accessible=true
                log_verbose "Kubernetes cluster access confirmed"
            else
                log_verbose "kubectl found but cluster access failed"
            fi
        fi
    fi
    
    if [[ "$k8s_accessible" == false ]]; then
        log_error "No working Kubernetes access found"
        log_error "Please ensure k0s is installed and configured, or kubectl is available"
        return 1
    fi
    
    log_verbose "Kubernetes access: $kubectl_cmd"
    return 0
}

check_command_availability() {
    local package="$1"
    local commands=()
    
    case "$package" in
        jq)
            commands=("jq")
            ;;
        yq)
            commands=("yq")
            ;;
        curl)
            commands=("curl")
            ;;
        openssl)
            commands=("openssl")
            ;;
        bc)
            commands=("bc")
            ;;
        helm)
            commands=("helm")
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

validate_yq_version() {
    if ! command -v yq &> /dev/null; then
        return 1
    fi
    
    # Check if this is yq v4+ (mikefarah/yq)
    local version_output
    version_output=$(yq --version 2>/dev/null || echo "")
    
    if [[ "$version_output" =~ version.* ]]; then
        log_verbose "Found yq v4+ (mikefarah/yq)"
        return 0
    else
        log_verbose "Found older yq version, may need upgrade"
        return 1
    fi
}

check_dependencies() {
    local missing_packages=()
    local missing_commands=()
    
    log_verbose "Checking required packages and commands..."
    
    # Check Kubernetes access first
    if ! check_k8s_access; then
        log_error "Kubernetes access check failed"
        return 1
    fi
    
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
        
        # Special handling for yq
        if [[ "$package" == "yq" ]] && [[ "$commands_available" == true ]]; then
            if ! validate_yq_version; then
                log_verbose "yq version validation failed"
                commands_available=false
            fi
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
            # Special handling for yq - install from github if not available
            if [[ "$package" == "yq" ]]; then
                log_info "Installing yq v4 from GitHub..."
                install_yq_v4
                continue
            fi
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

install_yq_v4() {
    local yq_version="v4.44.1"
    local yq_binary="/usr/local/bin/yq"
    local yq_url="https://github.com/mikefarah/yq/releases/download/${yq_version}/yq_linux_amd64"
    
    log_verbose "Downloading yq v4 from GitHub..."
    
    if [[ $EUID -eq 0 ]]; then
        curl -L "$yq_url" -o "$yq_binary" && chmod +x "$yq_binary"
    else
        sudo curl -L "$yq_url" -o "$yq_binary" && sudo chmod +x "$yq_binary"
    fi
    
    if command -v yq &> /dev/null && validate_yq_version; then
        log_verbose "yq v4 installed successfully"
        return 0
    else
        log_error "Failed to install yq v4"
        return 1
    fi
}

validate_installation() {
    log_info "Validating critical commands for Kubernetes monitoring..."
    
    local critical_commands=("jq" "curl" "openssl" "bc")
    local missing_critical=()
    
    for cmd in "${critical_commands[@]}"; do
        if ! command -v "$cmd" &> /dev/null; then
            missing_critical+=("$cmd")
        fi
    done
    
    # Validate yq specifically
    if ! command -v yq &> /dev/null || ! validate_yq_version; then
        missing_critical+=("yq")
    fi
    
    # Validate Kubernetes access
    if ! check_k8s_access; then
        missing_critical+=("kubernetes-access")
    fi
    
    if [[ ${#missing_critical[@]} -gt 0 ]]; then
        log_error "Critical components still missing: ${missing_critical[*]}"
        log_error "Kubernetes monitoring may not work correctly"
        return 1
    fi
    
    log_info "All critical components are available"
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
    
    log_verbose "Starting Kubernetes dependencies management..."
    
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
            log_info "Kubernetes dependencies installation completed successfully"
            exit 0
        else
            log_error "Kubernetes dependencies installation failed"
            exit 1
        fi
    fi
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi