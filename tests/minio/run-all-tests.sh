#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

TOTAL_TESTS=0
TOTAL_PASSED=0
TOTAL_FAILED=0

run_test_suite() {
    local test_script="$1"
    local test_name="$2"
    
    echo ""
    echo "Running $test_name..."
    echo "$(printf '=%.0s' {1..50})"
    
    if [[ ! -x "$test_script" ]]; then
        echo "ERROR: Test script not executable: $test_script"
        return 1
    fi
    
    local output
    local exit_code
    
    if output=$("$test_script" 2>&1); then
        exit_code=0
    else
        exit_code=$?
    fi
    
    echo "$output"
    
    local tests_run
    local tests_passed
    local tests_failed
    
    tests_run=$(echo "$output" | grep "Total tests:" | grep -o '[0-9]\+' || echo "0")
    tests_passed=$(echo "$output" | grep "Passed:" | grep -o '[0-9]\+' || echo "0")
    tests_failed=$(echo "$output" | grep "Failed:" | grep -o '[0-9]\+' || echo "0")
    
    TOTAL_TESTS=$((TOTAL_TESTS + tests_run))
    TOTAL_PASSED=$((TOTAL_PASSED + tests_passed))
    TOTAL_FAILED=$((TOTAL_FAILED + tests_failed))
    
    if [[ $exit_code -eq 0 ]]; then
        echo "✓ $test_name completed successfully"
    else
        echo "✗ $test_name failed"
    fi
    
    return $exit_code
}

main() {
    echo "MinIO Upload System - Complete Test Suite"
    echo "=========================================="
    echo "Running all MinIO upload system tests..."
    
    local overall_success=0
    
    if ! run_test_suite "$SCRIPT_DIR/test-minio-utils.sh" "MinIO Utilities Unit Tests"; then
        overall_success=1
    fi
    
    if ! run_test_suite "$SCRIPT_DIR/test-upload.sh" "Upload Integration Tests"; then
        overall_success=1
    fi
    
    if ! run_test_suite "$SCRIPT_DIR/test-health-monitoring-upload.sh" "Health Monitoring Upload Integration Tests"; then
        overall_success=1
    fi
    
    echo ""
    echo "Overall Test Results:"
    echo "===================="
    echo "Total test suites: 3"
    echo "Total tests run: $TOTAL_TESTS"
    echo "Total passed: $TOTAL_PASSED"
    echo "Total failed: $TOTAL_FAILED"
    
    if [[ $overall_success -eq 0 && $TOTAL_FAILED -eq 0 ]]; then
        echo ""
        echo "🎉 ALL TESTS PASSED! The MinIO upload system is ready for use."
        return 0
    else
        echo ""
        echo "❌ SOME TESTS FAILED! Please review the failures above."
        return 1
    fi
}

main "$@"