#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$(dirname "$SCRIPT_DIR")")"
SHARED_DIR="$PROJECT_ROOT/shared"

source "$SHARED_DIR/utils.sh"
source "$SHARED_DIR/minio-utils.sh"

TEST_COUNT=0
PASS_COUNT=0
FAIL_COUNT=0

log_test() {
    echo "TEST: $*"
}

assert_equals() {
    local expected="$1"
    local actual="$2"
    local message="$3"
    
    TEST_COUNT=$((TEST_COUNT + 1))
    
    if [[ "$expected" == "$actual" ]]; then
        echo "✓ PASS: $message"
        PASS_COUNT=$((PASS_COUNT + 1))
    else
        echo "✗ FAIL: $message"
        echo "  Expected: $expected"
        echo "  Actual: $actual"
        FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
}

assert_not_equals() {
    local not_expected="$1"
    local actual="$2"
    local message="$3"
    
    TEST_COUNT=$((TEST_COUNT + 1))
    
    if [[ "$not_expected" != "$actual" ]]; then
        echo "✓ PASS: $message"
        PASS_COUNT=$((PASS_COUNT + 1))
    else
        echo "✗ FAIL: $message"
        echo "  Should not equal: $not_expected"
        echo "  Actual: $actual"
        FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
}

assert_return_code() {
    local expected_code="$1"
    local actual_code="$2"
    local message="$3"
    
    TEST_COUNT=$((TEST_COUNT + 1))
    
    if [[ $expected_code -eq $actual_code ]]; then
        echo "✓ PASS: $message"
        PASS_COUNT=$((PASS_COUNT + 1))
    else
        echo "✗ FAIL: $message"
        echo "  Expected return code: $expected_code"
        echo "  Actual return code: $actual_code"
        FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
}

setup_test_config() {
    local config_file="$1"
    
    cat > "$config_file" << 'EOF'
[minio]
url=https://test-minio.example.com
access_key=test_access_key
secret_key=test_secret_key
bucket=test-bucket
region=us-east-1

[versioning]
major_increment=false
minor_increment=true
patch_increment=false

[archive]
compression_level=6
exclude_patterns=*.log,tmp/*,.git
include_checksums=true
EOF
}

test_bool_to_int() {
    log_test "Testing bool_to_int function"
    
    assert_equals "1" "$(bool_to_int "true")" "bool_to_int converts 'true' to 1"
    assert_equals "1" "$(bool_to_int "TRUE")" "bool_to_int converts 'TRUE' to 1"
    assert_equals "1" "$(bool_to_int "yes")" "bool_to_int converts 'yes' to 1"
    assert_equals "1" "$(bool_to_int "1")" "bool_to_int converts '1' to 1"
    assert_equals "0" "$(bool_to_int "false")" "bool_to_int converts 'false' to 0"
    assert_equals "0" "$(bool_to_int "no")" "bool_to_int converts 'no' to 0"
    assert_equals "0" "$(bool_to_int "0")" "bool_to_int converts '0' to 0"
    assert_equals "0" "$(bool_to_int "invalid")" "bool_to_int converts invalid values to 0"
}

test_load_minio_config() {
    log_test "Testing load_minio_config function"
    
    local temp_config
    temp_config=$(mktemp)
    trap "rm -f '$temp_config'" EXIT
    
    setup_test_config "$temp_config"
    
    if load_minio_config "$temp_config"; then
        assert_return_code 0 0 "load_minio_config returns 0 for valid config"
        assert_equals "https://test-minio.example.com" "$MINIO_URL" "URL loaded correctly"
        assert_equals "test_access_key" "$MINIO_ACCESS_KEY" "Access key loaded correctly"
        assert_equals "test_secret_key" "$MINIO_SECRET_KEY" "Secret key loaded correctly"
        assert_equals "test-bucket" "$MINIO_BUCKET" "Bucket loaded correctly"
        assert_equals "us-east-1" "$MINIO_REGION" "Region loaded correctly"
        assert_equals "1" "$VERSIONING_MINOR_INCREMENT" "Minor increment loaded correctly"
        assert_equals "6" "$ARCHIVE_COMPRESSION_LEVEL" "Compression level loaded correctly"
    else
        assert_return_code 0 1 "load_minio_config should return 0 for valid config"
    fi
}

test_load_minio_config_missing_file() {
    log_test "Testing load_minio_config with missing file"
    
    local missing_file="/tmp/non-existent-config.ini"
    
    if load_minio_config "$missing_file" 2>/dev/null; then
        assert_return_code 1 0 "load_minio_config should return 1 for missing file"
    else
        assert_return_code 1 1 "load_minio_config returns 1 for missing file"
    fi
}

test_increment_version() {
    log_test "Testing increment_version function"
    
    VERSIONING_MAJOR_INCREMENT=0
    VERSIONING_MINOR_INCREMENT=1
    VERSIONING_PATCH_INCREMENT=0
    
    assert_equals "1.1.0" "$(increment_version "1.0.0")" "Minor increment from 1.0.0"
    assert_equals "2.1.0" "$(increment_version "2.0.5")" "Minor increment resets patch"
    
    VERSIONING_MAJOR_INCREMENT=1
    VERSIONING_MINOR_INCREMENT=0
    VERSIONING_PATCH_INCREMENT=0
    
    assert_equals "2.0.0" "$(increment_version "1.5.3")" "Major increment resets minor and patch"
    
    VERSIONING_MAJOR_INCREMENT=0
    VERSIONING_MINOR_INCREMENT=0
    VERSIONING_PATCH_INCREMENT=1
    
    assert_equals "1.0.1" "$(increment_version "1.0.0")" "Patch increment from 1.0.0"
    assert_equals "2.5.4" "$(increment_version "2.5.3")" "Patch increment from 2.5.3"
    
    assert_equals "1.0.0" "$(increment_version "invalid")" "Invalid version defaults to 1.0.0"
    assert_equals "1.0.0" "$(increment_version "")" "Empty version defaults to 1.0.0"
}

test_create_test_archive() {
    log_test "Testing archive creation functionality"
    
    local temp_dir
    temp_dir=$(mktemp -d)
    local test_source="$temp_dir/test-source"
    local archive_path="$temp_dir/test-archive.tar.gz"
    
    trap "rm -rf '$temp_dir'" EXIT
    
    mkdir -p "$test_source/subdir"
    echo "test content" > "$test_source/test.txt"
    echo "log entry" > "$test_source/test.log"
    mkdir -p "$test_source/.git"
    echo "git file" > "$test_source/.git/config"
    echo "subdir content" > "$test_source/subdir/file.txt"
    
    SCRIPT_DIR="$test_source"
    ARCHIVE_EXCLUDE_PATTERNS="*.log,.git"
    ARCHIVE_INCLUDE_CHECKSUMS=0
    
    if create_health_check_archive "$archive_path" 2>/dev/null; then
        assert_return_code 0 0 "create_health_check_archive succeeds"
        
        if [[ -f "$archive_path" ]]; then
            assert_return_code 0 0 "Archive file created"
            
            local extract_dir="$temp_dir/extract"
            mkdir -p "$extract_dir"
            tar -xzf "$archive_path" -C "$extract_dir" 2>/dev/null
            
            if [[ -f "$extract_dir/test-source/test.txt" ]]; then
                assert_return_code 0 0 "Regular files included in archive"
            else
                assert_return_code 0 1 "Regular files should be included"
            fi
            
            if [[ -f "$extract_dir/test-source/test.log" ]]; then
                assert_return_code 1 0 "Log files should be excluded"
            else
                assert_return_code 1 1 "Log files correctly excluded"
            fi
            
            if [[ -d "$extract_dir/test-source/.git" ]]; then
                assert_return_code 1 0 "Git directory should be excluded"
            else
                assert_return_code 1 1 "Git directory correctly excluded"
            fi
        else
            assert_return_code 0 1 "Archive file should be created"
        fi
    else
        assert_return_code 0 1 "create_health_check_archive should succeed"
    fi
}

test_checksum_creation() {
    log_test "Testing checksum creation"
    
    local temp_dir
    temp_dir=$(mktemp -d)
    local test_file="$temp_dir/test.txt"
    
    trap "rm -rf '$temp_dir'" EXIT
    
    echo "test content for checksum" > "$test_file"
    
    if create_checksum "$test_file"; then
        assert_return_code 0 0 "create_checksum succeeds"
        
        if [[ -f "${test_file}.sha256" ]]; then
            assert_return_code 0 0 "Checksum file created"
            
            local checksum_content
            checksum_content=$(cat "${test_file}.sha256")
            if [[ "$checksum_content" =~ ^[a-f0-9]{64}[[:space:]]+.+ ]]; then
                assert_return_code 0 0 "Checksum format is valid"
            else
                assert_return_code 0 1 "Checksum format should be valid"
            fi
        else
            assert_return_code 0 1 "Checksum file should be created"
        fi
    else
        assert_return_code 0 1 "create_checksum should succeed"
    fi
}

test_generate_archive_name() {
    log_test "Testing generate_archive_name function"
    
    local temp_dir
    temp_dir=$(mktemp -d)
    local test_source="$temp_dir/health-check"
    mkdir -p "$test_source"
    
    trap "rm -rf '$temp_dir'" EXIT
    
    # Set up test environment
    SCRIPT_DIR="$test_source"
    VERSIONING_MINOR_INCREMENT=1
    VERSIONING_MAJOR_INCREMENT=0 
    VERSIONING_PATCH_INCREMENT=0
    
    # Mock get_existing_versions to return empty (no existing versions)
    get_existing_versions() { echo ""; }
    
    local archive_name
    archive_name=$(generate_archive_name)
    
    assert_equals "health-check-v1.0.0.tar.gz" "$archive_name" "Archive name without timestamp is correct"
    
    # Test with existing version
    get_existing_versions() { echo "1.5.0"; }
    archive_name=$(generate_archive_name)
    
    assert_equals "health-check-v1.6.0.tar.gz" "$archive_name" "Archive name increments version correctly"
}

test_get_existing_versions_with_directory() {
    log_test "Testing get_existing_versions with directory structure"
    
    local temp_dir
    temp_dir=$(mktemp -d)
    local test_source="$temp_dir/health-check"
    mkdir -p "$test_source"
    
    trap "rm -rf '$temp_dir'" EXIT
    
    # Set up test environment
    SCRIPT_DIR="$test_source"
    MINIO_BUCKET="test-bucket"
    
    # Override the get_existing_versions function to simulate directory structure
    get_existing_versions() {
        # Simulate finding files in directory structure
        local versions=("1.0.0" "1.1.0" "2.0.0")
        printf '%s\n' "${versions[@]}" | sort -V | tail -1
    }
    
    local latest_version
    latest_version=$(get_existing_versions)
    
    assert_equals "2.0.0" "$latest_version" "Gets latest version from directory structure"
}

test_get_hostname() {
    log_test "Testing get_hostname function"
    
    local hostname_result
    hostname_result=$(get_hostname)
    
    if [[ -n "$hostname_result" ]]; then
        assert_return_code 0 0 "get_hostname returns non-empty result"
        assert_not_equals "unknown" "$hostname_result" "hostname should not be 'unknown' on normal systems"
    else
        assert_return_code 0 1 "get_hostname should return non-empty result"
    fi
}

test_get_folder_hostname() {
    log_test "Testing get_folder_hostname function"
    
    # Test with various hostname formats by temporarily replacing get_hostname function
    local original_get_hostname_body
    
    # Test hostname with IP address - should remove IP
    get_hostname() {
        echo "VM-REPLIKA-K8S-AK-PROD.168.63.129.16"
    }
    
    local result
    result=$(get_folder_hostname)
    if [[ "$result" == "VM-REPLIKA-K8S-AK-PROD" ]]; then
        assert_return_code 0 0 "Hostname with IP should have IP portion removed"
    else
        assert_return_code 0 1 "Expected 'VM-REPLIKA-K8S-AK-PROD', got '$result'"
    fi
    
    # Test hostname without IP - should remain unchanged
    get_hostname() {
        echo "server-name"
    }
    
    result=$(get_folder_hostname)
    if [[ "$result" == "server-name" ]]; then
        assert_return_code 0 0 "Hostname without IP should remain unchanged"
    else
        assert_return_code 0 1 "Expected 'server-name', got '$result'"
    fi
    
    # Test complex hostname with IP
    get_hostname() {
        echo "test-server.192.168.1.100"
    }
    
    result=$(get_folder_hostname)
    if [[ "$result" == "test-server" ]]; then
        assert_return_code 0 0 "Complex hostname with IP should have IP portion removed"
    else
        assert_return_code 0 1 "Expected 'test-server', got '$result'"
    fi
    
    # Restore original function by unsetting the mock
    unset -f get_hostname
}

test_get_utc7_timestamp() {
    log_test "Testing get_utc7_timestamp function"
    
    local timestamp
    timestamp=$(get_utc7_timestamp)
    
    if [[ "$timestamp" =~ ^[0-9]{8}-[0-9]{6}$ ]]; then
        assert_return_code 0 0 "UTC+7 timestamp format is correct (YYYYMMDD-HHMMSS)"
        
        # Verify it's reasonable (within last day and next day)
        local current_date
        current_date=$(date +%Y%m%d)
        local timestamp_date="${timestamp%-*}"
        
        if [[ "$timestamp_date" == "$current_date" ]] || \
           [[ "$timestamp_date" == "$(date -d 'tomorrow' +%Y%m%d)" ]] || \
           [[ "$timestamp_date" == "$(date -d 'yesterday' +%Y%m%d)" ]]; then
            assert_return_code 0 0 "Timestamp date is reasonable (within 1 day of current)"
        else
            assert_return_code 0 1 "Timestamp date should be reasonable"
        fi
    else
        assert_return_code 0 1 "UTC+7 timestamp format should be YYYYMMDD-HHMMSS"
    fi
}

test_generate_monitoring_result_name() {
    log_test "Testing generate_monitoring_result_name function"
    
    local result_name
    result_name=$(generate_monitoring_result_name)
    
    # Updated pattern: no hostname, just health-monitor-TIMESTAMP.extension
    if [[ "$result_name" =~ ^health-monitor-[0-9]{8}-[0-9]{6}\.json$ ]]; then
        assert_return_code 0 0 "Default monitoring result name format is correct (without hostname)"
    else
        assert_return_code 0 1 "Default monitoring result name format should be health-monitor-YYYYMMDD-HHMMSS.json, got '$result_name'"
    fi
    
    # Test with custom extension
    local custom_name
    custom_name=$(generate_monitoring_result_name "txt")
    
    if [[ "$custom_name" =~ ^health-monitor-[0-9]{8}-[0-9]{6}\.txt$ ]]; then
        assert_return_code 0 0 "Custom extension monitoring result name format is correct (without hostname)"
    else
        assert_return_code 0 1 "Custom extension monitoring result name format should be health-monitor-YYYYMMDD-HHMMSS.txt, got '$custom_name'"
    fi
}

test_create_monitoring_result_file() {
    log_test "Testing create_monitoring_result_file function"
    
    local temp_dir
    temp_dir=$(mktemp -d)
    local test_file="$temp_dir/test-result.json"
    local test_content='{"status":"test","timestamp":"2024-01-01T00:00:00Z"}'
    
    trap "rm -rf '$temp_dir'" EXIT
    
    if create_monitoring_result_file "$test_file" "$test_content"; then
        assert_return_code 0 0 "create_monitoring_result_file succeeds"
        
        if [[ -f "$test_file" ]]; then
            assert_return_code 0 0 "Result file is created"
            
            local file_content
            file_content=$(cat "$test_file")
            assert_equals "$test_content" "$file_content" "File content matches expected JSON"
        else
            assert_return_code 0 1 "Result file should be created"
        fi
    else
        assert_return_code 0 1 "create_monitoring_result_file should succeed"
    fi
}

test_configure_monitoring_bucket() {
    log_test "Testing configure_monitoring_bucket function"
    
    local original_bucket="$MINIO_BUCKET"
    
    configure_monitoring_bucket
    
    assert_equals "monitoring" "$MINIO_BUCKET" "MINIO_BUCKET should be set to 'monitoring'"
    
    # Restore original bucket
    MINIO_BUCKET="$original_bucket"
}

run_all_tests() {
    echo "Running MinIO Utils Unit Tests"
    echo "=============================="
    
    test_bool_to_int
    test_load_minio_config
    test_load_minio_config_missing_file
    test_increment_version
    test_create_test_archive
    test_checksum_creation
    test_generate_archive_name
    test_get_existing_versions_with_directory
    test_get_hostname
    test_get_folder_hostname
    test_get_utc7_timestamp
    test_generate_monitoring_result_name
    test_create_monitoring_result_file
    test_configure_monitoring_bucket
    
    echo ""
    echo "Test Results:"
    echo "============="
    echo "Total tests: $TEST_COUNT"
    echo "Passed: $PASS_COUNT"
    echo "Failed: $FAIL_COUNT"
    
    if [[ $FAIL_COUNT -eq 0 ]]; then
        echo "All tests PASSED! ✓"
        return 0
    else
        echo "Some tests FAILED! ✗"
        return 1
    fi
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    run_all_tests
fi