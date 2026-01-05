#!/usr/bin/env bash
# =============================================================================
# Pre-Upgrade Snapshot Script
# =============================================================================
# Creates an etcd snapshot before Kubernetes upgrades.
# This snapshot is critical for rollback procedures.
#
# WHAT IT DOES:
# 1. Validates etcd cluster health
# 2. Creates timestamped etcd snapshot
# 3. Verifies snapshot integrity
# 4. Optionally uploads to remote storage
# 5. Cleans up old snapshots
#
# USAGE:
#   ./pre-upgrade-snapshot.sh [options]
#
# OPTIONS:
#   --output-dir <path>     Snapshot output directory (default: /var/lib/etcd-backup)
#   --retention <days>      Keep snapshots for N days (default: 7)
#   --upload-s3 <bucket>    Upload to S3 bucket (optional)
#   --verify                Verify snapshot after creation
#   --quiet                 Suppress non-error output
#
# REQUIREMENTS:
#   - etcdctl v3.x
#   - Access to etcd certificates
#   - Write access to output directory
# =============================================================================

set -euo pipefail

# Configuration defaults
OUTPUT_DIR="/var/lib/etcd-backup"
RETENTION_DAYS=7
S3_BUCKET=""
VERIFY=true
QUIET=false
ETCD_CACERT="/etc/kubernetes/pki/etcd/ca.crt"
ETCD_CERT="/etc/kubernetes/pki/etcd/healthcheck-client.crt"
ETCD_KEY="/etc/kubernetes/pki/etcd/healthcheck-client.key"
ETCD_ENDPOINT="https://127.0.0.1:2379"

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
    local timestamp
    timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
    
    if [[ "$QUIET" == "true" && "$level" != "ERROR" ]]; then
        return
    fi
    
    case "$level" in
        INFO)  color="$GREEN" ;;
        WARN)  color="$YELLOW" ;;
        ERROR) color="$RED" ;;
        *)     color="$NC" ;;
    esac
    
    echo -e "${color}[$timestamp] [$level] $message${NC}"
}

# Usage
usage() {
    echo "Usage: $0 [options]"
    echo ""
    echo "Options:"
    echo "  --output-dir <path>     Snapshot output directory (default: /var/lib/etcd-backup)"
    echo "  --retention <days>      Keep snapshots for N days (default: 7)"
    echo "  --upload-s3 <bucket>    Upload to S3 bucket"
    echo "  --no-verify             Skip snapshot verification"
    echo "  --quiet                 Suppress non-error output"
    echo ""
    exit 1
}

# Check prerequisites
check_prerequisites() {
    log INFO "Checking prerequisites..."
    
    # Check etcdctl
    if ! command -v etcdctl &>/dev/null; then
        log ERROR "etcdctl not found in PATH"
        exit 1
    fi
    
    # Check certificates
    for cert in "$ETCD_CACERT" "$ETCD_CERT" "$ETCD_KEY"; do
        if [[ ! -f "$cert" ]]; then
            log ERROR "Certificate not found: $cert"
            exit 1
        fi
    done
    
    # Check output directory
    if [[ ! -d "$OUTPUT_DIR" ]]; then
        log INFO "Creating output directory: $OUTPUT_DIR"
        mkdir -p "$OUTPUT_DIR"
    fi
    
    # Check write access
    if [[ ! -w "$OUTPUT_DIR" ]]; then
        log ERROR "No write access to: $OUTPUT_DIR"
        exit 1
    fi
    
    log INFO "Prerequisites check passed"
}

# Check etcd health
check_etcd_health() {
    log INFO "Checking etcd cluster health..."
    
    local health_output
    health_output=$(ETCDCTL_API=3 etcdctl endpoint health \
        --cacert="$ETCD_CACERT" \
        --cert="$ETCD_CERT" \
        --key="$ETCD_KEY" \
        --endpoints="$ETCD_ENDPOINT" 2>&1) || {
        log ERROR "etcd health check failed"
        echo "$health_output"
        exit 1
    }
    
    log INFO "etcd cluster is healthy"
    
    # Get member list
    log INFO "etcd members:"
    ETCDCTL_API=3 etcdctl member list \
        --cacert="$ETCD_CACERT" \
        --cert="$ETCD_CERT" \
        --key="$ETCD_KEY" \
        --endpoints="$ETCD_ENDPOINT" \
        --write-out=table 2>/dev/null || true
}

# Create snapshot
create_snapshot() {
    local timestamp
    timestamp=$(date -u +"%Y%m%d-%H%M%S")
    local snapshot_file="${OUTPUT_DIR}/etcd-snapshot-${timestamp}.db"
    
    log INFO "Creating etcd snapshot..."
    log INFO "Output file: $snapshot_file"
    
    # Create snapshot
    ETCDCTL_API=3 etcdctl snapshot save "$snapshot_file" \
        --cacert="$ETCD_CACERT" \
        --cert="$ETCD_CERT" \
        --key="$ETCD_KEY" \
        --endpoints="$ETCD_ENDPOINT" || {
        log ERROR "Failed to create snapshot"
        exit 1
    }
    
    # Get snapshot size
    local size
    size=$(du -h "$snapshot_file" | cut -f1)
    log INFO "Snapshot created successfully (size: $size)"
    
    # Set permissions
    chmod 600 "$snapshot_file"
    
    # Return snapshot path
    echo "$snapshot_file"
}

# Verify snapshot
verify_snapshot() {
    local snapshot_file="$1"
    
    if [[ "$VERIFY" != "true" ]]; then
        log WARN "Skipping snapshot verification"
        return 0
    fi
    
    log INFO "Verifying snapshot integrity..."
    
    local status_output
    status_output=$(ETCDCTL_API=3 etcdctl snapshot status "$snapshot_file" \
        --write-out=table 2>&1) || {
        log ERROR "Snapshot verification failed"
        exit 1
    }
    
    echo "$status_output"
    log INFO "Snapshot verification passed"
}

# Upload to S3
upload_to_s3() {
    local snapshot_file="$1"
    
    if [[ -z "$S3_BUCKET" ]]; then
        return 0
    fi
    
    log INFO "Uploading snapshot to S3: $S3_BUCKET"
    
    if ! command -v aws &>/dev/null; then
        log WARN "AWS CLI not found, skipping S3 upload"
        return 0
    fi
    
    local s3_path="s3://${S3_BUCKET}/etcd-snapshots/$(basename "$snapshot_file")"
    
    aws s3 cp "$snapshot_file" "$s3_path" || {
        log WARN "Failed to upload to S3"
        return 0
    }
    
    log INFO "Uploaded to: $s3_path"
}

# Cleanup old snapshots
cleanup_old_snapshots() {
    log INFO "Cleaning up snapshots older than $RETENTION_DAYS days..."
    
    local deleted=0
    while IFS= read -r file; do
        if [[ -n "$file" ]]; then
            log INFO "Deleting: $file"
            rm -f "$file"
            ((deleted++))
        fi
    done < <(find "$OUTPUT_DIR" -name "etcd-snapshot-*.db" -mtime +"$RETENTION_DAYS" 2>/dev/null)
    
    log INFO "Deleted $deleted old snapshot(s)"
}

# List existing snapshots
list_snapshots() {
    log INFO "Existing snapshots in $OUTPUT_DIR:"
    echo ""
    
    printf "%-50s %-15s %-20s\n" "FILENAME" "SIZE" "DATE"
    printf "%s\n" "$(printf '%.0s-' {1..90})"
    
    find "$OUTPUT_DIR" -name "etcd-snapshot-*.db" -printf "%f %s %TY-%Tm-%Td %TH:%TM\n" 2>/dev/null | \
    while read -r name size date time; do
        local human_size
        human_size=$(numfmt --to=iec-i --suffix=B "$size" 2>/dev/null || echo "${size}B")
        printf "%-50s %-15s %-20s\n" "$name" "$human_size" "$date $time"
    done
    
    echo ""
}

# Main
main() {
    # Parse arguments
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --output-dir)
                OUTPUT_DIR="$2"
                shift 2
                ;;
            --retention)
                RETENTION_DAYS="$2"
                shift 2
                ;;
            --upload-s3)
                S3_BUCKET="$2"
                shift 2
                ;;
            --no-verify)
                VERIFY=false
                shift
                ;;
            --quiet)
                QUIET=true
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
    log INFO "║                   PRE-UPGRADE ETCD SNAPSHOT                           ║"
    log INFO "╚═══════════════════════════════════════════════════════════════════════╝"
    echo ""
    
    # Execute steps
    check_prerequisites
    check_etcd_health
    
    echo ""
    local snapshot_file
    snapshot_file=$(create_snapshot)
    
    echo ""
    verify_snapshot "$snapshot_file"
    
    upload_to_s3 "$snapshot_file"
    cleanup_old_snapshots
    
    echo ""
    list_snapshots
    
    echo ""
    log INFO "╔═══════════════════════════════════════════════════════════════════════╗"
    log INFO "║                   SNAPSHOT COMPLETE                                   ║"
    log INFO "╠═══════════════════════════════════════════════════════════════════════╣"
    log INFO "║  Snapshot: $snapshot_file"
    log INFO "║  Status: ✅ SUCCESS"
    log INFO "║                                                                       ║"
    log INFO "║  This snapshot can be used for rollback if needed.                   ║"
    log INFO "║  Restore command:                                                    ║"
    log INFO "║    etcdutl snapshot restore $snapshot_file"
    log INFO "╚═══════════════════════════════════════════════════════════════════════╝"
}

main "$@"

