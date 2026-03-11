#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB_DIR="${SCRIPT_DIR}/lib"
CONFIG_DIR="${SCRIPT_DIR}/config"
INSTALL_DIR="${SCRIPT_DIR}/install"

VERSION="1.0.0"
VERBOSE=false
DEBUG=false
CHECK_CONFIG=false
OUTPUT_JSON=false
EXIT_CODE=0

source "${LIB_DIR}/utils.sh"

usage() {
    cat << EOF
Bare Metal Health Monitor v${VERSION}

USAGE:
    $0 [OPTIONS]

OPTIONS:
    -v, --verbose       Enable verbose output
    -d, --debug         Enable debug output
    -c, --check         Check configuration only
    -j, --json          Output in JSON format
    -h, --help          Show this help message

DESCRIPTION:
    Monitors bare metal server health and reports only unhealthy conditions.
    Silent on success, reports problems with severity levels.

    Monitors: CPU, Memory, Storage, System, Network
    Thresholds: WARNING (60%), CRITICAL (75%)

EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            -v|--verbose)
                VERBOSE=true
                shift
                ;;
            -d|--debug)
                DEBUG=true
                VERBOSE=true
                shift
                ;;
            -c|--check)
                CHECK_CONFIG=true
                shift
                ;;
            -j|--json)
                OUTPUT_JSON=true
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

check_dependencies() {
    log_debug "Checking system dependencies..."
    
    if ! "${INSTALL_DIR}/install-deps.sh" --check; then
        log_info "Installing missing dependencies..."
        if ! "${INSTALL_DIR}/install-deps.sh" --install; then
            log_error "Failed to install dependencies"
            exit 1
        fi
    fi
}

load_configuration() {
    log_debug "Loading configuration..."
    
    if [[ -f "${CONFIG_DIR}/health-check.conf" ]]; then
        source "${CONFIG_DIR}/health-check.conf"
    fi
    
    if [[ -f "${CONFIG_DIR}/thresholds.conf" ]]; then
        source "${CONFIG_DIR}/thresholds.conf"
    fi
}

run_health_checks() {
    local issues=()
    
    log_info "Starting bare metal health checks..."
    
    log_verbose "Checking CPU health..."
    if ! source "${LIB_DIR}/cpu.sh"; then
        EXIT_CODE=1
    fi
    
    log_verbose "Checking memory health..."
    if ! source "${LIB_DIR}/memory.sh"; then
        EXIT_CODE=1
    fi
    
    log_verbose "Checking storage health..."
    if ! source "${LIB_DIR}/storage.sh"; then
        EXIT_CODE=1
    fi
    
    log_verbose "Checking system health..."
    if ! source "${LIB_DIR}/system.sh"; then
        EXIT_CODE=1
    fi
    
    log_verbose "Checking network health..."
    if ! source "${LIB_DIR}/network.sh"; then
        EXIT_CODE=1
    fi
}

main() {
    parse_args "$@"
    
    log_debug "Health check started with PID: $$"
    log_debug "Script directory: ${SCRIPT_DIR}"
    
    if [[ "$CHECK_CONFIG" == true ]]; then
        load_configuration
        log_info "Configuration check completed successfully"
        exit 0
    fi
    
    check_dependencies
    load_configuration
    run_health_checks
    
    if [[ "$EXIT_CODE" -eq 0 ]]; then
        log_verbose "All health checks passed"
    else
        log_debug "Health checks completed with issues (exit code: ${EXIT_CODE})"
    fi
    
    exit "$EXIT_CODE"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi