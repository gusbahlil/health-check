#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SHARED_DIR="$SCRIPT_DIR/shared"
CONFIG_DIR="$SCRIPT_DIR/config"
INSTALL_DIR="$SCRIPT_DIR/install"

VERSION="1.0.0"
VERBOSE=0
DEBUG=0
CHECK_CONFIG=0
INSTALL_DEPS=0
CONFIG_FILE="$CONFIG_DIR/minio.ini"

source "$SHARED_DIR/utils.sh"
source "$SHARED_DIR/minio-utils.sh"

usage() {
    echo "MinIO S3 Upload System for Health Check Directory"
    echo "Usage: $0 [OPTIONS]"
    echo ""
    echo "Options:"
    echo "  -v, --verbose       Enable verbose output"
    echo "  -d, --debug         Enable debug output"
    echo "  -c, --config FILE   Use custom config file (default: config/minio.ini)"
    echo "  --check            Validate configuration only"
    echo "  --install-deps     Install required dependencies"
    echo "  -h, --help         Show this help message"
    echo "  --version          Show version information"
    echo ""
    echo "Examples:"
    echo "  $0                 # Basic upload"
    echo "  $0 -v              # Verbose upload"
    echo "  $0 -d              # Debug mode"
    echo "  $0 --check         # Validate configuration"
    echo "  $0 --install-deps  # Install dependencies"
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
            -c|--config)
                CONFIG_FILE="$2"
                shift 2
                ;;
            --check)
                CHECK_CONFIG=1
                shift
                ;;
            --install-deps)
                INSTALL_DEPS=1
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            --version)
                echo "MinIO Upload System v$VERSION"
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

check_dependencies() {
    local missing_deps=()
    
    if ! check_command "aws"; then
        missing_deps+=("aws-cli")
    fi
    
    if ! check_command "jq"; then
        missing_deps+=("jq")
    fi
    
    if ! check_command "sha256sum"; then
        missing_deps+=("coreutils")
    fi
    
    if ! check_command "tar"; then
        missing_deps+=("tar")
    fi
    
    if [[ ${#missing_deps[@]} -gt 0 ]]; then
        log_error "Missing dependencies: ${missing_deps[*]}"
        log_info "Run with --install-deps to install automatically"
        return 1
    fi
    
    return 0
}

validate_config() {
    log_verbose "Validating configuration file: $CONFIG_FILE"
    
    if [[ ! -f "$CONFIG_FILE" ]]; then
        log_error "Configuration file not found: $CONFIG_FILE"
        return 1
    fi
    
    if ! load_minio_config "$CONFIG_FILE"; then
        log_error "Failed to load MinIO configuration"
        return 1
    fi
    
    if ! validate_minio_connection; then
        log_error "Failed to validate MinIO connection"
        return 1
    fi
    
    log_info "Configuration validation successful"
    return 0
}

perform_upload() {
    log_info "Starting MinIO upload process"
    
    local archive_name
    archive_name=$(generate_archive_name)
    if [[ $? -ne 0 ]]; then
        log_error "Failed to generate archive name"
        return 1
    fi
    
    log_verbose "Generated archive name: $archive_name"
    
    local temp_dir
    temp_dir=$(mktemp -d)
    local archive_path="$temp_dir/$archive_name"
    
    trap "rm -rf '$temp_dir'" EXIT
    
    if ! create_health_check_archive "$archive_path"; then
        log_error "Failed to create archive"
        return 1
    fi
    
    if ! upload_to_s3 "$archive_path" "$archive_name"; then
        log_error "Failed to upload archive to S3"
        return 1
    fi
    
    if ! verify_upload "$archive_name"; then
        log_error "Failed to verify upload"
        return 1
    fi
    
    log_info "Upload completed successfully: $archive_name"
    return 0
}

main() {
    parse_args "$@"
    
    if [[ $INSTALL_DEPS -eq 1 ]]; then
        log_info "Installing dependencies..."
        if ! "$INSTALL_DIR/minio-deps.sh" --verbose; then
            log_error "Failed to install dependencies"
            exit 1
        fi
        log_info "Dependencies installed successfully"
        exit 0
    fi
    
    if ! check_dependencies; then
        exit 1
    fi
    
    if [[ $CHECK_CONFIG -eq 1 ]]; then
        validate_config
        exit $?
    fi
    
    if ! validate_config; then
        exit 1
    fi
    
    if ! perform_upload; then
        exit 1
    fi
}

main "$@"