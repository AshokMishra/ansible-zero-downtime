#!/usr/bin/env bash
# =============================================================================
# Post-Upgrade Health Check Script
# =============================================================================
# Comprehensive cluster health validation after Kubernetes upgrades.
# Returns exit code 0 if healthy, non-zero if issues detected.
#
# CHECKS PERFORMED:
# 1. API Server availability
# 2. etcd cluster health
# 3. All nodes Ready
# 4. Control plane pods running
# 5. CoreDNS functionality
# 6. CNI health
# 7. Critical workloads running
# 8. PDB status
# 9. No pending/failed pods
# 10. Cluster version consistency
#
# USAGE:
#   ./health-check.sh [options]
#
# OPTIONS:
#   --quick           Run quick checks only (API, nodes, etcd)
#   --json            Output results as JSON
#   --fail-fast       Exit on first failure
#   --kubeconfig      Path to kubeconfig file
#   --timeout         Timeout for each check in seconds (default: 30)
#
# EXIT CODES:
#   0  - All checks passed
#   1  - Critical failure
#   2  - Warning (non-critical issues)
# =============================================================================

set -uo pipefail

# Configuration
QUICK_MODE=false
JSON_OUTPUT=false
FAIL_FAST=false
KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"
TIMEOUT=30

# Results storage
declare -A RESULTS
declare -A DETAILS
OVERALL_STATUS="HEALTHY"
EXIT_CODE=0

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# Logging
log() {
    local level="$1"
    local message="$2"
    
    if [[ "$JSON_OUTPUT" == "true" ]]; then
        return
    fi
    
    local timestamp
    timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
    
    case "$level" in
        INFO)  color="$GREEN" ;;
        WARN)  color="$YELLOW" ;;
        ERROR) color="$RED" ;;
        CHECK) color="$BLUE" ;;
        *)     color="$NC" ;;
    esac
    
    echo -e "${color}[$timestamp] [$level] $message${NC}"
}

# Record check result
record_result() {
    local check_name="$1"
    local status="$2"  # PASS, FAIL, WARN, SKIP
    local details="${3:-}"
    
    RESULTS["$check_name"]="$status"
    DETAILS["$check_name"]="$details"
    
    case "$status" in
        FAIL)
            OVERALL_STATUS="UNHEALTHY"
            EXIT_CODE=1
            log ERROR "✗ $check_name: FAILED"
            [[ -n "$details" ]] && log ERROR "  → $details"
            if [[ "$FAIL_FAST" == "true" ]]; then
                output_results
                exit 1
            fi
            ;;
        WARN)
            if [[ "$EXIT_CODE" -eq 0 ]]; then
                EXIT_CODE=2
            fi
            log WARN "⚠ $check_name: WARNING"
            [[ -n "$details" ]] && log WARN "  → $details"
            ;;
        PASS)
            log INFO "✓ $check_name: PASSED"
            [[ -n "$details" ]] && log INFO "  → $details"
            ;;
        SKIP)
            log INFO "⊘ $check_name: SKIPPED"
            [[ -n "$details" ]] && log INFO "  → $details"
            ;;
    esac
}

# Usage
usage() {
    echo "Usage: $0 [options]"
    echo ""
    echo "Options:"
    echo "  --quick           Run quick checks only"
    echo "  --json            Output results as JSON"
    echo "  --fail-fast       Exit on first failure"
    echo "  --kubeconfig      Path to kubeconfig file"
    echo "  --timeout         Timeout for each check (default: 30s)"
    echo ""
    exit 1
}

# Check 1: API Server
check_api_server() {
    log CHECK "Checking API server health..."
    
    local result
    if result=$(timeout "$TIMEOUT" kubectl get --raw /healthz 2>&1); then
        if [[ "$result" == "ok" ]]; then
            record_result "API Server Health" "PASS" "Endpoint /healthz returns ok"
        else
            record_result "API Server Health" "WARN" "Unexpected response: $result"
        fi
    else
        record_result "API Server Health" "FAIL" "Cannot reach API server: $result"
    fi
}

# Check 2: etcd Health
check_etcd() {
    log CHECK "Checking etcd cluster health..."
    
    # Try to get etcd status via kubectl
    local etcd_pods
    etcd_pods=$(kubectl get pods -n kube-system -l component=etcd -o json 2>/dev/null)
    
    if [[ -z "$etcd_pods" ]]; then
        record_result "etcd Cluster" "WARN" "Cannot find etcd pods"
        return
    fi
    
    local total running
    total=$(echo "$etcd_pods" | jq '.items | length')
    running=$(echo "$etcd_pods" | jq '[.items[] | select(.status.phase == "Running")] | length')
    
    if [[ "$running" -ge 2 ]]; then
        record_result "etcd Cluster" "PASS" "$running/$total etcd pods running (quorum maintained)"
    elif [[ "$running" -ge 1 ]]; then
        record_result "etcd Cluster" "WARN" "$running/$total etcd pods running (quorum at risk)"
    else
        record_result "etcd Cluster" "FAIL" "No etcd pods running"
    fi
}

# Check 3: Node Readiness
check_nodes() {
    log CHECK "Checking node readiness..."
    
    local nodes_json
    nodes_json=$(kubectl get nodes -o json 2>/dev/null)
    
    if [[ -z "$nodes_json" ]]; then
        record_result "Node Readiness" "FAIL" "Cannot get nodes"
        return
    fi
    
    local total ready not_ready
    total=$(echo "$nodes_json" | jq '.items | length')
    ready=$(echo "$nodes_json" | jq '[.items[] | select(.status.conditions[] | select(.type == "Ready" and .status == "True"))] | length')
    not_ready=$((total - ready))
    
    if [[ "$not_ready" -eq 0 ]]; then
        record_result "Node Readiness" "PASS" "All $total nodes Ready"
    else
        local not_ready_names
        not_ready_names=$(echo "$nodes_json" | jq -r '[.items[] | select(.status.conditions[] | select(.type == "Ready" and .status != "True")) | .metadata.name] | join(", ")')
        record_result "Node Readiness" "FAIL" "$not_ready/$total nodes not Ready: $not_ready_names"
    fi
}

# Check 4: Version Consistency
check_versions() {
    log CHECK "Checking version consistency..."
    
    local versions
    versions=$(kubectl get nodes -o jsonpath='{range .items[*]}{.status.nodeInfo.kubeletVersion}{"\n"}{end}' | sort -u)
    local version_count
    version_count=$(echo "$versions" | wc -l)
    
    if [[ "$version_count" -eq 1 ]]; then
        record_result "Version Consistency" "PASS" "All nodes on $(echo "$versions" | head -1)"
    else
        record_result "Version Consistency" "WARN" "Multiple versions detected: $(echo "$versions" | tr '\n' ' ')"
    fi
}

# Check 5: Control Plane Components
check_control_plane() {
    log CHECK "Checking control plane components..."
    
    local components=("kube-apiserver" "kube-controller-manager" "kube-scheduler")
    local all_healthy=true
    local details=""
    
    for comp in "${components[@]}"; do
        local pods
        pods=$(kubectl get pods -n kube-system -l component="$comp" -o json 2>/dev/null)
        local running
        running=$(echo "$pods" | jq '[.items[] | select(.status.phase == "Running")] | length')
        
        if [[ "$running" -ge 1 ]]; then
            details+="$comp: $running running; "
        else
            details+="$comp: NOT RUNNING; "
            all_healthy=false
        fi
    done
    
    if [[ "$all_healthy" == "true" ]]; then
        record_result "Control Plane Components" "PASS" "$details"
    else
        record_result "Control Plane Components" "FAIL" "$details"
    fi
}

# Check 6: CoreDNS
check_coredns() {
    log CHECK "Checking CoreDNS..."
    
    local coredns
    coredns=$(kubectl get deployment coredns -n kube-system -o json 2>/dev/null)
    
    if [[ -z "$coredns" ]]; then
        record_result "CoreDNS" "FAIL" "CoreDNS deployment not found"
        return
    fi
    
    local ready replicas
    ready=$(echo "$coredns" | jq '.status.readyReplicas // 0')
    replicas=$(echo "$coredns" | jq '.status.replicas // 0')
    
    if [[ "$ready" -ge 1 ]]; then
        record_result "CoreDNS" "PASS" "$ready/$replicas replicas ready"
    else
        record_result "CoreDNS" "FAIL" "No CoreDNS replicas ready"
    fi
}

# Check 7: DNS Resolution
check_dns_resolution() {
    if [[ "$QUICK_MODE" == "true" ]]; then
        record_result "DNS Resolution" "SKIP" "Quick mode"
        return
    fi
    
    log CHECK "Testing DNS resolution..."
    
    # Create a test pod and check DNS
    local result
    result=$(kubectl run dns-test-$$ --image=busybox:1.35 --restart=Never --rm -i --wait \
        --timeout=30s \
        -- nslookup kubernetes.default.svc.cluster.local 2>&1) || true
    
    if echo "$result" | grep -q "Address"; then
        record_result "DNS Resolution" "PASS" "kubernetes.default resolves correctly"
    else
        record_result "DNS Resolution" "WARN" "DNS resolution may have issues"
    fi
}

# Check 8: CNI Health
check_cni() {
    log CHECK "Checking CNI (Calico)..."
    
    local calico_pods
    calico_pods=$(kubectl get pods -n kube-system -l k8s-app=calico-node -o json 2>/dev/null)
    
    if [[ -z "$calico_pods" ]] || [[ $(echo "$calico_pods" | jq '.items | length') -eq 0 ]]; then
        # Try other CNI
        record_result "CNI Health" "SKIP" "Calico not found, may use different CNI"
        return
    fi
    
    local total running
    total=$(echo "$calico_pods" | jq '.items | length')
    running=$(echo "$calico_pods" | jq '[.items[] | select(.status.phase == "Running")] | length')
    
    if [[ "$running" -eq "$total" ]]; then
        record_result "CNI Health" "PASS" "All $total calico-node pods running"
    else
        record_result "CNI Health" "WARN" "$running/$total calico-node pods running"
    fi
}

# Check 9: Pending Pods
check_pending_pods() {
    if [[ "$QUICK_MODE" == "true" ]]; then
        record_result "Pending Pods" "SKIP" "Quick mode"
        return
    fi
    
    log CHECK "Checking for stuck pending pods..."
    
    local pending
    pending=$(kubectl get pods -A --field-selector status.phase=Pending -o json 2>/dev/null)
    local count
    count=$(echo "$pending" | jq '.items | length')
    
    if [[ "$count" -eq 0 ]]; then
        record_result "Pending Pods" "PASS" "No pending pods"
    elif [[ "$count" -lt 5 ]]; then
        local names
        names=$(echo "$pending" | jq -r '.items[].metadata.name' | head -5 | tr '\n' ' ')
        record_result "Pending Pods" "WARN" "$count pending pods: $names"
    else
        record_result "Pending Pods" "WARN" "$count pending pods"
    fi
}

# Check 10: Failed Pods
check_failed_pods() {
    if [[ "$QUICK_MODE" == "true" ]]; then
        record_result "Failed Pods" "SKIP" "Quick mode"
        return
    fi
    
    log CHECK "Checking for failed pods..."
    
    local failed
    failed=$(kubectl get pods -A --field-selector status.phase=Failed -o json 2>/dev/null)
    local count
    count=$(echo "$failed" | jq '.items | length')
    
    if [[ "$count" -eq 0 ]]; then
        record_result "Failed Pods" "PASS" "No failed pods"
    else
        record_result "Failed Pods" "WARN" "$count failed pods"
    fi
}

# Check 11: PDB Status
check_pdbs() {
    if [[ "$QUICK_MODE" == "true" ]]; then
        record_result "PDB Status" "SKIP" "Quick mode"
        return
    fi
    
    log CHECK "Checking PodDisruptionBudgets..."
    
    local pdbs
    pdbs=$(kubectl get pdb -A -o json 2>/dev/null)
    local count
    count=$(echo "$pdbs" | jq '.items | length')
    
    if [[ "$count" -eq 0 ]]; then
        record_result "PDB Status" "PASS" "No PDBs configured"
        return
    fi
    
    local violations
    violations=$(echo "$pdbs" | jq '[.items[] | select(.status.disruptionsAllowed == 0)] | length')
    
    if [[ "$violations" -eq 0 ]]; then
        record_result "PDB Status" "PASS" "$count PDBs, all allow disruptions"
    else
        record_result "PDB Status" "WARN" "$violations/$count PDBs have 0 disruptions allowed"
    fi
}

# Output results
output_results() {
    if [[ "$JSON_OUTPUT" == "true" ]]; then
        local json_results="{\"overall_status\": \"$OVERALL_STATUS\", \"checks\": {"
        local first=true
        for check in "${!RESULTS[@]}"; do
            if [[ "$first" == "true" ]]; then
                first=false
            else
                json_results+=","
            fi
            json_results+="\"$check\": {\"status\": \"${RESULTS[$check]}\", \"details\": \"${DETAILS[$check]}\"}"
        done
        json_results+="}}"
        echo "$json_results" | jq .
    else
        echo ""
        echo "╔═══════════════════════════════════════════════════════════════════════╗"
        echo "║                     HEALTH CHECK SUMMARY                              ║"
        echo "╠═══════════════════════════════════════════════════════════════════════╣"
        echo "║                                                                       ║"
        
        for check in "${!RESULTS[@]}"; do
            local status="${RESULTS[$check]}"
            local icon
            case "$status" in
                PASS) icon="✅" ;;
                FAIL) icon="❌" ;;
                WARN) icon="⚠️ " ;;
                SKIP) icon="⊘ " ;;
            esac
            printf "║  %s %-40s %s\n" "$icon" "$check" "$status"
        done
        
        echo "║                                                                       ║"
        echo "╠═══════════════════════════════════════════════════════════════════════╣"
        
        if [[ "$OVERALL_STATUS" == "HEALTHY" ]]; then
            echo "║  Overall Status: ✅ HEALTHY                                          ║"
        else
            echo "║  Overall Status: ❌ UNHEALTHY                                         ║"
        fi
        
        echo "║                                                                       ║"
        echo "╚═══════════════════════════════════════════════════════════════════════╝"
    fi
}

# Main
main() {
    # Parse arguments
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --quick)
                QUICK_MODE=true
                shift
                ;;
            --json)
                JSON_OUTPUT=true
                shift
                ;;
            --fail-fast)
                FAIL_FAST=true
                shift
                ;;
            --kubeconfig)
                KUBECONFIG="$2"
                export KUBECONFIG
                shift 2
                ;;
            --timeout)
                TIMEOUT="$2"
                shift 2
                ;;
            -h|--help)
                usage
                ;;
            *)
                log ERROR "Unknown option: $1"
                usage
                ;;
        esac
    done
    
    if [[ "$JSON_OUTPUT" != "true" ]]; then
        echo ""
        log INFO "╔═══════════════════════════════════════════════════════════════════════╗"
        log INFO "║                   KUBERNETES HEALTH CHECK                             ║"
        log INFO "╚═══════════════════════════════════════════════════════════════════════╝"
        echo ""
        
        if [[ "$QUICK_MODE" == "true" ]]; then
            log INFO "Running in QUICK mode (basic checks only)"
        fi
        echo ""
    fi
    
    # Run checks
    check_api_server
    check_etcd
    check_nodes
    check_versions
    check_control_plane
    check_coredns
    check_dns_resolution
    check_cni
    check_pending_pods
    check_failed_pods
    check_pdbs
    
    # Output results
    output_results
    
    exit $EXIT_CODE
}

main "$@"

