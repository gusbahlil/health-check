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
Layer 3 Dependencies Installer v${VERSION}

USAGE:
    $0 [OPTIONS]

OPTIONS:
    --check         Check dependencies only (don't install)
    --install       Install missing dependencies
    -v, --verbose   Enable verbose output
    -h, --help      Show this help message

DESCRIPTION:
    Installs and validates dependencies for Layer 3: Middleware & Application Runtimes
    
    Required packages:
    - jq: JSON processing
    - yq: YAML processing (mikefarah/yq v4+)
    - curl: HTTP requests
    - openssl: SSL/TLS operations
    - bc: Mathematical calculations
    - dig: DNS lookups
    - netcat-openbsd: Network connectivity testing
    
    Middleware-specific tools:
    - kcat (formerly kafkacat): Kafka command-line producer/consumer
    - redis-cli: Redis command-line interface
    - postgresql-client: PostgreSQL client tools
    
    Optional packages (for advanced features):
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
        PKG_UPDATE="apt-get update"
        PKG_INSTALL="apt-get install -y"
        log_verbose "Using package manager: apt-get"
    elif command -v yum >/dev/null 2>&1; then
        PKG_MANAGER="yum"
        PKG_UPDATE="yum makecache"
        PKG_INSTALL="yum install -y"
        log_verbose "Using package manager: yum"
    elif command -v dnf >/dev/null 2>&1; then
        PKG_MANAGER="dnf"
        PKG_UPDATE="dnf makecache"
        PKG_INSTALL="dnf install -y"
        log_verbose "Using package manager: dnf"
    else
        log_error "No supported package manager found (apt-get, yum, dnf)"
        return 1
    fi
}

# Check if a command exists
check_command() {
    local cmd="$1"
    local description="$2"
    
    if command -v "$cmd" >/dev/null 2>&1; then
        log_verbose "✓ $description ($cmd) is available"
        return 0
    else
        log_verbose "✗ $description ($cmd) is missing"
        return 1
    fi
}

# Check basic dependencies
check_basic_dependencies() {
    local missing_deps=()
    
    log_info "Checking basic dependencies..."
    
    # Core utilities
    check_command "jq" "JSON processor" || missing_deps+=("jq")
    check_command "curl" "HTTP client" || missing_deps+=("curl")
    check_command "openssl" "SSL/TLS tools" || missing_deps+=("openssl")
    check_command "bc" "Calculator" || missing_deps+=("bc")
    check_command "dig" "DNS lookup" || missing_deps+=("dnsutils")
    
    # Network testing tools
    if ! check_command "nc" "Netcat"; then
        missing_deps+=("netcat-openbsd")
    fi
    
    # Check yq (YAML processor) - specific version requirements
    if command -v yq >/dev/null 2>&1; then
        local yq_version
        yq_version=$(yq --version 2>/dev/null | grep -o "v[0-9]" | head -1 | cut -c2- || echo "0")
        if [[ "$yq_version" -ge 4 ]]; then
            log_verbose "✓ YAML processor (yq v$yq_version) is available"
        else
            log_verbose "✗ YAML processor (yq v4+) is required, found v$yq_version"
            missing_deps+=("yq")
        fi
    else
        log_verbose "✗ YAML processor (yq) is missing"
        missing_deps+=("yq")
    fi
    
    if [[ ${#missing_deps[@]} -gt 0 ]]; then
        log_warning "Missing basic dependencies: ${missing_deps[*]}"
        return 1
    else
        log_info "All basic dependencies satisfied"
        return 0
    fi
}

# Check middleware-specific dependencies
check_middleware_dependencies() {
    local missing_deps=()
    
    log_info "Checking middleware-specific dependencies..."
    
    # Kafka tools
    if ! check_command "kcat" "Kafka command-line tool"; then
        if ! check_command "kafkacat" "Kafka command-line tool (legacy)"; then
            missing_deps+=("kcat")
        fi
    fi
    
    # Redis tools
    check_command "redis-cli" "Redis command-line interface" || missing_deps+=("redis-tools")
    
    # PostgreSQL tools
    check_command "psql" "PostgreSQL client" || missing_deps+=("postgresql-client")
    
    if [[ ${#missing_deps[@]} -gt 0 ]]; then
        log_warning "Missing middleware dependencies: ${missing_deps[*]}"
        return 1
    else
        log_info "All middleware dependencies satisfied"
        return 0
    fi
}

# Check Python dependencies
check_python_dependencies() {
    local missing_deps=()
    
    log_info "Checking Python dependencies..."
    
    if command -v python3 >/dev/null 2>&1; then
        log_verbose "✓ Python 3 is available"
        
        # Check Python packages
        if ! python3 -c "import requests" >/dev/null 2>&1; then
            log_verbose "✗ Python requests library is missing"
            missing_deps+=("python3-requests")
        else
            log_verbose "✓ Python requests library is available"
        fi
        
        if ! python3 -c "import prometheus_client" >/dev/null 2>&1; then
            log_verbose "✗ Python prometheus_client library is missing"
            missing_deps+=("python3-prometheus-client")
        else
            log_verbose "✓ Python prometheus_client library is available"
        fi
    else
        log_verbose "✗ Python 3 is missing"
        missing_deps+=("python3")
    fi
    
    if [[ ${#missing_deps[@]} -gt 0 ]]; then
        log_warning "Missing Python dependencies: ${missing_deps[*]}"
        return 1
    else
        log_info "All Python dependencies satisfied"
        return 0
    fi
}

# Install basic dependencies
install_basic_dependencies() {
    log_info "Installing basic dependencies..."
    
    case "$PKG_MANAGER" in
        "apt-get")
            $PKG_INSTALL jq curl openssl bc dnsutils netcat-openbsd
            
            # Install yq v4+ from GitHub releases
            if ! command -v yq >/dev/null 2>&1 || [[ $(yq --version 2>/dev/null | grep -o "v[0-9]" | head -1 | cut -c2- || echo "0") -lt 4 ]]; then
                log_info "Installing yq v4 from GitHub..."
                local yq_version="v4.35.2"  # Use a specific stable version
                local yq_binary="yq_linux_amd64"
                
                curl -sL "https://github.com/mikefarah/yq/releases/download/${yq_version}/${yq_binary}" -o /tmp/yq
                chmod +x /tmp/yq
                mv /tmp/yq /usr/local/bin/yq
                
                if command -v yq >/dev/null 2>&1; then
                    log_info "yq v4 installed successfully"
                else
                    log_error "Failed to install yq v4"
                    return 1
                fi
            fi
            ;;
        "yum"|"dnf")
            $PKG_INSTALL jq curl openssl bc bind-utils nc
            
            # Install yq for RHEL/CentOS
            if ! command -v yq >/dev/null 2>&1; then
                log_info "Installing yq v4 from GitHub..."
                local yq_version="v4.35.2"
                local yq_binary="yq_linux_amd64"
                
                curl -sL "https://github.com/mikefarah/yq/releases/download/${yq_version}/${yq_binary}" -o /tmp/yq
                chmod +x /tmp/yq
                mv /tmp/yq /usr/local/bin/yq
            fi
            ;;
    esac
}

# Install middleware dependencies
install_middleware_dependencies() {
    log_info "Installing middleware-specific dependencies..."
    
    case "$PKG_MANAGER" in
        "apt-get")
            # Install available packages
            $PKG_INSTALL redis-tools postgresql-client
            
            # Install kcat (modern kafkacat)
            if ! command -v kcat >/dev/null 2>&1 && ! command -v kafkacat >/dev/null 2>&1; then
                log_info "Installing kcat (Kafka command-line tool)..."
                if apt-cache search kcat | grep -q "kcat"; then
                    $PKG_INSTALL kcat
                else
                    # Fallback to kafkacat if kcat is not available
                    $PKG_INSTALL kafkacat
                fi
            fi
            ;;
        "yum"|"dnf")
            $PKG_INSTALL redis postgresql
            
            # Install kafkacat/kcat
            if ! command -v kcat >/dev/null 2>&1 && ! command -v kafkacat >/dev/null 2>&1; then
                log_info "Installing kafkacat/kcat..."
                $PKG_INSTALL kafkacat || {
                    log_warning "kafkacat not available in repositories, manual installation may be required"
                }
            fi
            ;;
    esac
}

# Install Python dependencies
install_python_dependencies() {
    log_info "Installing Python dependencies..."
    
    case "$PKG_MANAGER" in
        "apt-get")
            $PKG_INSTALL python3 python3-requests python3-prometheus-client
            ;;
        "yum"|"dnf")
            $PKG_INSTALL python3 python3-requests python3-prometheus-client
            ;;
    esac
}

# Main dependency checking function
check_all_dependencies() {
    local overall_status=0
    
    log_info "Checking Layer 3 dependencies..."
    
    check_basic_dependencies || overall_status=1
    check_middleware_dependencies || overall_status=1
    check_python_dependencies || overall_status=1
    
    return $overall_status
}

# Main dependency installation function
install_all_dependencies() {
    local overall_status=0
    
    log_info "Installing Layer 3 dependencies..."
    
    # Update package cache
    log_info "Updating package cache..."
    if ! $PKG_UPDATE; then
        log_error "Failed to update package cache"
        return 1
    fi
    
    # Install dependencies
    install_basic_dependencies || overall_status=1
    install_middleware_dependencies || overall_status=1
    install_python_dependencies || overall_status=1
    
    # Verify installation
    log_info "Verifying installation..."
    check_all_dependencies || overall_status=1
    
    return $overall_status
}

main() {
    parse_args "$@"
    
    # Set logging level
    if [[ "$VERBOSE" == "true" ]]; then
        export LOG_LEVEL="VERBOSE"
    fi
    
    # Detect system information
    detect_os || exit 1
    detect_package_manager || exit 1
    
    if [[ "$CHECK_ONLY" == "true" ]]; then
        log_info "Checking Layer 3 dependencies..."
        if check_all_dependencies; then
            log_info "All Layer 3 dependencies are satisfied"
            exit 0
        else
            log_error "Some Layer 3 dependencies are missing"
            exit 1
        fi
    elif [[ "$INSTALL_MODE" == "true" ]]; then
        log_info "Installing Layer 3 dependencies..."
        if install_all_dependencies; then
            log_info "Layer 3 dependencies installed successfully"
            exit 0
        else
            log_error "Failed to install some Layer 3 dependencies"
            exit 1
        fi
    else
        # Default behavior: check and suggest installation
        if check_all_dependencies; then
            log_info "All Layer 3 dependencies are satisfied"
            exit 0
        else
            log_warning "Some dependencies are missing. Run with --install to install them."
            exit 1
        fi
    fi
}

# Run main function if script is executed directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi