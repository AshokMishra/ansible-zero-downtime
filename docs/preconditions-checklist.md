# Preconditions Checklist

## Overview

This checklist must be completed before initiating any Kubernetes cluster upgrade. Each item is critical for ensuring a safe, zero-downtime upgrade.

## Pre-Upgrade Checklist

### 1. Version Compatibility

- [ ] **Target version is exactly one minor version ahead**
  ```bash
  # Current version
  kubectl version --short
  
  # Verify: 1.31.x → 1.32.x ✓
  # Not: 1.30.x → 1.32.x ✗
  ```

- [ ] **Target version packages are available**
  ```bash
  apt-cache madison kubeadm | grep "1.29"
  ```

- [ ] **Review Kubernetes changelog for breaking changes**
  - https://kubernetes.io/releases/
  - Check deprecation warnings
  - Verify API compatibility

### 2. Cluster Health

- [ ] **All nodes are Ready**
  ```bash
  kubectl get nodes
  # All nodes should show STATUS: Ready
  ```

- [ ] **No nodes are cordoned**
  ```bash
  kubectl get nodes | grep -v "Ready"
  # Should return nothing
  ```

- [ ] **Control plane pods are healthy**
  ```bash
  kubectl get pods -n kube-system -l tier=control-plane
  # All pods should be Running
  ```

- [ ] **etcd cluster is healthy**
  ```bash
  kubectl -n kube-system exec etcd-<node> -- \
    etcdctl endpoint health \
    --cacert=/etc/kubernetes/pki/etcd/ca.crt \
    --cert=/etc/kubernetes/pki/etcd/healthcheck-client.crt \
    --key=/etc/kubernetes/pki/etcd/healthcheck-client.key
  ```

- [ ] **No pending or failed pods in kube-system**
  ```bash
  kubectl get pods -n kube-system --field-selector status.phase!=Running,status.phase!=Succeeded
  # Should return "No resources found"
  ```

### 3. Backup and Recovery

- [ ] **etcd snapshot taken**
  ```bash
  ./scripts/pre-upgrade-snapshot.sh
  # Verify snapshot created
  ls -la /var/lib/etcd-backup/
  ```

- [ ] **Snapshot verified**
  ```bash
  etcdutl snapshot status /var/lib/etcd-backup/etcd-snapshot-*.db
  ```

- [ ] **Rollback procedure documented and tested**
  - Know the rollback target version
  - Have rollback commands ready
  - Test in staging first

- [ ] **Application backups current** (if applicable)
  - Database backups
  - Persistent volume snapshots
  - Configuration exports

### 4. Capacity and Resources

- [ ] **Sufficient disk space on all nodes**
  ```bash
  ansible all -m shell -a "df -h / | tail -1"
  # Should be < 85% used
  ```

- [ ] **Sufficient memory available**
  ```bash
  ansible all -m shell -a "free -m"
  # At least 512MB available
  ```

- [ ] **Cluster has spare capacity for pod rescheduling**
  ```bash
  kubectl describe nodes | grep -A 5 "Allocated resources"
  # CPU and memory should not be at 100%
  ```

### 5. PodDisruptionBudgets

- [ ] **All critical workloads have PDBs**
  ```bash
  kubectl get pdb -A
  ```

- [ ] **PDBs allow at least 1 disruption**
  ```bash
  kubectl get pdb -A -o custom-columns=\
  NAMESPACE:.metadata.namespace,\
  NAME:.metadata.name,\
  ALLOWED:.status.disruptionsAllowed
  # All should show ALLOWED > 0
  ```

- [ ] **Workloads have sufficient replicas**
  ```bash
  kubectl get deployments -A -o custom-columns=\
  NAMESPACE:.metadata.namespace,\
  NAME:.metadata.name,\
  READY:.status.readyReplicas
  # Critical workloads should have ≥2 replicas
  ```

### 6. Network and Connectivity

- [ ] **SSH access to all nodes verified**
  ```bash
  ansible all -m ping
  ```

- [ ] **kubectl access working**
  ```bash
  kubectl cluster-info
  ```

- [ ] **Package repositories accessible**
  ```bash
  ansible all -m shell -a "apt-get update -qq && echo OK"
  ```

### 7. Monitoring and Alerting

- [ ] **Monitoring dashboards accessible**
  - Prometheus/Grafana running
  - Key metrics visible
  - Alert rules active

- [ ] **Baseline metrics captured**
  - Note current error rates
  - Note current latencies
  - Note pod restart counts

- [ ] **Alert thresholds reviewed**
  - Silence non-critical alerts
  - Ensure critical alerts are active

### 8. Communication

- [ ] **Maintenance window scheduled**
  - Stakeholders notified
  - Change ticket created
  - Approvals obtained

- [ ] **On-call engineer available**
  - Contact information confirmed
  - Escalation path clear

- [ ] **Rollback criteria defined**
  - What triggers a rollback?
  - Who makes the decision?

### 9. Documentation

- [ ] **Runbook reviewed**
  - Upgrade procedure understood
  - Emergency contacts listed
  - Rollback steps known

- [ ] **Configuration changes documented**
  - Version numbers recorded
  - Ansible variables confirmed
  - Inventory file verified

### 10. Testing (For Major Upgrades)

- [ ] **Staging environment upgraded first**
  - Same procedure followed
  - Issues documented
  - Fixes applied

- [ ] **Application compatibility verified**
  - API deprecations checked
  - Helm chart compatibility verified
  - Operator versions compatible

## Quick Verification Commands

Run this script to perform automated checks:

```bash
#!/bin/bash
echo "=== Pre-Upgrade Verification ==="

echo -e "\n1. Cluster Version:"
kubectl version --short 2>/dev/null || kubectl version

echo -e "\n2. Node Status:"
kubectl get nodes

echo -e "\n3. Control Plane Pods:"
kubectl get pods -n kube-system -l tier=control-plane

echo -e "\n4. PDB Status:"
kubectl get pdb -A

echo -e "\n5. Unhealthy Pods:"
kubectl get pods -A --field-selector status.phase!=Running,status.phase!=Succeeded

echo -e "\n6. Node Resources:"
kubectl top nodes 2>/dev/null || echo "Metrics not available"

echo -e "\n7. Package Availability:"
apt-cache madison kubeadm 2>/dev/null | head -5

echo -e "\n=== Verification Complete ==="
```

## Sign-Off

| Check | Verified By | Date | Notes |
|-------|-------------|------|-------|
| Version Compatibility | | | |
| Cluster Health | | | |
| Backups | | | |
| Capacity | | | |
| PDBs | | | |
| Network | | | |
| Monitoring | | | |
| Communication | | | |
| Documentation | | | |
| Testing | | | |

**Approval to Proceed:**

- [ ] All checks completed
- [ ] Sign-off obtained from: __________________
- [ ] Date/Time: __________________

## Emergency Contacts

| Role | Name | Contact |
|------|------|---------|
| Primary On-Call | | |
| Secondary On-Call | | |
| Platform Lead | | |
| Security | | |

