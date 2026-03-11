#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAYER_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# Import utilities
source "$LAYER_DIR/../../shared/utils.sh"

VERSION="2.0.0"
VERBOSE=false
CHECK_ONLY=false
INSTALL_MODE=false

usage() {
    cat << EOF
Layer 4 Dependencies Installer v${VERSION}

USAGE:
    $0 [OPTIONS]

OPTIONS:
    --check         Check dependencies only (don't install)
    --install       Install missing dependencies
    -v, --verbose   Enable verbose output
    -h, --help      Show this help message

DESCRIPTION:
    Installs and validates dependencies for Layer 4: Applications & Business Logic
    
    Required packages:
    - jq: JSON processing for Kubernetes API and Prometheus queries
    - yq: YAML processing (mikefarah/yq v4+) for configuration parsing
    - curl: HTTP requests for Prometheus and API endpoints
    - openssl: SSL/TLS operations for certificate validation
    - bc: Mathematical calculations for SLI/SLO threshold comparisons
    - kubectl: Kubernetes command-line tool (if not using k0s)
    
    Application monitoring specific tools:
    - prometheus-client-cli: Prometheus query command-line interface
    - netcat-openbsd: Network connectivity testing for services
    
    Optional packages (for advanced features):
    - prometheus-node-exporter: Local metrics collection
    - grafana-cli: Grafana dashboard management (if used)
    
    Python packages (if Python available):
    - requests: HTTP client library for API health checks
    - prometheus-client: Prometheus metrics collection and queries
    - kubernetes: Kubernetes Python client for advanced pod monitoring

EXAMPLES:
    $0 --check          # Check dependencies
    $0 --install -v     # Install missing dependencies with verbose output

EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            --check)
                CHECK_ONLY=true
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
                echo "Unknown option: $1" >&2
                usage
                exit 1
                ;;
        esac
    done
}

detect_os() {
    if [[ -f /etc/os-release ]]; then
        source /etc/os-release
        OS_ID="$ID"
        OS_VERSION="$VERSION_ID"
        log_verbose "Detected OS: $OS_ID $OS_VERSION"
    else
        log_error "Cannot detect operating system"
        return 1
    fi
}

detect_package_manager() {
    if command -v apt-get &>/dev/null; then
        PACKAGE_MANAGER="apt"
        log_verbose "Using package manager: apt"
    elif command -v yum &>/dev/null; then
        PACKAGE_MANAGER="yum"
        log_verbose "Using package manager: yum"
    elif command -v dnf &>/dev/null; then
        PACKAGE_MANAGER="dnf"
        log_verbose "Using package manager: dnf"
    elif command -v pacman &>/dev/null; then
        PACKAGE_MANAGER="pacman"
        log_verbose "Using package manager: pacman"
    else
        log_error "No supported package manager found"
        return 1
    fi
}

# Define required packages for different package managers
get_required_packages() {
    case "$PACKAGE_MANAGER" in
        apt)
            REQUIRED_PACKAGES=(
                "jq"
                "curl"
                "openssl"
                "bc"
                "netcat-openbsd"
                "dnsutils"
            )
            OPTIONAL_PACKAGES=(
                "prometheus-node-exporter"
                "python3-pip"
                "python3-requests"
            )
            ;;
        yum|dnf)
            REQUIRED_PACKAGES=(
                "jq"
                "curl"
                "openssl"
                "bc"
                "nmap-ncat"
                "bind-utils"
            )
            OPTIONAL_PACKAGES=(
                "prometheus-node-exporter"
                "python3-pip"
                "python3-requests"
            )
            ;;
        pacman)
            REQUIRED_PACKAGES=(
                "jq"
                "curl"
                "openssl"
                "bc"
                "openbsd-netcat"
                "bind-tools"
            )
            OPTIONAL_PACKAGES=(
                "prometheus-node-exporter"
                "python-pip"
                "python-requests"
            )
            ;;
        *)
            log_error "Unsupported package manager: $PACKAGE_MANAGER"
            return 1
            ;;
    esac
}

check_command_availability() {
    local cmd="$1"
    local package="$2"
    local required="$3"
    
    if command -v "$cmd" &>/dev/null; then
        log_verbose "✓ $cmd is available"
        return 0
    else
        if [[ "$required" == "true" ]]; then
            log_error "✗ $cmd is missing (package: $package)"
            return 1
        else
            log_verbose "○ $cmd is missing (optional package: $package)"
            return 0
        fi
    fi
}

check_yq_version() {
    if command -v yq &>/dev/null; then
        local yq_version
        yq_version=$(yq --version 2>/dev/null | head -1)
        
        if [[ "$yq_version" == *"mikefarah/yq"* ]]; then
            log_verbose "✓ yq (mikefarah) is available: $yq_version"
            return 0
        else
            log_error "✗ yq is not the correct version (need mikefarah/yq v4+)"
            return 1
        fi
    else
        log_error "✗ yq is missing"
        return 1
    fi
}

check_kubectl_availability() {
    # Check if kubectl is available (required for application health monitoring)
    if command -v kubectl &>/dev/null; then
        log_verbose "✓ kubectl is available"
        return 0
    elif command -v k0s &>/dev/null; then
        # k0s provides kubectl functionality
        log_verbose "✓ k0s kubectl is available"
        return 0
    else
        log_error "✗ kubectl or k0s is missing (required for Kubernetes pod monitoring)"
        return 1
    fi
}

check_prometheus_connectivity() {
    # Check if Prometheus is accessible (important for SLO/SLI monitoring)
    log_verbose "Checking Prometheus connectivity..."
    
    # Try common Prometheus endpoints in order of likelihood
    local endpoints=(
        "http://prometheus-server.monitoring.svc.cluster.local:80"
        "http://prometheus-server.monitoring:80"
        "http://prometheus.monitoring:9090"
        "http://prometheus:9090"
        "http://localhost:9090"
    )
    
    for endpoint in "${endpoints[@]}"; do
        if curl -s --max-time 3 "${endpoint}/api/v1/status/config" >/dev/null 2>&1 || \
           curl -s --max-time 3 "${endpoint}/api/v1/status/buildinfo" >/dev/null 2>&1 || \
           curl -s --max-time 3 "${endpoint}/-/healthy" >/dev/null 2>&1; then
            log_verbose "✓ Prometheus is accessible at $endpoint"
            return 0
        fi
    done
    
    log_verbose "○ Prometheus is not accessible at common endpoints (may affect SLO/SLI monitoring)"
    log_verbose "  Configure the endpoint in applications-thresholds.yaml if Prometheus is available"
    return 0  # Not critical for dependency check
}

install_yq() {
    log_info "Installing yq (mikefarah/yq v4)..."
    
    # Install yq binary directly from GitHub releases
    local yq_version="v4.35.2"
    local yq_binary="/usr/local/bin/yq"
    local arch
    
    case "$(uname -m)" in
        x86_64) arch="amd64" ;;
        aarch64) arch="arm64" ;;
        armv7l) arch="arm" ;;
        *) 
            log_error "Unsupported architecture for yq installation: $(uname -m)"
            return 1
            ;;
    esac
    
    local download_url="https://github.com/mikefarah/yq/releases/download/${yq_version}/yq_linux_${arch}"
    
    if curl -L "$download_url" -o /tmp/yq 2>/dev/null; then
        sudo chmod +x /tmp/yq
        sudo mv /tmp/yq "$yq_binary"
        log_verbose "✓ yq installed successfully"
        return 0
    else
        log_error "Failed to install yq"
        return 1
    fi
}

install_package() {
    local package="$1"
    
    log_info "Installing package: $package"
    
    case "$PACKAGE_MANAGER" in
        apt)
            sudo apt-get update -qq
            sudo apt-get install -y "$package"
            ;;
        yum)
            sudo yum install -y "$package"
            ;;
        dnf)
            sudo dnf install -y "$package"
            ;;
        pacman)
            sudo pacman -S --noconfirm "$package"
            ;;
        *)
            log_error "Unsupported package manager for installation: $PACKAGE_MANAGER"
            return 1
            ;;
    esac
}

install_python_packages() {
    if command -v pip3 &>/dev/null; then
        log_info "Installing Python packages for Layer 4..."
        
        local python_packages=(
            "requests>=2.25.0"
            "prometheus-client>=0.14.0"
        )
        
        # Try to install kubernetes Python client if not in restricted environment
        if pip3 install --dry-run kubernetes &>/dev/null; then
            python_packages+=("kubernetes>=24.0.0")
        fi
        
        for package in "${python_packages[@]}"; do
            if pip3 install --user "$package" &>/dev/null; then
                log_verbose "✓ Installed Python package: $package"
            else
                log_verbose "○ Failed to install optional Python package: $package"
            fi
        done
    else
        log_verbose "○ pip3 not available, skipping Python package installation"
    fi
}

check_dependencies() {
    log_info "Checking Layer 4 (Applications & Business Logic) dependencies..."
    
    local missing_required=0
    local missing_optional=0
    
    # Check core system commands
    check_command_availability "jq" "jq" "true" || missing_required=1
    check_command_availability "curl" "curl" "true" || missing_required=1
    check_command_availability "openssl" "openssl" "true" || missing_required=1
    check_command_availability "bc" "bc" "true" || missing_required=1
    
    # Check network tools
    if ! check_command_availability "nc" "netcat-openbsd" "true"; then
        if ! check_command_availability "netcat" "netcat-openbsd" "true"; then
            missing_required=1
        fi
    fi
    
    if ! check_command_availability "dig" "dnsutils" "true"; then
        if ! check_command_availability "nslookup" "dnsutils" "true"; then
            missing_required=1
        fi
    fi
    
    # Check yq version specifically
    check_yq_version || missing_required=1
    
    # Check kubectl availability
    check_kubectl_availability || missing_required=1
    
    # Check optional tools
    check_command_availability "prometheus-node-exporter" "prometheus-node-exporter" "false" || missing_optional=1
    check_command_availability "python3" "python3" "false" || missing_optional=1
    check_command_availability "pip3" "python3-pip" "false" || missing_optional=1
    
    # Check Prometheus connectivity (informational)
    check_prometheus_connectivity
    
    # Check Python packages if available
    if command -v python3 &>/dev/null; then
        log_verbose "Checking Python packages..."
        if python3 -c "import requests" &>/dev/null; then
            log_verbose "✓ Python requests package is available"
        else
            log_verbose "○ Python requests package is missing (optional)"
            missing_optional=1
        fi
        
        if python3 -c "import prometheus_client" &>/dev/null; then
            log_verbose "✓ Python prometheus_client package is available"
        else
            log_verbose "○ Python prometheus_client package is missing (optional)"
            missing_optional=1
        fi
    fi
    
    # Summary
    if [[ $missing_required -eq 0 ]]; then
        log_info "✓ All required dependencies are available"
        if [[ $missing_optional -gt 0 ]]; then
            log_info "○ Some optional dependencies are missing (Layer 4 will work with reduced functionality)"
        fi
        return 0
    else
        log_error "✗ Missing required dependencies for Layer 4"
        return 1
    fi
}

install_dependencies() {
    log_info "Installing Layer 4 (Applications & Business Logic) dependencies..."
    
    detect_os || return 1
    detect_package_manager || return 1
    get_required_packages
    
    local failed_packages=()
    
    # Update package lists
    case "$PACKAGE_MANAGER" in
        apt)
            log_verbose "Updating package lists..."
            sudo apt-get update -qq
            ;;
        yum|dnf)
            log_verbose "Updating package cache..."
            sudo "$PACKAGE_MANAGER" makecache -q
            ;;
    esac
    
    # Install required packages
    for package in "${REQUIRED_PACKAGES[@]}"; do
        if ! install_package "$package"; then
            failed_packages+=("$package")
        fi
    done
    
    # Install yq specifically
    if ! command -v yq &>/dev/null || ! check_yq_version; then
        if ! install_yq; then
            failed_packages+=("yq")
        fi
    fi
    
    # Install optional packages (don't fail if these don't install)
    for package in "${OPTIONAL_PACKAGES[@]}"; do
        if ! install_package "$package"; then
            log_verbose "○ Failed to install optional package: $package"
        fi
    done
    
    # Install Python packages
    install_python_packages
    
    # Report results
    if [[ ${#failed_packages[@]} -eq 0 ]]; then
        log_info "✓ All required dependencies installed successfully"
        return 0
    else
        log_error "✗ Failed to install some required packages: ${failed_packages[*]}"
        return 1
    fi
}

main() {
    parse_args "$@"
    
    # Set log level
    if [[ "$VERBOSE" == true ]]; then
        LOG_LEVEL="VERBOSE"
    fi
    
    log_debug "Layer 4 Dependencies Installer started"
    
    if [[ "$CHECK_ONLY" == true ]]; then
        check_dependencies
        exit $?
    elif [[ "$INSTALL_MODE" == true ]]; then
        install_dependencies
        local install_result=$?
        
        # Verify installation
        log_info "Verifying installation..."
        check_dependencies
        local check_result=$?
        
        if [[ $install_result -eq 0 && $check_result -eq 0 ]]; then
            log_info "✓ Layer 4 dependencies installation completed successfully"
            exit 0
        else
            log_error "✗ Layer 4 dependencies installation completed with errors"
            exit 1
        fi
    else
        echo "Error: Must specify either --check or --install" >&2
        usage
        exit 1
    fi
}

# Execute main function if script is run directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi