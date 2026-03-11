#!/bin/bash

MINIO_URL=""
MINIO_ACCESS_KEY=""
MINIO_SECRET_KEY=""
MINIO_BUCKET=""
MINIO_REGION=""
VERSIONING_MAJOR_INCREMENT=0
VERSIONING_MINOR_INCREMENT=1
VERSIONING_PATCH_INCREMENT=0
VERSIONING_TIMESTAMP_FORMAT="%Y%m%d-%H%M%S"
ARCHIVE_COMPRESSION_LEVEL=6
ARCHIVE_EXCLUDE_PATTERNS="*.log,tmp/*,.git"
ARCHIVE_INCLUDE_CHECKSUMS=1

load_minio_config() {
    local config_file="$1"
    
    if [[ ! -f "$config_file" ]]; then
        log_error "Configuration file not found: $config_file"
        return 1
    fi
    
    log_debug "Loading MinIO configuration from $config_file"
    
    local section=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        line=$(echo "$line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        
        if [[ "$line" =~ ^\[(.+)\]$ ]]; then
            section="${BASH_REMATCH[1]}"
            continue
        fi
        
        if [[ -z "$line" || "$line" =~ ^# ]]; then
            continue
        fi
        
        if [[ "$line" =~ ^([^=]+)=(.*)$ ]]; then
            local key="${BASH_REMATCH[1]}"
            local value="${BASH_REMATCH[2]}"
            
            case "$section" in
                "minio")
                    case "$key" in
                        "url") MINIO_URL="$value" ;;
                        "access_key") MINIO_ACCESS_KEY="$value" ;;
                        "secret_key") MINIO_SECRET_KEY="$value" ;;
                        "bucket") MINIO_BUCKET="$value" ;;
                        "region") MINIO_REGION="$value" ;;
                    esac
                    ;;
                "versioning")
                    case "$key" in
                        "major_increment") VERSIONING_MAJOR_INCREMENT=$(bool_to_int "$value") ;;
                        "minor_increment") VERSIONING_MINOR_INCREMENT=$(bool_to_int "$value") ;;
                        "patch_increment") VERSIONING_PATCH_INCREMENT=$(bool_to_int "$value") ;;
                        "timestamp_format") VERSIONING_TIMESTAMP_FORMAT="$value" ;;
                    esac
                    ;;
                "archive")
                    case "$key" in
                        "compression_level") ARCHIVE_COMPRESSION_LEVEL="$value" ;;
                        "exclude_patterns") ARCHIVE_EXCLUDE_PATTERNS="$value" ;;
                        "include_checksums") ARCHIVE_INCLUDE_CHECKSUMS=$(bool_to_int "$value") ;;
                    esac
                    ;;
            esac
        fi
    done < "$config_file"
    
    configure_aws_cli
    return 0
}

bool_to_int() {
    local value="$1"
    case "${value,,}" in
        "true"|"yes"|"1") echo "1" ;;
        *) echo "0" ;;
    esac
}

configure_aws_cli() {
    log_debug "Configuring AWS CLI for MinIO"
    
    export AWS_ACCESS_KEY_ID="$MINIO_ACCESS_KEY"
    export AWS_SECRET_ACCESS_KEY="$MINIO_SECRET_KEY"
    export AWS_DEFAULT_REGION="${MINIO_REGION:-us-east-1}"
    export AWS_ENDPOINT_URL="$MINIO_URL"
}

validate_minio_connection() {
    log_debug "Validating MinIO connection"
    
    if [[ -z "$MINIO_URL" || -z "$MINIO_ACCESS_KEY" || -z "$MINIO_SECRET_KEY" || -z "$MINIO_BUCKET" ]]; then
        log_error "Missing required MinIO configuration"
        return 1
    fi
    
    if ! aws s3 ls "s3://$MINIO_BUCKET/" >/dev/null 2>&1; then
        log_error "Failed to access MinIO bucket: $MINIO_BUCKET"
        return 1
    fi
    
    log_debug "MinIO connection validated successfully"
    return 0
}

get_existing_versions() {
    log_debug "Fetching existing versions from S3"
    
    local dir_name=$(basename "$SCRIPT_DIR")
    local prefix="${dir_name}/${dir_name}-v"
    local versions=()
    
    log_debug "Searching for objects with prefix: $prefix"
    
    local objects
    objects=$(aws s3api list-objects-v2 \
        --bucket "$MINIO_BUCKET" \
        --prefix "$prefix" \
        --query 'Contents[].Key' \
        --output json 2>/dev/null) || return 1
    
    if [[ "$objects" != "null" && "$objects" != "[]" ]]; then
        while IFS= read -r object; do
            local filename
            filename=$(basename "$object" .tar.gz)
            if [[ "$filename" =~ ${dir_name}-v([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
                local version="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}.${BASH_REMATCH[3]}"
                versions+=("$version")
                log_debug "Found version: $version from object: $object"
            fi
        done < <(echo "$objects" | jq -r '.[]?' 2>/dev/null || true)
    fi
    
    printf '%s\n' "${versions[@]}" | sort -V | tail -1
}

increment_version() {
    local current_version="$1"
    
    if [[ -z "$current_version" || ! "$current_version" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
        echo "1.0.0"
        return 0
    fi
    
    local major="${BASH_REMATCH[1]}"
    local minor="${BASH_REMATCH[2]}"
    local patch="${BASH_REMATCH[3]}"
    
    if [[ $VERSIONING_MAJOR_INCREMENT -eq 1 ]]; then
        major=$((major + 1))
        minor=0
        patch=0
    elif [[ $VERSIONING_MINOR_INCREMENT -eq 1 ]]; then
        minor=$((minor + 1))
        patch=0
    else
        patch=$((patch + 1))
    fi
    
    echo "$major.$minor.$patch"
}

generate_archive_name() {
    local latest_version
    latest_version=$(get_existing_versions)
    if [[ $? -ne 0 ]]; then
        log_error "Failed to get existing versions"
        return 1
    fi
    
    local new_version
    new_version=$(increment_version "$latest_version")
    
    local dir_name=$(basename "$SCRIPT_DIR")
    
    echo "${dir_name}-v${new_version}.tar.gz"
}

create_health_check_archive() {
    local archive_path="$1"
    local source_dir="$SCRIPT_DIR"
    
    log_info "Creating archive: $(basename "$archive_path")"
    log_debug "Archive path: $archive_path"
    log_debug "Source directory: $source_dir"
    
    local exclude_args=()
    IFS=',' read -ra exclude_patterns <<< "$ARCHIVE_EXCLUDE_PATTERNS"
    for pattern in "${exclude_patterns[@]}"; do
        exclude_args+=(--exclude="$pattern")
    done
    
    if ! tar czf "$archive_path" \
        "${exclude_args[@]}" \
        -C "$(dirname "$source_dir")" \
        "$(basename "$source_dir")" 2>/dev/null; then
        log_error "Failed to create archive"
        return 1
    fi
    
    local archive_size
    archive_size=$(du -h "$archive_path" | cut -f1)
    log_verbose "Archive created successfully: $archive_size"
    
    if [[ $ARCHIVE_INCLUDE_CHECKSUMS -eq 1 ]]; then
        create_checksum "$archive_path"
    fi
    
    return 0
}

create_checksum() {
    local archive_path="$1"
    local checksum_file="${archive_path}.sha256"
    
    log_debug "Creating checksum file: $checksum_file"
    
    if ! sha256sum "$archive_path" > "$checksum_file"; then
        log_warning "Failed to create checksum file"
        return 1
    fi
    
    log_debug "Checksum created successfully"
    return 0
}

ensure_s3_directory() {
    local dir_name="$1"
    local s3_dir="${dir_name}/"
    
    log_debug "Ensuring S3 directory exists: s3://$MINIO_BUCKET/$s3_dir"
    
    # Check if directory already exists by trying to list objects with the prefix
    local objects
    objects=$(aws s3api list-objects-v2 \
        --bucket "$MINIO_BUCKET" \
        --prefix "$s3_dir" \
        --max-items 1 \
        --query 'Contents[].Key' \
        --output json 2>/dev/null) || true
    
    # If directory doesn't exist (no objects found), create a placeholder
    if [[ "$objects" == "null" || "$objects" == "[]" ]]; then
        log_debug "Directory doesn't exist, creating: s3://$MINIO_BUCKET/$s3_dir"
        # Create a zero-byte placeholder file to establish the directory
        local temp_file
        temp_file=$(mktemp)
        if aws s3 cp "$temp_file" "s3://$MINIO_BUCKET/${s3_dir}.directory_placeholder" >/dev/null 2>&1; then
            log_debug "Directory placeholder created successfully"
        else
            log_warning "Failed to create directory placeholder, continuing anyway"
        fi
        rm -f "$temp_file"
    else
        log_debug "Directory already exists"
    fi
    
    return 0
}

upload_to_s3() {
    local archive_path="$1"
    local archive_name="$2"
    local dir_name=$(basename "$SCRIPT_DIR")
    local s3_key="${dir_name}/${archive_name}"
    
    # Ensure the S3 directory exists
    ensure_s3_directory "$dir_name"
    
    log_info "Uploading to S3: s3://$MINIO_BUCKET/$s3_key"
    
    local upload_args=(
        "s3" "cp" "$archive_path" "s3://$MINIO_BUCKET/$s3_key"
    )
    
    if [[ $VERBOSE -eq 1 ]]; then
        upload_args+=("--cli-read-timeout" "0")
    fi
    
    if ! aws "${upload_args[@]}"; then
        log_error "S3 upload failed"
        return 1
    fi
    
    if [[ $ARCHIVE_INCLUDE_CHECKSUMS -eq 1 ]]; then
        upload_checksum "$archive_path" "$archive_name"
    fi
    
    log_info "Upload completed successfully"
    return 0
}

upload_checksum() {
    local archive_path="$1"
    local archive_name="$2"
    local checksum_file="${archive_path}.sha256"
    local dir_name=$(basename "$SCRIPT_DIR")
    local checksum_key="${dir_name}/${archive_name}.sha256"
    
    if [[ -f "$checksum_file" ]]; then
        log_debug "Uploading checksum: s3://$MINIO_BUCKET/$checksum_key"
        aws s3 cp "$checksum_file" "s3://$MINIO_BUCKET/$checksum_key" >/dev/null 2>&1
    fi
}

verify_upload() {
    local archive_name="$1"
    local dir_name=$(basename "$SCRIPT_DIR")
    local s3_key="${dir_name}/${archive_name}"
    
    log_debug "Verifying upload: s3://$MINIO_BUCKET/$s3_key"
    
    if ! aws s3api head-object --bucket "$MINIO_BUCKET" --key "$s3_key" >/dev/null 2>&1; then
        log_error "Upload verification failed: object not found"
        return 1
    fi
    
    log_debug "Upload verification successful"
    return 0
}

# Health Monitoring Results Upload Functions
# These functions handle uploading health monitoring results to MinIO

get_hostname() {
    local hostname
    if ! hostname=$(hostname -f 2>/dev/null); then
        # Fallback to short hostname if FQDN fails
        hostname=$(hostname 2>/dev/null || echo "unknown")
    fi
    echo "$hostname"
}

get_folder_hostname() {
    local hostname
    hostname=$(get_hostname)
    
    # Remove IP address portion from hostname (anything after the last dot that looks like an IP)
    # Pattern: hostname.IP.ADDRESS -> hostname
    if [[ "$hostname" =~ ^(.+)\.([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        # Extract everything before the IP address
        hostname="${BASH_REMATCH[1]}"
    fi
    
    echo "$hostname"
}

get_utc7_timestamp() {
    # Generate UTC+7 timestamp in format YYYYMMDD-HHMMSS
    # Use TZ environment variable to set timezone to UTC+7
    TZ='UTC-7' date '+%Y%m%d-%H%M%S'
}

generate_monitoring_result_name() {
    local timestamp extension
    timestamp=$(get_utc7_timestamp)
    extension="${1:-json}"  # Default to json if no extension provided
    
    echo "health-monitor-${timestamp}.${extension}"
}

create_monitoring_result_file() {
    local result_file="$1"
    local json_content="$2"
    
    log_debug "Creating monitoring result file: $result_file"
    
    # Write JSON content to file
    if ! echo "$json_content" > "$result_file"; then
        log_error "Failed to create monitoring result file"
        return 1
    fi
    
    log_verbose "Monitoring result file created: $(basename "$result_file")"
    return 0
}

upload_monitoring_result_to_s3() {
    local result_file="$1"
    local result_name="$2"
    local folder_hostname dir_name s3_key
    
    folder_hostname=$(get_folder_hostname)
    dir_name="$folder_hostname"  # Use folder-friendly hostname as directory name
    s3_key="${dir_name}/${result_name}"
    
    log_info "Uploading monitoring result to S3: s3://$MINIO_BUCKET/$s3_key"
    
    # Upload the result file
    if ! aws s3 cp "$result_file" "s3://$MINIO_BUCKET/$s3_key"; then
        log_error "Failed to upload monitoring result to S3"
        return 1
    fi
    
    log_info "Monitoring result uploaded successfully"
    return 0
}

configure_monitoring_bucket() {
    # Override the default bucket with 'monitoring' for health monitoring results
    export MINIO_BUCKET="monitoring"
    log_debug "Using monitoring bucket: $MINIO_BUCKET"
}

upload_health_monitoring_results() {
    local json_content="$1"
    local temp_dir result_file result_name original_bucket
    
    # Store original bucket and configure monitoring bucket
    original_bucket="$MINIO_BUCKET"
    configure_monitoring_bucket
    
    # Create temporary file for the monitoring result
    temp_dir=$(mktemp -d)
    result_name=$(generate_monitoring_result_name "json")
    result_file="${temp_dir}/${result_name}"
    
    log_debug "Preparing to upload health monitoring results"
    log_debug "Result file: $result_file"
    log_debug "Result name: $result_name"
    
    # Create the monitoring result file
    if ! create_monitoring_result_file "$result_file" "$json_content"; then
        rm -rf "$temp_dir"
        export MINIO_BUCKET="$original_bucket"  # Restore original bucket
        return 1
    fi
    
    # Configure AWS CLI for MinIO
    if ! configure_aws_cli; then
        log_error "Failed to configure AWS CLI for MinIO"
        rm -rf "$temp_dir"
        export MINIO_BUCKET="$original_bucket"  # Restore original bucket
        return 1
    fi
    
    # Validate MinIO connection
    if ! validate_minio_connection; then
        log_error "MinIO connection validation failed"
        rm -rf "$temp_dir"
        export MINIO_BUCKET="$original_bucket"  # Restore original bucket
        return 1
    fi
    
    # Upload to S3
    if ! upload_monitoring_result_to_s3 "$result_file" "$result_name"; then
        rm -rf "$temp_dir"
        export MINIO_BUCKET="$original_bucket"  # Restore original bucket
        return 1
    fi
    
    # Cleanup temporary file
    rm -rf "$temp_dir"
    
    # Restore original bucket
    export MINIO_BUCKET="$original_bucket"
    
    log_info "Health monitoring results uploaded successfully to MinIO"
    return 0
}

create_log_capture_file() {
    local log_file="$1"
    local timestamp
    timestamp=$(date -u --iso-8601=seconds)
    
    cat > "$log_file" << EOF
# Health Monitor Debug Log
# Generated: $timestamp
# Command: health-monitor.sh --upload-minio -d
# Hostname: $(hostname -f 2>/dev/null || hostname)
# System: $(uname -a)
# ========================================

EOF
    
    return 0
}

append_to_log_capture() {
    local log_file="$1"
    local content="$2"
    
    echo "$content" >> "$log_file"
    return 0
}

upload_log_file_to_s3() {
    local log_file="$1"
    local log_name="$2"
    local folder_hostname dir_name s3_key
    
    folder_hostname=$(get_folder_hostname)
    dir_name="$folder_hostname"
    s3_key="${dir_name}/${log_name}"
    
    log_info "Uploading debug log to S3: s3://$MINIO_BUCKET/$s3_key"
    
    # Upload the log file
    if ! aws s3 cp "$log_file" "s3://$MINIO_BUCKET/$s3_key"; then
        log_error "Failed to upload debug log to S3"
        return 1
    fi
    
    log_info "Debug log uploaded successfully"
    return 0
}

upload_comprehensive_monitoring_results() {
    local json_content="$1"
    local debug_enabled="$2"
    local log_content="$3"
    
    local timestamp result_log_name
    local temp_dir log_file
    local upload_success=true
    local original_bucket
    
    # Store original bucket and configure monitoring bucket
    original_bucket="$MINIO_BUCKET"
    configure_monitoring_bucket
    
    # Create temporary files
    temp_dir=$(mktemp -d)
    timestamp=$(get_utc7_timestamp)
    result_log_name="health-monitor-${timestamp}.log"
    log_file="${temp_dir}/${result_log_name}"
    
    log_debug "Preparing log file upload to MinIO"
    log_debug "Log file: $log_file"
    
    # Configure AWS CLI for MinIO
    if ! configure_aws_cli; then
        log_error "Failed to configure AWS CLI for MinIO"
        rm -rf "$temp_dir"
        export MINIO_BUCKET="$original_bucket"  # Restore original bucket
        return 1
    fi
    
    # Validate MinIO connection
    if ! validate_minio_connection; then
        log_error "MinIO connection validation failed"
        rm -rf "$temp_dir"
        export MINIO_BUCKET="$original_bucket"  # Restore original bucket
        return 1
    fi
    
    # Always create and upload log file only (never upload JSON files)
    if [[ -n "$log_content" ]]; then
        # Create and upload log file
        create_log_capture_file "$log_file"
        echo "$log_content" >> "$log_file"
        
        # Upload log file
        if ! upload_log_file_to_s3 "$log_file" "$result_log_name"; then
            log_error "Failed to upload debug log"
            upload_success=false
        fi
    else
        log_warning "No log content available for upload"
        upload_success=false
    fi
    
    # Cleanup temporary files
    rm -rf "$temp_dir"
    
    # Restore original bucket
    export MINIO_BUCKET="$original_bucket"
    
    if [[ "$upload_success" == true ]]; then
        log_info "Health monitoring log uploaded successfully to MinIO"
        return 0
    else
        return 1
    fi
}
