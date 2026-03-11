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
Layer 2 Dependencies Installer v${VERSION}

USAGE:
    $0 [OPTIONS]

OPTIONS:
    --check         Check dependencies only (don't install)
    --install       Install missing dependencies
    -v, --verbose   Enable verbose output
    -h, --help      Show this help message

DESCRIPTION:
    Installs and validates dependencies for Layer 2: Core Infrastructure Services
    
    Required packages:
    - jq: JSON processing
    - yq: YAML processing (mikefarah/yq v4+)
    - curl: HTTP requests
    - openssl: SSL/TLS operations
    - bc: Mathematical calculations
    - dig: DNS lookups
    - nmap: Network scanning
    - netcat-openbsd: Network connectivity testing
    
    Optional packages (for advanced features):
    - ceph-common: Ceph cluster management
    - mc: MinIO client
    - prometheus-node-exporter: Metrics collection
    
    Python packages:
    - requests: HTTP client library
    - prometheus-client: Prometheus metrics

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
    if command -v apt-get >/dev/null 2>&1; then
        PKG_MANAGER="apt-get"
        PKG_UPDATE_CMD="apt-get update"
        PKG_INSTALL_CMD="apt-get install -y"
        PKG_QUERY_CMD="dpkg -l"
    elif command -v yum >/dev/null 2>&1; then
        PKG_MANAGER="yum"
        PKG_UPDATE_CMD="yum update -y"
        PKG_INSTALL_CMD="yum install -y"
        PKG_QUERY_CMD="rpm -qa"
    elif command -v dnf >/dev/null 2>&1; then
        PKG_MANAGER="dnf"
        PKG_UPDATE_CMD="dnf update -y"
        PKG_INSTALL_CMD="dnf install -y"
        PKG_QUERY_CMD="rpm -qa"
    else
        log_error "No supported package manager found (apt-get, yum, dnf)"
        return 1
    fi
    
    log_verbose "Package manager: $PKG_MANAGER"
}

check_command() {
    local cmd="$1"
    command -v "$cmd" >/dev/null 2>&1
}

check_package_installed() {
    local package="$1"
    
    case "$PKG_MANAGER" in
        apt-get)
            dpkg -l "$package" >/dev/null 2>&1
            ;;
        yum|dnf)
            rpm -q "$package" >/dev/null 2>&1
            ;;
    esac
}

install_package() {
    local package="$1"
    
    log_info "Installing package: $package"
    
    if [[ $EUID -ne 0 ]]; then
        if command -v sudo >/dev/null 2>&1; then
            log_verbose "Using sudo for installation"
            sudo $PKG_INSTALL_CMD "$package"
        else
            log_error "Root privileges required for package installation"
            return 1
        fi
    else
        $PKG_INSTALL_CMD "$package"
    fi
}

check_yq_version() {
    if check_command "yq"; then
        local yq_version
        yq_version=$(yq --version 2>/dev/null | head -1 || echo "unknown")
        
        if echo "$yq_version" | grep -q "mikefarah"; then
            log_verbose "Found yq v4+ (mikefarah/yq)"
            return 0
        else
            log_warning "Found older yq version, mikefarah/yq v4+ recommended"
            return 1
        fi
    else
        return 1
    fi
}

install_yq() {
    log_info "Installing mikefarah/yq v4+"
    
    local yq_version="v4.44.1"
    local yq_binary="yq_linux_amd64"
    local yq_url="https://github.com/mikefarah/yq/releases/download/${yq_version}/${yq_binary}"
    
    local temp_file="/tmp/yq_install"
    
    if check_command "curl"; then
        curl -L "$yq_url" -o "$temp_file" 2>/dev/null
    elif check_command "wget"; then
        wget "$yq_url" -O "$temp_file" 2>/dev/null
    else
        log_error "curl or wget required for yq installation"
        return 1
    fi
    
    if [[ $EUID -ne 0 ]]; then
        if command -v sudo >/dev/null 2>&1; then
            sudo chmod +x "$temp_file"
            sudo mv "$temp_file" /usr/local/bin/yq
        else
            log_error "Root privileges required for yq installation"
            return 1
        fi
    else
        chmod +x "$temp_file"
        mv "$temp_file" /usr/local/bin/yq
    fi
    
    log_verbose "yq installed successfully"
}

check_python_package() {
    local package="$1"
    python3 -c "import $package" >/dev/null 2>&1
}

install_python_package() {
    local package="$1"
    
    log_info "Installing Python package: $package"
    
    if check_command "pip3"; then
        if [[ $EUID -ne 0 ]]; then
            if command -v sudo >/dev/null 2>&1; then
                sudo pip3 install "$package"
            else
                pip3 install --user "$package"
            fi
        else
            pip3 install "$package"
        fi
    else
        log_error "pip3 required for Python package installation"
        return 1
    fi
}

check_dependencies() {
    log_verbose "Starting Layer 2 dependencies management..."
    
    detect_os
    detect_package_manager
    
    local missing_packages=()
    local missing_optional_packages=()
    local missing_python_packages=()
    local overall_status=0
    
    log_verbose "Checking required packages and commands for Layer 2..."
    
    # Required packages with their commands
    local required_deps=(
        "jq:jq"
        "yq:yq"  # Special handling needed
        "curl:curl"
        "openssl:openssl"
        "bc:bc"
        "dig:dig"
        "nmap:nmap"
        "netcat-openbsd:nc"
    )
    
    for dep in "${required_deps[@]}"; do
        local package="${dep%:*}"
        local command="${dep#*:}"
        
        if check_package_installed "$package"; then
            log_verbose "Package $package is installed"
        else
            log_verbose "Package $package is missing"
        fi
        
        if check_command "$command"; then
            log_verbose "Commands for $command are available"
        else
            case "$package" in
                "yq")
                    if ! check_yq_version; then
                        log_verbose "yq v4+ (mikefarah/yq) not found"
                        missing_packages+=("yq")
                    fi
                    ;;
                "dig")
                    # dig might be in dnsutils package
                    if ! check_package_installed "dnsutils"; then
                        missing_packages+=("dnsutils")
                    fi
                    ;;
                *)
                    missing_packages+=("$package")
                    ;;
            esac
        fi
        
        # Special handling for commands that might be available from other sources
        if check_command "$command" && ! check_package_installed "$package"; then
            log_verbose "Package $package not installed but commands are available (possibly from other sources)"
        fi
    done
    
    # Optional packages
    local optional_deps=(
        "ceph-common:ceph"
        "mc:mc"
        "prometheus-node-exporter:prometheus-node-exporter"
    )
    
    for dep in "${optional_deps[@]}"; do
        local package="${dep%:*}"
        local command="${dep#*:}"
        
        if ! check_command "$command"; then
            log_verbose "Optional package $package is not available"
            missing_optional_packages+=("$package")
        else
            log_verbose "Optional package $package is available"
        fi
    done
    
    # Python packages
    local python_deps=("requests" "prometheus_client")
    
    log_verbose "Checking Python packages..."
    for package in "${python_deps[@]}"; do
        if check_python_package "$package"; then
            log_verbose "Python package $package is available"
        else
            log_verbose "Python package $package is missing"
            missing_python_packages+=("$package")
        fi
    done
    
    # Report missing dependencies
    if [[ ${#missing_packages[@]} -gt 0 ]]; then
        log_info "Missing packages: ${missing_packages[*]}"
        overall_status=1
    fi
    
    if [[ ${#missing_optional_packages[@]} -gt 0 ]]; then
        log_verbose "Optional packages not available: ${missing_optional_packages[*]}"
        log_verbose "These are optional and provide enhanced monitoring capabilities"
    fi
    
    if [[ ${#missing_python_packages[@]} -gt 0 ]]; then
        log_info "Missing Python packages: ${missing_python_packages[*]}"
        log_verbose "Some Python packages are missing (optional for advanced features)"
    fi
    
    # Additional service checks
    log_verbose "Checking Ceph cluster access..."
    if check_command "ceph"; then
        if ceph health >/dev/null 2>&1; then
            log_verbose "Ceph cluster accessible"
        else
            log_verbose "Ceph command available but cluster not accessible"
        fi
    else
        log_verbose "Ceph command not available"
    fi
    
    log_verbose "Checking MinIO client access..."
    if check_command "mc"; then
        log_verbose "MinIO client (mc) available"
    else
        log_verbose "MinIO client (mc) not available"
    fi
    
    log_verbose "Checking network monitoring tools..."
    local network_tools=("nmap" "nc" "dig")
    local missing_network_tools=()
    
    for tool in "${network_tools[@]}"; do
        if ! check_command "$tool"; then
            missing_network_tools+=("$tool")
        fi
    done
    
    if [[ ${#missing_network_tools[@]} -gt 0 ]]; then
        log_verbose "Missing network tools: ${missing_network_tools[*]}"
        log_verbose "Some network tools are missing"
    fi
    
    return $overall_status
}

install_dependencies() {
    log_info "Installing Layer 2 dependencies..."
    
    # Detect package manager first
    detect_package_manager
    
    local missing_packages=()
    local python_packages=("requests" "prometheus-client")
    
    # Check what's missing
    if ! check_command "jq"; then missing_packages+=("jq"); fi
    if ! check_yq_version; then missing_packages+=("yq-install"); fi
    if ! check_command "curl"; then missing_packages+=("curl"); fi
    if ! check_command "openssl"; then missing_packages+=("openssl"); fi
    if ! check_command "bc"; then missing_packages+=("bc"); fi
    if ! check_command "dig"; then missing_packages+=("dnsutils"); fi
    if ! check_command "nmap"; then missing_packages+=("nmap"); fi
    if ! check_command "nc"; then missing_packages+=("netcat-openbsd"); fi
    
    # Update package list
    if [[ ${#missing_packages[@]} -gt 0 ]]; then
        log_info "Updating package list..."
        if [[ $EUID -ne 0 ]] && command -v sudo >/dev/null 2>&1; then
            sudo $PKG_UPDATE_CMD
        elif [[ $EUID -eq 0 ]]; then
            $PKG_UPDATE_CMD
        fi
        
        # Install packages
        local packages_to_install=()
        for pkg in "${missing_packages[@]}"; do
            if [[ "$pkg" != "yq-install" ]]; then
                packages_to_install+=("$pkg")
            fi
        done
        
        if [[ ${#packages_to_install[@]} -gt 0 ]]; then
            log_info "Installing packages: ${packages_to_install[*]}"
            
            if [[ $EUID -ne 0 ]] && command -v sudo >/dev/null 2>&1; then
                sudo $PKG_INSTALL_CMD "${packages_to_install[@]}"
            elif [[ $EUID -eq 0 ]]; then
                $PKG_INSTALL_CMD "${packages_to_install[@]}"
            fi
        fi
        
        # Install yq separately if needed
        if [[ " ${missing_packages[*]} " =~ " yq-install " ]]; then
            install_yq
        fi
    fi
    
    # Install Python packages
    log_verbose "Installing Python packages..."
    for package in "${python_packages[@]}"; do
        if ! check_python_package "$package"; then
            # Install pip3 if not available
            if ! check_command "pip3"; then
                log_info "Installing pip3..."
                if [[ $EUID -ne 0 ]] && command -v sudo >/dev/null 2>&1; then
                    sudo $PKG_INSTALL_CMD python3-pip
                elif [[ $EUID -eq 0 ]]; then
                    $PKG_INSTALL_CMD python3-pip
                fi
            fi
            
            install_python_package "$package" || log_warning "Failed to install Python package: $package"
        fi
    done
    
    # Install optional packages (best effort)
    local optional_packages=("ceph-common" "mc" "prometheus-node-exporter")
    for package in "${optional_packages[@]}"; do
        if ! check_package_installed "$package"; then
            log_verbose "Attempting to install optional package: $package"
            install_package "$package" || log_verbose "Optional package $package not available in repositories"
        fi
    done
    
    log_info "Layer 2 dependencies installation completed"
}

main() {
    parse_args "$@"
    
    if [[ "$CHECK_ONLY" == false && "$INSTALL_MODE" == false ]]; then
        log_error "Must specify either --check or --install"
        usage
        exit 1
    fi
    
    if [[ "$CHECK_ONLY" == true ]]; then
        if check_dependencies; then
            log_info "All required Layer 2 dependencies are available"
            exit 0
        else
            log_error "Missing Layer 2 dependencies. Run with --install to install them"
            exit 1
        fi
    fi
    
    if [[ "$INSTALL_MODE" == true ]]; then
        install_dependencies
        
        # Verify installation
        if check_dependencies; then
            log_info "Layer 2 dependencies successfully installed and verified"
            exit 0
        else
            log_error "Some Layer 2 dependencies failed to install"
            exit 1
        fi
    fi
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi