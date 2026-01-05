#!/usr/bin/env bash
# =============================================================================
# Safe Node Drain Wrapper
# =============================================================================
# A safety-first wrapper around kubectl drain with:
# - PDB validation before drain
# - Configurable timeouts
# - Graceful error handling
# - Audit logging
# - Rollback capability (uncordon on failure)
#
# USAGE:
#   ./safe-drain.sh <node-name> [options]
#
# OPTIONS:
#   --timeout <seconds>     Drain timeout (default: 300)
#   --grace-period <seconds> Pod termination grace period (default: 60)
#   --skip-pdb-check       Skip PDB validation (DANGEROUS)
#   --force                Force drain (DANGEROUS)
#   --dry-run              Show what would be done without executing
#
# EXAMPLES:
#   ./safe-drain.sh worker-1
#   ./safe-drain.sh worker-1 --timeout 600 --grace-period 120
#   ./safe-drain.sh worker-1 --dry-run
# =============================================================================

set -euo pipefail

# Configuration defaults
TIMEOUT=300
GRACE_PERIOD=60
SKIP_PDB_CHECK=false
FORCE=false
DRY_RUN=false
LOG_FILE="/var/log/k8s-upgrade/drain.log"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Logging function
log() {
    local level="$1"
    local message="$2"
    local timestamp
    timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
    
    case "$level" in
        INFO)  color="$GREEN" ;;
        WARN)  color="$YELLOW" ;;
        ERROR) color="$RED" ;;
        *)     color="$NC" ;;
    esac
    
    echo -e "${color}[$timestamp] [$level] $message${NC}"
    
    # Write to log file if directory exists
    if [[ -d "$(dirname "$LOG_FILE")" ]]; then
        echo "[$timestamp] [$level] $message" >> "$LOG_FILE"
    fi
}

# Usage function
usage() {
    echo "Usage: $0 <node-name> [options]"
    echo ""
    echo "Options:"
    echo "  --timeout <seconds>      Drain timeout (default: 300)"
    echo "  --grace-period <seconds> Pod termination grace period (default: 60)"
    echo "  --skip-pdb-check         Skip PDB validation (DANGEROUS)"
    echo "  --force                  Force drain (DANGEROUS)"
    echo "  --dry-run                Show what would be done"
    echo ""
    exit 1
}

# Check if node exists
check_node_exists() {
    local node="$1"
    if ! kubectl get node "$node" &>/dev/null; then
        log ERROR "Node '$node' not found in cluster"
        exit 1
    fi
    log INFO "Node '$node' found"
}

# Check node status
check_node_status() {
    local node="$1"
    local status
    status=$(kubectl get node "$node" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')
    
    if [[ "$status" != "True" ]]; then
        log WARN "Node '$node' is not Ready (status: $status)"
        read -p "Continue anyway? (y/N) " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            log INFO "Drain aborted by user"
            exit 0
        fi
    else
        log INFO "Node '$node' is Ready"
    fi
}

# Get pods on node
get_pods_on_node() {
    local node="$1"
    kubectl get pods --all-namespaces --field-selector "spec.nodeName=$node" \
        -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name} {.metadata.ownerReferences[0].kind}{"\n"}{end}' 2>/dev/null
}

# Check PDB violations
check_pdb_violations() {
    local node="$1"
    
    if [[ "$SKIP_PDB_CHECK" == "true" ]]; then
        log WARN "Skipping PDB check (--skip-pdb-check)"
        return 0
    fi
    
    log INFO "Checking PodDisruptionBudgets..."
    
    local violations=0
    local pdbs
    pdbs=$(kubectl get pdb -A -o json)
    
    # Get pods on this node
    local node_pods
    node_pods=$(kubectl get pods -A --field-selector "spec.nodeName=$node" -o json)
    
    # Check each PDB
    while IFS= read -r pdb_line; do
        local ns name disruptions_allowed
        ns=$(echo "$pdb_line" | jq -r '.metadata.namespace')
        name=$(echo "$pdb_line" | jq -r '.metadata.name')
        disruptions_allowed=$(echo "$pdb_line" | jq -r '.status.disruptionsAllowed // 0')
        
        if [[ "$disruptions_allowed" == "0" ]]; then
            # Check if this PDB affects pods on our node
            local selector
            selector=$(echo "$pdb_line" | jq -r '.spec.selector.matchLabels // empty')
            if [[ -n "$selector" ]]; then
                log WARN "PDB $ns/$name has 0 disruptions allowed"
                ((violations++)) || true
            fi
        fi
    done < <(echo "$pdbs" | jq -c '.items[]')
    
    if [[ $violations -gt 0 ]]; then
        log ERROR "Found $violations PDB(s) that may block drain"
        log ERROR "Consider scaling up affected deployments or modifying PDBs"
        
        if [[ "$FORCE" != "true" ]]; then
            read -p "Continue anyway? (y/N) " -n 1 -r
            echo
            if [[ ! $REPLY =~ ^[Yy]$ ]]; then
                log INFO "Drain aborted due to PDB violations"
                exit 1
            fi
        fi
    else
        log INFO "No blocking PDB violations detected"
    fi
}

# Cordon node
cordon_node() {
    local node="$1"
    
    log INFO "Cordoning node '$node'..."
    
    if [[ "$DRY_RUN" == "true" ]]; then
        log INFO "[DRY-RUN] Would execute: kubectl cordon $node"
        return 0
    fi
    
    if kubectl cordon "$node"; then
        log INFO "Node '$node' cordoned successfully"
    else
        log ERROR "Failed to cordon node '$node'"
        exit 1
    fi
}

# Drain node
drain_node() {
    local node="$1"
    
    log INFO "Draining node '$node'..."
    log INFO "  Timeout: ${TIMEOUT}s"
    log INFO "  Grace period: ${GRACE_PERIOD}s"
    
    local drain_cmd="kubectl drain $node"
    drain_cmd+=" --ignore-daemonsets"
    drain_cmd+=" --delete-emptydir-data"
    drain_cmd+=" --grace-period=$GRACE_PERIOD"
    drain_cmd+=" --timeout=${TIMEOUT}s"
    
    if [[ "$FORCE" == "true" ]]; then
        drain_cmd+=" --force"
        log WARN "Force drain enabled - will delete standalone pods"
    fi
    
    if [[ "$DRY_RUN" == "true" ]]; then
        log INFO "[DRY-RUN] Would execute: $drain_cmd"
        return 0
    fi
    
    log INFO "Executing: $drain_cmd"
    
    if eval "$drain_cmd"; then
        log INFO "Node '$node' drained successfully"
    else
        log ERROR "Failed to drain node '$node'"
        log WARN "Attempting to uncordon node to restore scheduling..."
        kubectl uncordon "$node" || true
        exit 1
    fi
}

# Verify drain
verify_drain() {
    local node="$1"
    
    if [[ "$DRY_RUN" == "true" ]]; then
        return 0
    fi
    
    log INFO "Verifying drain completion..."
    
    # Get remaining pods (excluding DaemonSets)
    local remaining
    remaining=$(kubectl get pods -A --field-selector "spec.nodeName=$node" \
        -o jsonpath='{range .items[?(@.metadata.ownerReferences[0].kind!="DaemonSet")]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}' 2>/dev/null | grep -v '^$' || true)
    
    if [[ -n "$remaining" ]]; then
        log WARN "Some pods remain on node (may be DaemonSets or static pods):"
        echo "$remaining" | while read -r pod; do
            log INFO "  - $pod"
        done
    else
        log INFO "All evictable pods have been drained"
    fi
}

# Show pod summary
show_pod_summary() {
    local node="$1"
    
    log INFO "Pods currently on node '$node':"
    echo ""
    
    printf "%-40s %-20s %-15s\n" "POD" "NAMESPACE" "OWNER KIND"
    printf "%s\n" "$(printf '%.0s-' {1..80})"
    
    get_pods_on_node "$node" | while read -r line; do
        local pod_full owner
        pod_full=$(echo "$line" | awk '{print $1}')
        owner=$(echo "$line" | awk '{print $2}')
        local ns=${pod_full%%/*}
        local pod=${pod_full##*/}
        printf "%-40s %-20s %-15s\n" "${pod:0:40}" "${ns:0:20}" "${owner:-Unknown}"
    done
    
    echo ""
}

# Main execution
main() {
    # Parse arguments
    if [[ $# -lt 1 ]]; then
        usage
    fi
    
    local NODE="$1"
    shift
    
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --timeout)
                TIMEOUT="$2"
                shift 2
                ;;
            --grace-period)
                GRACE_PERIOD="$2"
                shift 2
                ;;
            --skip-pdb-check)
                SKIP_PDB_CHECK=true
                shift
                ;;
            --force)
                FORCE=true
                shift
                ;;
            --dry-run)
                DRY_RUN=true
                shift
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
    
    echo ""
    log INFO "╔═══════════════════════════════════════════════════════════════════════╗"
    log INFO "║                     SAFE NODE DRAIN                                   ║"
    log INFO "╚═══════════════════════════════════════════════════════════════════════╝"
    echo ""
    
    if [[ "$DRY_RUN" == "true" ]]; then
        log WARN "DRY-RUN MODE - No changes will be made"
    fi
    
    # Pre-drain checks
    check_node_exists "$NODE"
    check_node_status "$NODE"
    show_pod_summary "$NODE"
    check_pdb_violations "$NODE"
    
    # Execute drain
    cordon_node "$NODE"
    drain_node "$NODE"
    verify_drain "$NODE"
    
    echo ""
    log INFO "╔═══════════════════════════════════════════════════════════════════════╗"
    log INFO "║                     DRAIN COMPLETE                                    ║"
    log INFO "╠═══════════════════════════════════════════════════════════════════════╣"
    log INFO "║  Node: $NODE"
    log INFO "║  Status: Cordoned and Drained"
    log INFO "║                                                                       ║"
    log INFO "║  To uncordon: kubectl uncordon $NODE"
    log INFO "╚═══════════════════════════════════════════════════════════════════════╝"
}

main "$@"

