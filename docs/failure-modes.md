# Failure Modes and Mitigations

## Overview

This document catalogs potential failure modes during Kubernetes upgrades and provides mitigation strategies for each.

## Failure Mode Categories

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                         FAILURE CATEGORIES                                  │
├─────────────────────────────────────────────────────────────────────────────┤
│                                                                             │
│  ┌──────────────┐  ┌──────────────┐  ┌──────────────┐  ┌──────────────┐   │
│  │   Network    │  │   Package    │  │   Cluster    │  │  Application │   │
│  │   Failures   │  │   Failures   │  │   Failures   │  │   Failures   │   │
│  └──────────────┘  └──────────────┘  └──────────────┘  └──────────────┘   │
│                                                                             │
│  ┌──────────────┐  ┌──────────────┐  ┌──────────────┐  ┌──────────────┐   │
│  │   Storage    │  │   Resource   │  │   Human      │  │   External   │   │
│  │   Failures   │  │   Exhaustion │  │   Errors     │  │   Service    │   │
│  └──────────────┘  └──────────────┘  └──────────────┘  └──────────────┘   │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘
```

## Network Failures

### F1: SSH Connectivity Lost During Upgrade

**Symptoms:**
- Ansible task hangs
- "Connection timed out" errors
- Unable to reach node

**Impact:** HIGH - Node may be in inconsistent state

**Detection:**
```bash
# Check from another node
ping <target-node>
ssh <target-node>
```

**Mitigation:**
1. Wait for network to recover (5-10 minutes)
2. SSH directly to node to check status
3. If kubelet is running, node may recover automatically
4. If kubelet failed, restart manually:
   ```bash
   systemctl restart kubelet
   ```

**Prevention:**
- Stable network infrastructure
- Out-of-band management (IPMI/iLO)
- Monitor network health

---

### F2: API Server Unreachable

**Symptoms:**
- kubectl commands timeout
- "Unable to connect to the server"
- Ansible kubectl tasks fail

**Impact:** HIGH - Cannot manage cluster

**Detection:**
```bash
kubectl cluster-info
curl -k https://<api-server>:6443/healthz
```

**Mitigation:**
1. Check if load balancer is healthy
2. Verify at least one control plane node is running
3. Connect directly to a control plane node:
   ```bash
   kubectl --server=https://<cp-node>:6443 get nodes
   ```

**Prevention:**
- HA control plane (3+ nodes)
- Load balancer with health checks
- Serial control plane upgrades

---

### F3: CNI Plugin Failure

**Symptoms:**
- Pods stuck in ContainerCreating
- Network policies not enforced
- Inter-pod communication fails

**Impact:** HIGH - Cluster networking broken

**Detection:**
```bash
kubectl get pods -n kube-system -l k8s-app=calico-node
kubectl logs -n kube-system -l k8s-app=calico-node
```

**Mitigation:**
1. Check CNI pod logs for errors
2. Restart CNI pods:
   ```bash
   kubectl rollout restart daemonset/calico-node -n kube-system
   ```
3. If CNI upgrade caused issue, rollback:
   ```bash
   kubectl apply -f /path/to/previous/calico.yaml
   ```

**Prevention:**
- Test CNI upgrades in staging
- Keep previous CNI manifests
- Monitor CNI pod health

---

## Package Failures

### F4: Package Repository Unavailable

**Symptoms:**
- apt-get update fails
- "Unable to locate package" errors
- Download timeouts

**Impact:** MEDIUM - Upgrade cannot proceed

**Detection:**
```bash
apt-get update
apt-cache policy kubeadm
```

**Mitigation:**
1. Wait and retry (temporary outage)
2. Use local package mirror
3. Pre-download packages:
   ```bash
   apt-get download kubeadm=1.29.1-1.1
   dpkg -i kubeadm_1.29.1-1.1_amd64.deb
   ```

**Prevention:**
- Local package repository
- Pre-download packages
- Multiple repository mirrors

---

### F5: Package Version Conflict

**Symptoms:**
- Dependency errors during apt install
- "Breaks" or "Conflicts" messages
- Held packages blocking upgrade

**Impact:** MEDIUM - Cannot install packages

**Detection:**
```bash
apt-cache policy kubeadm kubelet kubectl
dpkg --get-selections | grep -E "kubeadm|kubelet|kubectl"
```

**Mitigation:**
1. Unhold packages:
   ```bash
   apt-mark unhold kubeadm kubelet kubectl
   ```
2. Resolve dependencies:
   ```bash
   apt-get -f install
   ```
3. Force specific version:
   ```bash
   apt-get install kubeadm=1.29.1-1.1 --allow-downgrades
   ```

**Prevention:**
- Clean package state before upgrade
- Verify package availability in preflight

---

## Cluster Failures

### F6: etcd Quorum Lost

**Symptoms:**
- API server returns "etcdserver: request timed out"
- Cluster becomes read-only
- New pods cannot be created

**Impact:** CRITICAL - Cluster is non-functional

**Detection:**
```bash
kubectl -n kube-system exec etcd-<node> -- \
  etcdctl endpoint status \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/healthcheck-client.crt \
  --key=/etc/kubernetes/pki/etcd/healthcheck-client.key
```

**Mitigation:**
1. Identify failed etcd member
2. If one member down with 3-node cluster:
   - Restart failed member
   - Wait for sync
3. If majority down:
   - Restore from snapshot (see rollback procedure)

**Prevention:**
- Always maintain 3+ etcd members
- Serial control plane upgrades
- Verify quorum before each upgrade step

---

### F7: kubeadm Upgrade Fails Mid-Way

**Symptoms:**
- kubeadm upgrade apply returns error
- Control plane pods in CrashLoopBackOff
- Mixed component versions

**Impact:** HIGH - Control plane partially upgraded

**Detection:**
```bash
kubeadm upgrade plan
kubectl get pods -n kube-system -l tier=control-plane
```

**Mitigation:**
1. Check kubeadm logs for specific error
2. Retry the upgrade:
   ```bash
   kubeadm upgrade apply v1.29.1 --force
   ```
3. If still failing, investigate component logs
4. Last resort: restore from etcd snapshot

**Prevention:**
- Verify etcd health before upgrade
- Ensure disk space available
- Check certificate expiry

---

### F8: kubelet Fails to Start After Upgrade

**Symptoms:**
- Node shows NotReady
- kubelet service failed
- Pods not running on node

**Impact:** HIGH - Node non-functional

**Detection:**
```bash
systemctl status kubelet
journalctl -u kubelet -n 50
```

**Mitigation:**
1. Check logs for specific error
2. Common fixes:
   ```bash
   # Reload configuration
   systemctl daemon-reload
   systemctl restart kubelet
   
   # Regenerate kubelet config
   kubeadm upgrade node
   ```
3. If config issue:
   ```bash
   # Check kubelet config
   cat /var/lib/kubelet/config.yaml
   ```

**Prevention:**
- Verify kubeadm upgrade node completes
- Check kubelet config compatibility

---

## Workload Failures

### F9: Drain Blocked by PDB

**Symptoms:**
- kubectl drain hangs
- "Cannot evict pod" errors
- "would violate PodDisruptionBudget" messages

**Impact:** MEDIUM - Upgrade stalled on node

**Detection:**
```bash
kubectl get pdb -A
kubectl get pods -o wide | grep <node>
```

**Mitigation:**
1. Scale up affected deployment:
   ```bash
   kubectl scale deployment <name> --replicas=+1
   ```
2. Wait for new pod to become ready
3. Retry drain
4. Or temporarily modify PDB (document this!)

**Prevention:**
- Pre-check PDBs in preflight
- Ensure adequate replicas for all workloads
- Size cluster with upgrade overhead

---

### F10: Pods Fail to Reschedule

**Symptoms:**
- Pods stuck in Pending after drain
- "Insufficient" resource errors
- Node selector/affinity violations

**Impact:** HIGH - Service availability reduced

**Detection:**
```bash
kubectl get pods -A --field-selector status.phase=Pending
kubectl describe pod <pending-pod>
```

**Mitigation:**
1. Check describe output for scheduling failure reason
2. If resource issue:
   ```bash
   kubectl describe nodes | grep -A 10 "Allocated resources"
   ```
3. Temporarily reduce requests or add capacity
4. Check for node selectors blocking scheduling

**Prevention:**
- Maintain 20%+ spare cluster capacity
- Avoid strict node selectors
- Use pod topology spread constraints

---

### F11: Pods CrashLooping After Node Upgrade

**Symptoms:**
- Pods restart repeatedly
- Container exits with error
- Application errors in logs

**Impact:** VARIABLE - Depends on application

**Detection:**
```bash
kubectl get pods -A | grep -E 'CrashLoop|Error'
kubectl describe pod <pod>
kubectl logs <pod> --previous
```

**Mitigation:**
1. Check application logs for specific error
2. If kernel/container runtime issue:
   - May need to match container runtime version
3. If application issue:
   - Roll back affected deployment
4. If widespread:
   - Consider rolling back node

**Prevention:**
- Test in staging environment
- Check container runtime compatibility
- Review application release notes

---

## Resource Failures

### F12: Disk Space Exhausted

**Symptoms:**
- "No space left on device" errors
- Package installation fails
- Container creation fails

**Impact:** HIGH - Node cannot function

**Detection:**
```bash
df -h /
df -h /var/lib/docker
df -h /var/lib/containerd
```

**Mitigation:**
1. Clean up unused images:
   ```bash
   crictl rmi --prune
   docker system prune -a  # If using Docker
   ```
2. Clean apt cache:
   ```bash
   apt-get clean
   ```
3. Remove old logs:
   ```bash
   journalctl --vacuum-time=7d
   ```

**Prevention:**
- Monitor disk usage
- Set up automatic cleanup
- Preflight check for disk space

---

### F13: Memory Exhaustion

**Symptoms:**
- OOM kills
- Node becomes unresponsive
- kubelet/API server crashes

**Impact:** HIGH - Node may be unusable

**Detection:**
```bash
free -m
dmesg | grep -i oom
journalctl -k | grep -i "out of memory"
```

**Mitigation:**
1. Identify memory-hungry processes
2. Evict some pods:
   ```bash
   kubectl drain <node> --ignore-daemonsets --delete-emptydir-data
   ```
3. Add swap (emergency only)
4. Increase node memory

**Prevention:**
- Set resource limits on all pods
- Monitor memory usage
- Adequate node sizing

---

## External Service Failures

### F14: Container Registry Unavailable

**Symptoms:**
- "ImagePullBackOff" errors
- New pods cannot start
- Upgrade images fail to pull

**Impact:** MEDIUM - Cannot start new pods

**Detection:**
```bash
kubectl describe pod <pod> | grep -A 10 Events
crictl pull registry.k8s.io/kube-apiserver:v1.29.1
```

**Mitigation:**
1. Wait for registry recovery
2. Use local registry mirror
3. Pre-pull images on all nodes:
   ```bash
   kubeadm config images pull --kubernetes-version=1.29.1
   ```

**Prevention:**
- Local registry mirror
- Pre-pull images before maintenance window
- Configure imagePullPolicy: IfNotPresent

---

## Human Errors

### F15: Wrong Version Specified

**Symptoms:**
- Unexpected behavior after upgrade
- Version skew errors
- Incompatible components

**Impact:** VARIABLE

**Detection:**
```bash
kubectl version
kubeadm version
kubelet --version
```

**Mitigation:**
1. Verify actual vs intended version
2. If wrong version installed:
   - Upgrade again to correct version, OR
   - Rollback to previous version

**Prevention:**
- Double-check version in configuration
- Use version pinning
- Peer review before upgrade

---

### F16: Incomplete Pre-Checks

**Symptoms:**
- Issues discovered mid-upgrade
- Unexpected blockers
- Missing backups

**Impact:** VARIABLE

**Mitigation:**
1. Pause upgrade
2. Complete missing checks
3. Resume or rollback based on findings

**Prevention:**
- Use preconditions checklist
- Run preflight playbook
- Require sign-off before proceeding

---

## Failure Response Matrix

| Failure | Severity | Continue? | Rollback? | Wait? |
|---------|----------|-----------|-----------|-------|
| F1: SSH Lost | HIGH | No | Maybe | Yes (5min) |
| F2: API Unreachable | HIGH | No | Maybe | Yes (5min) |
| F3: CNI Failure | HIGH | No | Yes | No |
| F4: Repo Unavailable | MEDIUM | No | No | Yes |
| F5: Package Conflict | MEDIUM | No | No | No |
| F6: etcd Quorum Lost | CRITICAL | No | Yes | No |
| F7: kubeadm Fails | HIGH | Retry | Maybe | No |
| F8: kubelet Fails | HIGH | Fix | Maybe | No |
| F9: PDB Blocks Drain | MEDIUM | Fix | No | No |
| F10: Reschedule Fails | HIGH | Fix | No | Yes |
| F11: Pods CrashLoop | VARIABLE | Investigate | Maybe | No |
| F12: Disk Full | HIGH | Fix | No | No |
| F13: OOM | HIGH | Fix | Maybe | No |
| F14: Registry Down | MEDIUM | No | No | Yes |
| F15: Wrong Version | VARIABLE | Fix | Maybe | No |
| F16: Missing Checks | VARIABLE | Stop | Maybe | No |

