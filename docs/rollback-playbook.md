# Rollback Playbook

## Overview

This document provides procedures for rolling back a Kubernetes cluster after a failed or problematic upgrade.

**⚠️ WARNING:** Rollback is a high-risk operation. Only proceed if:
- The upgrade has failed critically
- The cluster is unstable after upgrade
- Critical functionality is broken
- There is no other remediation path

## Rollback Decision Tree

```
                     ISSUE DETECTED
                           │
                           ▼
               ┌───────────────────────┐
               │ Is cluster functional?│
               └───────────┬───────────┘
                           │
              ┌────────────┴────────────┐
              │                         │
             YES                        NO
              │                         │
              ▼                         ▼
    ┌─────────────────┐       ┌─────────────────┐
    │ Can you fix     │       │ EMERGENCY       │
    │ without rollback│       │ ROLLBACK        │
    └────────┬────────┘       └─────────────────┘
             │
     ┌───────┴───────┐
     │               │
    YES              NO
     │               │
     ▼               ▼
  ┌──────┐    ┌─────────────────┐
  │ FIX  │    │ PLANNED         │
  │      │    │ ROLLBACK        │
  └──────┘    └─────────────────┘
```

## Pre-Rollback Requirements

### 1. Verify Rollback Capability

```bash
# Check if previous version packages are available
apt-cache madison kubeadm | head -5

# Verify etcd snapshot exists (for control plane rollback)
ls -la /var/lib/etcd-backup/

# Check snapshot age
stat /var/lib/etcd-backup/etcd-snapshot-*.db
```

### 2. Document Current State

```bash
# Record current version
kubectl version > /tmp/pre-rollback-version.txt

# Record node status
kubectl get nodes -o wide > /tmp/pre-rollback-nodes.txt

# Record running pods
kubectl get pods -A > /tmp/pre-rollback-pods.txt
```

### 3. Notify Stakeholders

- Notify on-call team
- Update incident ticket
- Prepare communication for service degradation

## Rollback Scenarios

### Scenario A: Single Worker Node Rollback

**When to use:** A single worker was upgraded and is experiencing issues.

```bash
# Rollback single worker
ansible-playbook -i ansible/inventory/hosts \
  ansible/playbooks/rollback.yml \
  --limit "worker1.example.com" \
  --extra-vars "rollback_target_version=1.28.5"
```

**Manual procedure:**

```bash
# 1. Cordon the node
kubectl cordon worker1.example.com

# 2. Drain the node
kubectl drain worker1.example.com \
  --ignore-daemonsets \
  --delete-emptydir-data \
  --grace-period=60 \
  --timeout=300s

# 3. SSH to the node
ssh worker1.example.com

# 4. Stop kubelet
sudo systemctl stop kubelet

# 5. Unhold and downgrade packages
sudo apt-mark unhold kubeadm kubelet kubectl
sudo apt-get install -y --allow-downgrades \
  kubeadm=1.28.5-1.1 \
  kubelet=1.28.5-1.1 \
  kubectl=1.28.5-1.1

# 6. Run kubeadm upgrade node
sudo kubeadm upgrade node

# 7. Restart kubelet
sudo systemctl daemon-reload
sudo systemctl restart kubelet

# 8. Hold packages
sudo apt-mark hold kubeadm kubelet kubectl

# 9. Exit SSH and uncordon
exit
kubectl uncordon worker1.example.com

# 10. Verify
kubectl get node worker1.example.com
```

---

### Scenario B: All Workers Rollback

**When to use:** All workers were upgraded and need rollback.

```bash
# Rollback all workers (serial execution)
ansible-playbook -i ansible/inventory/hosts \
  ansible/playbooks/rollback.yml \
  --limit "workers" \
  --extra-vars "rollback_target_version=1.28.5"
```

---

### Scenario C: Single Control Plane Node Rollback

**When to use:** One control plane node has issues after upgrade.

**⚠️ CAUTION:** Control plane rollback is more complex than worker rollback.

```bash
# Check if other control plane nodes are healthy
kubectl get nodes -l node-role.kubernetes.io/control-plane

# If at least 2 CP nodes are healthy, proceed
ansible-playbook -i ansible/inventory/hosts \
  ansible/playbooks/rollback.yml \
  --limit "cp1.example.com" \
  --extra-vars "rollback_target_version=1.28.5"
```

**Manual procedure:**

```bash
# 1. SSH to the control plane node
ssh cp1.example.com

# 2. Stop kubelet
sudo systemctl stop kubelet

# 3. Downgrade packages
sudo apt-mark unhold kubeadm kubelet kubectl
sudo apt-get install -y --allow-downgrades \
  kubeadm=1.28.5-1.1 \
  kubelet=1.28.5-1.1 \
  kubectl=1.28.5-1.1

# 4. Restart kubelet
sudo systemctl daemon-reload
sudo systemctl restart kubelet

# 5. Hold packages
sudo apt-mark hold kubeadm kubelet kubectl

# 6. Verify from another CP node
exit
kubectl get node cp1.example.com
```

---

### Scenario D: Full Control Plane Rollback with etcd Restore

**When to use:** 
- All control plane nodes are broken
- etcd is corrupted
- kubeadm upgrade corrupted cluster state

**⚠️ CRITICAL:** This is a destructive operation. Data written after the snapshot will be LOST.

```bash
# Full control plane rollback with etcd restore
ansible-playbook -i ansible/inventory/hosts \
  ansible/playbooks/rollback.yml \
  --limit "control_plane" \
  --extra-vars "rollback_target_version=1.28.5" \
  --extra-vars "rollback_restore_etcd=true"
```

**Manual procedure:**

```bash
# === ON FIRST CONTROL PLANE NODE ===

# 1. SSH to first CP node
ssh cp1.example.com

# 2. Stop all control plane services
sudo systemctl stop kubelet

# 3. Backup current etcd data
sudo mv /var/lib/etcd /var/lib/etcd.broken.$(date +%s)

# 4. Find the latest snapshot
SNAPSHOT=$(ls -t /var/lib/etcd-backup/etcd-snapshot-*.db | head -1)
echo "Using snapshot: $SNAPSHOT"

# 5. Restore etcd from snapshot
sudo ETCDCTL_API=3 etcdutl snapshot restore $SNAPSHOT \
  --data-dir=/var/lib/etcd \
  --name=cp1 \
  --initial-cluster=cp1=https://10.0.1.10:2380,cp2=https://10.0.1.11:2380,cp3=https://10.0.1.12:2380 \
  --initial-cluster-token=etcd-cluster-1 \
  --initial-advertise-peer-urls=https://10.0.1.10:2380

# 6. Fix etcd data directory ownership
sudo chown -R etcd:etcd /var/lib/etcd

# 7. Downgrade packages
sudo apt-mark unhold kubeadm kubelet kubectl
sudo apt-get install -y --allow-downgrades \
  kubeadm=1.28.5-1.1 \
  kubelet=1.28.5-1.1 \
  kubectl=1.28.5-1.1

# 8. Restart kubelet
sudo systemctl daemon-reload
sudo systemctl restart kubelet

# 9. Wait for API server to start
sleep 60
kubectl get nodes

# === REPEAT FOR OTHER CONTROL PLANE NODES ===
# Note: Each node needs its own --name and --initial-advertise-peer-urls
```

---

### Scenario E: Full Cluster Rollback

**When to use:** Complete cluster needs to be rolled back to previous state.

**Order:** Workers first, then control plane (reverse of upgrade).

```bash
# Step 1: Rollback all workers
ansible-playbook -i ansible/inventory/hosts \
  ansible/playbooks/rollback.yml \
  --limit "workers" \
  --extra-vars "rollback_target_version=1.28.5"

# Step 2: Rollback control plane
ansible-playbook -i ansible/inventory/hosts \
  ansible/playbooks/rollback.yml \
  --limit "control_plane" \
  --extra-vars "rollback_target_version=1.28.5" \
  --extra-vars "rollback_restore_etcd=true"

# Step 3: Validate
ansible-playbook -i ansible/inventory/hosts \
  ansible/playbooks/validate-cluster.yml
```

## Post-Rollback Validation

### 1. Verify Cluster Health

```bash
# Check all nodes
kubectl get nodes

# Check control plane pods
kubectl get pods -n kube-system -l tier=control-plane

# Check etcd health
kubectl -n kube-system exec etcd-cp1.example.com -- \
  etcdctl endpoint health \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/healthcheck-client.crt \
  --key=/etc/kubernetes/pki/etcd/healthcheck-client.key

# Check all system pods
kubectl get pods -n kube-system
```

### 2. Verify Workloads

```bash
# Check all deployments
kubectl get deployments -A

# Check for failing pods
kubectl get pods -A --field-selector status.phase!=Running,status.phase!=Succeeded

# Compare to pre-rollback state
diff /tmp/pre-rollback-pods.txt <(kubectl get pods -A)
```

### 3. Verify Connectivity

```bash
# Test DNS
kubectl run test-dns --rm -it --image=busybox --restart=Never \
  -- nslookup kubernetes.default

# Test application endpoints
curl -I https://your-app.example.com
```

## Rollback Limitations

### Cannot Rollback From:

1. **More than 1 minor version back**
   - Kubernetes does not support multi-version rollback
   - Must rollback incrementally

2. **Schema changes in etcd**
   - Some upgrades change etcd schema
   - Rollback may not restore previous format

3. **CRD changes**
   - Custom Resource Definitions may have changed
   - Operators may need version alignment

### Data Loss Considerations:

| Resource Type | Rollback Impact |
|---------------|-----------------|
| Pods created after snapshot | Lost |
| ConfigMaps/Secrets created after snapshot | Lost |
| PVCs created after snapshot | Lost (if using etcd restore) |
| PV data | Preserved (on storage backend) |
| Node state | Restored |

## Emergency Contacts

| Role | Contact |
|------|---------|
| Primary On-Call | |
| Secondary On-Call | |
| Platform Lead | |
| etcd Expert | |

## Post-Incident

After successful rollback:

1. **Document the incident**
   - What went wrong
   - Timeline of events
   - Actions taken

2. **Root cause analysis**
   - Identify why upgrade failed
   - Document findings

3. **Create action items**
   - Fixes before re-attempting upgrade
   - Process improvements

4. **Update runbooks**
   - Add new failure mode if discovered
   - Improve documentation

5. **Schedule retry**
   - After fixes are implemented
   - With additional safeguards

