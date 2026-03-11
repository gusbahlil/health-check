#!/bin/bash

check_k8s_networking_health() {
    log_debug "Starting Kubernetes networking health checks..."
    local status=0
    
    check_service_endpoints || status=1
    check_dns_functionality || status=1
    check_network_connectivity || status=1
    check_ingress_health || status=1
    
    return $status
}

check_service_endpoints() {
    log_debug "Checking service endpoints..."
    local status=0
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        report_issue "CRITICAL" "Networking" "Cannot access kubectl for service checks" "Configure kubectl access" "layer1"
        return 2
    fi
    
    # Get all services and their endpoints
    local services_without_endpoints=0
    local total_services=0
    local problematic_services=()
    
    # Get services in JSON format
    local services_json
    if ! services_json=$($kubectl_cmd get services --all-namespaces -o json 2>/dev/null); then
        report_issue "WARNING" "Networking" "Cannot retrieve service information" "Check API Server connectivity" "layer1"
        return 1
    fi
    
    if command -v jq &>/dev/null; then
        # Count total services (excluding kubernetes service itself for some checks)
        total_services=$(echo "$services_json" | jq -r '.items | length')
        
        # Check each service for endpoints
        local service_names
        service_names=$(echo "$services_json" | jq -r '.items[] | "\(.metadata.namespace)/\(.metadata.name)"')
        
        while IFS= read -r service_name; do
            if [[ -n "$service_name" ]]; then
                check_individual_service_endpoints "$service_name" || {
                    ((services_without_endpoints++))
                    problematic_services+=("$service_name")
                }
            fi
        done <<< "$service_names"
        
        # Report findings
        if [[ $services_without_endpoints -gt 0 ]]; then
            local warning_threshold
            warning_threshold=$(get_k8s_config_int "services.endpoint_unavailable_warning_s" 60)
            
            report_issue "WARNING" "Networking" "$services_without_endpoints/$total_services services have no endpoints" "Check service selectors and pod labels" "layer1"
            
            if [[ "${VERBOSE:-false}" == "true" ]] && [[ ${#problematic_services[@]} -gt 0 ]]; then
                log_verbose "Services without endpoints:"
                for service in "${problematic_services[@]:0:5}"; do
                    log_verbose "  $service"
                done
                if [[ ${#problematic_services[@]} -gt 5 ]]; then
                    log_verbose "  ... and $((${#problematic_services[@]} - 5)) more"
                fi
            fi
            
            status=1
        else
            log_debug "All $total_services services have endpoints"
        fi
    else
        # Fallback without jq
        local endpoints_output
        if endpoints_output=$($kubectl_cmd get endpoints --all-namespaces 2>/dev/null); then
            local empty_endpoints
            empty_endpoints=$(echo "$endpoints_output" | grep "<none>" | wc -l)
            
            if [[ $empty_endpoints -gt 0 ]]; then
                report_issue "WARNING" "Networking" "Found $empty_endpoints services without endpoints" "Check service configurations" "layer1"
                status=1
            fi
        fi
    fi
    
    return $status
}

check_individual_service_endpoints() {
    local service_name="$1"
    local namespace service_name_only
    namespace=$(echo "$service_name" | cut -d/ -f1)
    service_name_only=$(echo "$service_name" | cut -d/ -f2)
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Get endpoint information for this specific service
    local endpoint_info
    if endpoint_info=$($kubectl_cmd get endpoints "$service_name_only" -n "$namespace" -o json 2>/dev/null); then
        if command -v jq &>/dev/null; then
            local has_endpoints
            has_endpoints=$(echo "$endpoint_info" | jq -r '.subsets != null and (.subsets | length) > 0')
            
            if [[ "$has_endpoints" != "true" ]]; then
                log_debug "Service $service_name has no endpoints"
                return 1
            fi
        fi
    else
        log_debug "Cannot get endpoint info for service $service_name"
        return 1
    fi
    
    return 0
}

check_dns_functionality() {
    log_debug "Checking DNS functionality..."
    local status=0
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Check if CoreDNS pods are running
    check_coredns_pods || status=1
    
    # Test DNS resolution functionality
    test_dns_resolution || status=1
    
    return $status
}

check_coredns_pods() {
    log_debug "Checking CoreDNS pod status..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Check for CoreDNS pods
    local coredns_pods
    if coredns_pods=$($kubectl_cmd get pods -n kube-system -l k8s-app=kube-dns -o json 2>/dev/null); then
        if command -v jq &>/dev/null; then
            local total_pods running_pods
            total_pods=$(echo "$coredns_pods" | jq -r '.items | length')
            running_pods=$(echo "$coredns_pods" | jq -r '.items[] | select(.status.phase == "Running") | .metadata.name' | wc -l)
            
            if [[ $total_pods -eq 0 ]]; then
                report_issue "CRITICAL" "Networking" "No CoreDNS pods found" "Check DNS deployment configuration" "layer1"
                return 2
            elif [[ $running_pods -lt $total_pods ]]; then
                report_issue "WARNING" "Networking" "Only $running_pods/$total_pods CoreDNS pods are running" "Check DNS pod health" "layer1"
                return 1
            else
                log_debug "All $total_pods CoreDNS pods are running"
            fi
        fi
    else
        # Check for other DNS implementations (e.g., kube-dns)
        local dns_pods
        if dns_pods=$($kubectl_cmd get pods -n kube-system -l k8s-app=kube-dns 2>/dev/null | grep -v NAME | wc -l); then
            if [[ $dns_pods -eq 0 ]]; then
                report_issue "WARNING" "Networking" "No DNS pods found in kube-system" "Check DNS service deployment" "layer1"
                return 1
            fi
        fi
    fi
    
    return 0
}

test_dns_resolution() {
    log_debug "Testing DNS resolution functionality..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Create a test pod to check DNS resolution
    local test_pod_name="dns-test-$(date +%s)"
    local test_namespace="default"
    
    # Check if we can resolve kubernetes service
    local dns_test_yaml
    dns_test_yaml=$(cat << EOF
apiVersion: v1
kind: Pod
metadata:
  name: $test_pod_name
  namespace: $test_namespace
spec:
  restartPolicy: Never
  containers:
  - name: dns-test
    image: busybox:1.35
    command: ["nslookup", "kubernetes.default.svc.cluster.local"]
  activeDeadlineSeconds: 30
EOF
)
    
    # Create and run the test pod
    if echo "$dns_test_yaml" | $kubectl_cmd apply -f - &>/dev/null; then
        log_debug "Created DNS test pod: $test_pod_name"
        
        # Wait for pod completion (up to 30 seconds)
        local timeout=30
        local elapsed=0
        
        while [[ $elapsed -lt $timeout ]]; do
            local pod_status
            pod_status=$($kubectl_cmd get pod "$test_pod_name" -n "$test_namespace" -o jsonpath='{.status.phase}' 2>/dev/null)
            
            if [[ "$pod_status" == "Succeeded" ]]; then
                log_debug "DNS test completed successfully"
                break
            elif [[ "$pod_status" == "Failed" ]]; then
                report_issue "WARNING" "Networking" "DNS resolution test failed" "Check CoreDNS configuration and network policies" "layer1"
                break
            fi
            
            sleep 2
            ((elapsed += 2))
        done
        
        # Clean up test pod
        $kubectl_cmd delete pod "$test_pod_name" -n "$test_namespace" &>/dev/null
        
        if [[ $elapsed -ge $timeout ]]; then
            report_issue "WARNING" "Networking" "DNS resolution test timed out" "Check DNS service responsiveness" "layer1"
            return 1
        fi
    else
        log_debug "Could not create DNS test pod, skipping DNS resolution test"
    fi
    
    return 0
}

check_network_connectivity() {
    log_debug "Checking network connectivity..."
    local status=0
    
    check_pod_to_pod_connectivity || status=1
    check_service_connectivity || status=1
    
    return $status
}

check_pod_to_pod_connectivity() {
    log_debug "Checking pod-to-pod connectivity..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Get some running pods to test connectivity
    local running_pods
    if running_pods=$($kubectl_cmd get pods --all-namespaces --field-selector=status.phase=Running -o json 2>/dev/null); then
        if command -v jq &>/dev/null; then
            local pod_count
            pod_count=$(echo "$running_pods" | jq -r '.items | length')
            
            if [[ $pod_count -lt 2 ]]; then
                log_debug "Not enough running pods to test connectivity"
                return 0
            fi
            
            # Test basic network functionality by checking if pods can reach the API server
            local sample_pods
            sample_pods=$(echo "$running_pods" | jq -r '.items[0:2][] | "\(.metadata.namespace)/\(.metadata.name)"')
            
            local connectivity_issues=0
            while IFS= read -r pod_name; do
                if [[ -n "$pod_name" ]]; then
                    if ! test_pod_api_connectivity "$pod_name"; then
                        ((connectivity_issues++))
                    fi
                fi
            done <<< "$sample_pods"
            
            if [[ $connectivity_issues -gt 0 ]]; then
                report_issue "WARNING" "Networking" "$connectivity_issues pods have connectivity issues" "Check network policies and pod networking" "layer1"
                return 1
            fi
        fi
    fi
    
    return 0
}

test_pod_api_connectivity() {
    local pod_name="$1"
    local namespace pod_name_only
    namespace=$(echo "$pod_name" | cut -d/ -f1)
    pod_name_only=$(echo "$pod_name" | cut -d/ -f2)
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Test if the pod can reach the kubernetes API service
    local result
    if result=$($kubectl_cmd exec "$pod_name_only" -n "$namespace" -- nslookup kubernetes.default.svc.cluster.local 2>/dev/null); then
        log_debug "Pod $pod_name can resolve DNS"
        return 0
    else
        log_debug "Pod $pod_name has DNS resolution issues"
        return 1
    fi
}

check_service_connectivity() {
    log_debug "Checking service connectivity..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Test connectivity to the kubernetes service itself
    local kubernetes_service
    if kubernetes_service=$($kubectl_cmd get service kubernetes -o json 2>/dev/null); then
        if command -v jq &>/dev/null; then
            local cluster_ip
            cluster_ip=$(echo "$kubernetes_service" | jq -r '.spec.clusterIP')
            
            if [[ "$cluster_ip" != "null" && -n "$cluster_ip" ]]; then
                log_debug "Kubernetes service cluster IP: $cluster_ip"
                
                # Test if we can reach the service from the host
                if timeout 5 bash -c "echo >/dev/tcp/$cluster_ip/443" 2>/dev/null; then
                    log_debug "Can reach kubernetes service from host"
                else
                    log_debug "Cannot reach kubernetes service from host (this may be normal)"
                fi
            fi
        fi
    fi
    
    return 0
}

check_ingress_health() {
    log_debug "Checking Ingress health..."
    local status=0
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Check if there are any Ingress resources
    local ingress_resources
    if ingress_resources=$($kubectl_cmd get ingress --all-namespaces -o json 2>/dev/null); then
        if command -v jq &>/dev/null; then
            local ingress_count
            ingress_count=$(echo "$ingress_resources" | jq -r '.items | length')
            
            if [[ $ingress_count -gt 0 ]]; then
                log_debug "Found $ingress_count Ingress resources"
                check_ingress_controllers || status=1
                check_ingress_rules "$ingress_resources" || status=1
            else
                log_debug "No Ingress resources found"
            fi
        fi
    else
        log_debug "Cannot retrieve Ingress resources"
    fi
    
    return $status
}

check_ingress_controllers() {
    log_debug "Checking Ingress controllers..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Look for common ingress controller deployments
    local ingress_controllers=("nginx-ingress-controller" "traefik" "ingress-nginx-controller")
    local found_controllers=0
    
    for controller in "${ingress_controllers[@]}"; do
        if $kubectl_cmd get deployment "$controller" --all-namespaces &>/dev/null; then
            ((found_controllers++))
            log_debug "Found ingress controller: $controller"
            
            # Check if the controller is ready
            local ready_replicas
            ready_replicas=$($kubectl_cmd get deployment "$controller" --all-namespaces -o jsonpath='{.status.readyReplicas}' 2>/dev/null)
            
            if [[ "$ready_replicas" != "0" && -n "$ready_replicas" ]]; then
                log_debug "Ingress controller $controller has $ready_replicas ready replicas"
            else
                report_issue "WARNING" "Networking" "Ingress controller $controller has no ready replicas" "Check ingress controller health" "layer1"
                return 1
            fi
        fi
    done
    
    if [[ $found_controllers -eq 0 ]]; then
        log_debug "No common ingress controllers found"
    fi
    
    return 0
}

check_ingress_rules() {
    local ingress_resources="$1"
    log_debug "Checking Ingress rules..."
    
    if ! command -v jq &>/dev/null; then
        return 0
    fi
    
    # Check each ingress for potential issues
    local ingress_names
    ingress_names=$(echo "$ingress_resources" | jq -r '.items[] | "\(.metadata.namespace)/\(.metadata.name)"')
    
    local ingress_issues=0
    
    while IFS= read -r ingress_name; do
        if [[ -n "$ingress_name" ]]; then
            local namespace ingress_name_only
            namespace=$(echo "$ingress_name" | cut -d/ -f1)
            ingress_name_only=$(echo "$ingress_name" | cut -d/ -f2)
            
            # Check if ingress has backend services
            local has_backends
            has_backends=$(echo "$ingress_resources" | jq -r --arg ns "$namespace" --arg name "$ingress_name_only" \
                '.items[] | select(.metadata.namespace == $ns and .metadata.name == $name) | .spec.rules[]?.http.paths[]?.backend != null')
            
            if [[ "$has_backends" != "true" ]]; then
                ((ingress_issues++))
                log_debug "Ingress $ingress_name may have missing backends"
            fi
        fi
    done <<< "$ingress_names"
    
    if [[ $ingress_issues -gt 0 ]]; then
        report_issue "WARNING" "Networking" "Found $ingress_issues Ingress resources with potential backend issues" "Check Ingress service configurations" "layer1"
        return 1
    fi
    
    return 0
}

# Network policy validation function
check_network_policies() {
    log_debug "Checking network policies..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    local policy_validation
    policy_validation=$(get_k8s_config_bool "networking.network_policy_validation" true)
    
    if [[ "$policy_validation" != "true" ]]; then
        log_debug "Network policy validation disabled"
        return 0
    fi
    
    # Get network policies
    local network_policies
    if network_policies=$($kubectl_cmd get networkpolicies --all-namespaces -o json 2>/dev/null); then
        if command -v jq &>/dev/null; then
            local policy_count
            policy_count=$(echo "$network_policies" | jq -r '.items | length')
            
            if [[ $policy_count -gt 0 ]]; then
                log_debug "Found $policy_count network policies"
                
                # Basic validation - check if policies have valid selectors
                local invalid_policies
                invalid_policies=$(echo "$network_policies" | jq -r '.items[] | select(.spec.podSelector == null) | "\(.metadata.namespace)/\(.metadata.name)"' | wc -l)
                
                if [[ $invalid_policies -gt 0 ]]; then
                    report_issue "WARNING" "Networking" "Found $invalid_policies network policies with invalid selectors" "Review network policy configurations" "layer1"
                    return 1
                fi
            else
                log_debug "No network policies found"
            fi
        fi
    fi
    
    return 0
}

# Service mesh health check (if applicable)
check_service_mesh() {
    log_debug "Checking for service mesh components..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Check for common service mesh components
    local mesh_namespaces=("istio-system" "linkerd" "consul-connect")
    local found_mesh=false
    
    for namespace in "${mesh_namespaces[@]}"; do
        if $kubectl_cmd get namespace "$namespace" &>/dev/null; then
            found_mesh=true
            log_debug "Found service mesh namespace: $namespace"
            
            # Check mesh component health
            local mesh_pods
            mesh_pods=$($kubectl_cmd get pods -n "$namespace" --field-selector=status.phase=Running --no-headers 2>/dev/null | wc -l)
            local total_pods
            total_pods=$($kubectl_cmd get pods -n "$namespace" --no-headers 2>/dev/null | wc -l)
            
            if [[ $total_pods -gt 0 ]] && [[ $mesh_pods -lt $total_pods ]]; then
                report_issue "WARNING" "Networking" "Service mesh in $namespace has $mesh_pods/$total_pods pods running" "Check service mesh component health" "layer1"
                return 1
            fi
        fi
    done
    
    if [[ "$found_mesh" != "true" ]]; then
        log_debug "No service mesh components detected"
    fi
    
    return 0
}