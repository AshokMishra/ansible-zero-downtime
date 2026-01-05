# Upgrade Runbook

## Overview

This runbook provides step-by-step instructions for upgrading a Kubernetes cluster from version X.Y to X.Y+1 with zero downtime.

**Target Version:** Kubernetes 1.32.0 (January 2026)

**Supported Upgrade Paths:**
- 1.31.x → 1.32.0
- 1.30.x → 1.31.x → 1.32.0 (two-step upgrade required)

**Estimated Duration:** 2-4 hours (depending on cluster size)

**Required Access:**
- SSH access to all cluster nodes
- kubectl with cluster-admin privileges
- Ansible controller with inventory configured

## Pre-Upgrade Steps

### Step 1: Prepare the Environment

```bash
# Clone or update the upgrade framework
cd /path/to/ansible-zero-downtime

# Verify Ansible is installed
ansible --version
# Required: 2.12+

# Verify inventory is configured
cat ansible/inventory/hosts
```

### Step 2: Set Target Version

Edit `ansible/inventory/group_vars/all.yml`:

```yaml
# Set the target Kubernetes version
kubernetes_target_version: "1.32.0"

# Set add-on versions (latest compatible)
cni_target_version: "3.29.1"        # Calico
metrics_server_version: "0.7.2"
ingress_controller_version: "1.12.0" # NGINX Ingress
```

### Step 2b: Setup Package Repositories

**Required when upgrading to a new minor version:**

```bash
# Setup repositories for the target version
ansible-playbook -i ansible/inventory/hosts ansible/playbooks/setup-repositories.yml
```

### Step 3: Verify Connectivity

```bash
# Test Ansible connectivity
ansible -i ansible/inventory/hosts all -m ping

# Verify kubectl access
kubectl cluster-info
kubectl get nodes
```

### Step 4: Create etcd Snapshot

```bash
# SSH to first control plane node
ssh cp1.example.com

# Run snapshot script
sudo ./scripts/pre-upgrade-snapshot.sh

# Verify snapshot
ls -la /var/lib/etcd-backup/
```

### Step 5: Run Preflight Checks

```bash
# Run validation playbook
ansible-playbook -i ansible/inventory/hosts \
  ansible/playbooks/validate-cluster.yml

# Review output carefully
# All checks should pass
```

## Control Plane Upgrade

### Step 6: Upgrade First Control Plane Node

```bash
# Run control plane upgrade (serial: 1)
ansible-playbook -i ansible/inventory/hosts \
  ansible/playbooks/upgrade-control-plane.yml \
  --limit "cp1.example.com"

# At checkpoint, review and confirm
# Type ENTER to continue
```

**Expected Output:**
```
CONTROL PLANE UPGRADE CHECKPOINT
Node: cp1.example.com
Target Version: 1.32.0
Is First Control Plane: True

Press ENTER to continue or Ctrl+C to abort...
```

### Step 7: Verify First Control Plane

```bash
# Check node status
kubectl get node cp1.example.com

# Should show:
# NAME              STATUS   ROLES           VERSION
# cp1.example.com   Ready    control-plane   v1.32.0

# Check control plane pods
kubectl get pods -n kube-system -l tier=control-plane
```

### Step 8: Upgrade Remaining Control Plane Nodes

```bash
# Continue with remaining control plane nodes
ansible-playbook -i ansible/inventory/hosts \
  ansible/playbooks/upgrade-control-plane.yml

# Confirm each node at checkpoints
```

### Step 9: Validate Control Plane

```bash
# Verify all control plane nodes upgraded
kubectl get nodes -l node-role.kubernetes.io/control-plane

# Expected: All nodes at v1.32.0

# Check etcd cluster health
kubectl -n kube-system exec etcd-cp1.example.com -- \
  etcdctl member list \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/healthcheck-client.crt \
  --key=/etc/kubernetes/pki/etcd/healthcheck-client.key
```

## Worker Node Upgrade

### Step 10: Upgrade Worker Nodes

```bash
# Run worker upgrade (serial: 1)
ansible-playbook -i ansible/inventory/hosts \
  ansible/playbooks/upgrade-workers.yml

# Confirm each node at checkpoints
```

**For each worker, the process is:**
1. Cordon node
2. Drain pods (respecting PDBs)
3. Upgrade packages
4. Restart kubelet
5. Uncordon node
6. Wait for stabilization

### Step 11: Monitor During Worker Upgrades

Open separate terminals for monitoring:

```bash
# Terminal 1: Watch node status
watch kubectl get nodes

# Terminal 2: Watch pod status
watch "kubectl get pods -A | grep -v Running | grep -v Completed"

# Terminal 3: Watch events
kubectl get events -A --watch
```

### Step 12: Validate Worker Upgrades

```bash
# Verify all workers upgraded
kubectl get nodes

# Check for any issues
kubectl get pods -A --field-selector status.phase!=Running,status.phase!=Succeeded
```

## Add-on Upgrade

### Step 13: Upgrade Cluster Add-ons

```bash
# Run add-on upgrade
ansible-playbook -i ansible/inventory/hosts \
  ansible/playbooks/upgrade-addons.yml
```

**Upgrade Order:**
1. CNI (Calico) - Networking foundation
2. CoreDNS - DNS resolution
3. CSI drivers - Storage
4. Metrics Server - Metrics collection
5. Ingress Controller - External traffic

### Step 14: Validate Add-ons

```bash
# Check CNI
kubectl get pods -n kube-system -l k8s-app=calico-node

# Check CoreDNS
kubectl get pods -n kube-system -l k8s-app=kube-dns

# Test DNS resolution
kubectl run dns-test --image=busybox --rm -it --restart=Never \
  -- nslookup kubernetes.default

# Check Ingress
kubectl get pods -n ingress-nginx
```

## Post-Upgrade Validation

### Step 15: Run Full Cluster Validation

```bash
# Run validation playbook
ansible-playbook -i ansible/inventory/hosts \
  ansible/playbooks/validate-cluster.yml

# Or use health-check script
./scripts/health-check.sh
```

### Step 16: Verify Application Health

```bash
# Check all deployments
kubectl get deployments -A

# Check for recent restarts
kubectl get pods -A -o custom-columns=\
NAME:.metadata.name,\
NAMESPACE:.metadata.namespace,\
RESTARTS:.status.containerStatuses[0].restartCount | \
sort -t' ' -k3 -rn | head -20

# Test application endpoints
curl -I https://your-application.example.com
```

### Step 17: Update Documentation

- [ ] Record new cluster version in documentation
- [ ] Update monitoring dashboards
- [ ] Close change ticket
- [ ] Send completion notification

## Rollback Procedure

If issues are detected during upgrade:

### Immediate Rollback (During Upgrade)

```bash
# Press Ctrl+C to abort current playbook

# If node is cordoned, uncordon it
kubectl uncordon <node-name>

# If node needs rollback
ansible-playbook -i ansible/inventory/hosts \
  ansible/playbooks/rollback.yml \
  --limit "<affected-node>" \
  --extra-vars "rollback_target_version=1.31.4"
```

### Full Cluster Rollback

```bash
# Rollback workers first
ansible-playbook -i ansible/inventory/hosts \
  ansible/playbooks/rollback.yml \
  --limit "workers" \
  --extra-vars "rollback_target_version=1.31.4"

# Then rollback control plane
ansible-playbook -i ansible/inventory/hosts \
  ansible/playbooks/rollback.yml \
  --limit "control_plane" \
  --extra-vars "rollback_target_version=1.31.4" \
  --extra-vars "rollback_restore_etcd=true"
```

## Troubleshooting

### Node Stuck in Draining

```bash
# Check what's blocking drain
kubectl get pods --field-selector spec.nodeName=<node> -A

# Check for pods without controller
kubectl get pods --field-selector spec.nodeName=<node> -A \
  -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}: {.metadata.ownerReferences[0].kind}{"\n"}{end}'

# Force delete stuck pods (if safe)
kubectl delete pod <pod-name> -n <namespace> --grace-period=0 --force
```

### kubeadm Upgrade Fails

```bash
# Check kubeadm logs
journalctl -u kubelet -f

# Reset and retry (DANGEROUS)
# kubeadm reset
# This should only be done after careful consideration
```

### kubelet Won't Start

```bash
# Check kubelet status
systemctl status kubelet

# View kubelet logs
journalctl -u kubelet -n 100

# Common fix: reload daemon and restart
systemctl daemon-reload
systemctl restart kubelet
```

### Pods Not Scheduling After Uncordon

```bash
# Check node taints
kubectl describe node <node> | grep Taints

# Remove problematic taints
kubectl taint nodes <node> key:NoSchedule-

# Check node capacity
kubectl describe node <node> | grep -A 5 "Allocatable"
```

## Timeline Example

| Time | Activity | Status |
|------|----------|--------|
| 09:00 | Pre-upgrade checks | |
| 09:15 | Create etcd snapshot | |
| 09:30 | Upgrade CP1 | |
| 09:45 | Verify CP1 | |
| 10:00 | Upgrade CP2 | |
| 10:15 | Upgrade CP3 | |
| 10:30 | Validate control plane | |
| 10:45 | Begin worker upgrades | |
| 11:45 | Complete worker upgrades | |
| 12:00 | Upgrade add-ons | |
| 12:30 | Final validation | |
| 13:00 | Complete | |

## Quick Reference Commands

```bash
# Cluster status
kubectl get nodes
kubectl cluster-info
kubectl get cs

# Version info
kubectl version
kubeadm version
kubelet --version

# Pod health
kubectl get pods -A
kubectl get pods -A --field-selector status.phase!=Running

# Node operations
kubectl cordon <node>
kubectl uncordon <node>
kubectl drain <node> --ignore-daemonsets --delete-emptydir-data

# Logs
kubectl logs -n kube-system <pod>
journalctl -u kubelet

# Events
kubectl get events -A --sort-by='.lastTimestamp'
```

