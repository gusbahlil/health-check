#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$(dirname "$SCRIPT_DIR")")"
SHARED_DIR="$PROJECT_ROOT/shared"

source "$SHARED_DIR/utils.sh"

TEST_COUNT=0
PASS_COUNT=0
FAIL_COUNT=0

log_test() {
    echo "TEST: $*"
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

assert_file_exists() {
    local file_path="$1"
    local message="$2"
    
    TEST_COUNT=$((TEST_COUNT + 1))
    
    if [[ -f "$file_path" ]]; then
        echo "✓ PASS: $message"
        PASS_COUNT=$((PASS_COUNT + 1))
    else
        echo "✗ FAIL: $message"
        echo "  File not found: $file_path"
        FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
}

assert_contains() {
    local text="$1"
    local substring="$2"
    local message="$3"
    
    TEST_COUNT=$((TEST_COUNT + 1))
    
    if [[ "$text" == *"$substring"* ]]; then
        echo "✓ PASS: $message"
        PASS_COUNT=$((PASS_COUNT + 1))
    else
        echo "✗ FAIL: $message"
        echo "  Text does not contain: $substring"
        echo "  Actual text: $text"
        FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
}

setup_test_environment() {
    local test_dir="$1"
    
    mkdir -p "$test_dir/config"
    mkdir -p "$test_dir/shared"
    mkdir -p "$test_dir/install"
    
    cp "$PROJECT_ROOT/shared/utils.sh" "$test_dir/shared/"
    cp "$PROJECT_ROOT/shared/minio-utils.sh" "$test_dir/shared/"
    cp "$PROJECT_ROOT/install/minio-deps.sh" "$test_dir/install/"
    cp "$PROJECT_ROOT/upload-to-minio.sh" "$test_dir/"
    
    echo "test file content" > "$test_dir/test-file.txt"
    echo "log content" > "$test_dir/test.log"
    mkdir -p "$test_dir/.git"
    echo "git config" > "$test_dir/.git/config"
    
    cat > "$test_dir/config/minio.ini" << 'EOF'
[minio]
url=https://mock-minio.example.com
access_key=mock_access_key
secret_key=mock_secret_key
bucket=mock-bucket
region=us-east-1

[versioning]
major_increment=false
minor_increment=true
patch_increment=false

[archive]
compression_level=6
exclude_patterns=*.log,.git
include_checksums=true
EOF
}

test_upload_script_help() {
    log_test "Testing upload script help functionality"
    
    local temp_dir
    temp_dir=$(mktemp -d)
    trap "rm -rf '$temp_dir'" EXIT
    
    setup_test_environment "$temp_dir"
    
    cd "$temp_dir"
    
    local help_output
    help_output=$(./upload-to-minio.sh --help 2>&1)
    local help_exit_code=$?
    
    assert_return_code 0 $help_exit_code "Help command exits successfully"
    assert_contains "$help_output" "MinIO S3 Upload System" "Help output contains title"
    assert_contains "$help_output" "Usage:" "Help output contains usage"
    assert_contains "$help_output" "--verbose" "Help output contains verbose option"
    assert_contains "$help_output" "--debug" "Help output contains debug option"
}

test_upload_script_version() {
    log_test "Testing upload script version functionality"
    
    local temp_dir
    temp_dir=$(mktemp -d)
    trap "rm -rf '$temp_dir'" EXIT
    
    setup_test_environment "$temp_dir"
    
    cd "$temp_dir"
    
    local version_output
    version_output=$(./upload-to-minio.sh --version 2>&1)
    local version_exit_code=$?
    
    assert_return_code 0 $version_exit_code "Version command exits successfully"
    assert_contains "$version_output" "MinIO Upload System" "Version output contains system name"
    assert_contains "$version_output" "1.0.0" "Version output contains version number"
}

test_config_validation() {
    log_test "Testing configuration validation"
    
    local temp_dir
    temp_dir=$(mktemp -d)
    trap "rm -rf '$temp_dir'" EXIT
    
    setup_test_environment "$temp_dir"
    
    cd "$temp_dir"
    
    local check_output
    check_output=$(./upload-to-minio.sh --check 2>&1)
    local check_exit_code=$?
    
    if [[ $check_exit_code -eq 1 ]]; then
        assert_return_code 1 $check_exit_code "Config check fails without AWS CLI"
        assert_contains "$check_output" "Missing dependencies" "Error mentions missing dependencies"
    else
        assert_return_code 0 $check_exit_code "Config check succeeds with dependencies"
    fi
}

test_dependency_check_verbose() {
    log_test "Testing dependency check with verbose output"
    
    local temp_dir
    temp_dir=$(mktemp -d)
    trap "rm -rf '$temp_dir'" EXIT
    
    setup_test_environment "$temp_dir"
    
    cd "$temp_dir"
    
    local deps_output
    deps_output=$(./install/minio-deps.sh --check --verbose 2>&1)
    local deps_exit_code=$?
    
    if [[ $deps_exit_code -eq 1 ]]; then
        assert_contains "$deps_output" "Missing dependencies" "Verbose output shows missing dependencies"
    fi
    
    assert_contains "$deps_output" "Checking MinIO upload dependencies" "Verbose output shows check message"
}

test_invalid_arguments() {
    log_test "Testing invalid argument handling"
    
    local temp_dir
    temp_dir=$(mktemp -d)
    trap "rm -rf '$temp_dir'" EXIT
    
    setup_test_environment "$temp_dir"
    
    cd "$temp_dir"
    
    local invalid_output
    invalid_output=$(./upload-to-minio.sh --invalid-option 2>&1 || true)
    local invalid_exit_code=$?
    
    assert_return_code 1 $invalid_exit_code "Invalid option causes exit code 1"
    assert_contains "$invalid_output" "Unknown option" "Error message mentions unknown option"
    assert_contains "$invalid_output" "Usage:" "Help is shown for invalid options"
}

test_config_file_override() {
    log_test "Testing custom config file option"
    
    local temp_dir
    temp_dir=$(mktemp -d)
    trap "rm -rf '$temp_dir'" EXIT
    
    setup_test_environment "$temp_dir"
    
    cd "$temp_dir"
    
    cat > "$temp_dir/custom-config.ini" << 'EOF'
[minio]
url=https://custom-minio.example.com
access_key=custom_key
secret_key=custom_secret
bucket=custom-bucket
region=custom-region

[versioning]
major_increment=true
minor_increment=false
patch_increment=false

[archive]
compression_level=9
exclude_patterns=*.tmp,.git
include_checksums=false
EOF
    
    local custom_output
    custom_output=$(./upload-to-minio.sh --config custom-config.ini --check 2>&1)
    local custom_exit_code=$?
    
    if [[ $custom_exit_code -eq 1 ]]; then
        assert_return_code 1 $custom_exit_code "Custom config fails without dependencies"
        assert_contains "$custom_output" "custom-config.ini" "Uses custom config file"
    else
        assert_return_code 0 $custom_exit_code "Custom config succeeds with dependencies"
    fi
}

test_dependency_installer_help() {
    log_test "Testing dependency installer help"
    
    local temp_dir
    temp_dir=$(mktemp -d)
    trap "rm -rf '$temp_dir'" EXIT
    
    setup_test_environment "$temp_dir"
    
    cd "$temp_dir"
    
    local installer_help
    installer_help=$(./install/minio-deps.sh --help 2>&1)
    local installer_exit_code=$?
    
    assert_return_code 0 $installer_exit_code "Installer help exits successfully"
    assert_contains "$installer_help" "MinIO Dependencies Installer" "Help contains installer title"
    assert_contains "$installer_help" "AWS CLI v2" "Help mentions AWS CLI dependency"
    assert_contains "$installer_help" "--check" "Help mentions check option"
    assert_contains "$installer_help" "--force" "Help mentions force option"
}

run_all_tests() {
    echo "Running MinIO Upload Integration Tests"
    echo "====================================="
    
    test_upload_script_help
    test_upload_script_version
    test_config_validation
    test_dependency_check_verbose
    test_invalid_arguments
    test_config_file_override
    test_dependency_installer_help
    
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