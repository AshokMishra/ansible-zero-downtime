# Appendix: Commands and Scripts

## Quick Reference

This appendix provides copy-paste ready commands for common operations during Kubernetes cluster upgrades.

## Cluster Information

### Version Information

```bash
# Kubernetes version
kubectl version

# Short version output
kubectl version --short 2>/dev/null || kubectl version

# Node versions
kubectl get nodes -o custom-columns=NAME:.metadata.name,VERSION:.status.nodeInfo.kubeletVersion

# kubeadm version
kubeadm version -o short

# kubelet version
kubelet --version
```

### Cluster Health

```bash
# Cluster info
kubectl cluster-info

# Component status (deprecated but still useful)
kubectl get cs

# API server health
kubectl get --raw /healthz

# API server readiness
kubectl get --raw /readyz

# Detailed API health
kubectl get --raw /healthz?verbose
```

### Node Information

```bash
# List all nodes
kubectl get nodes -o wide

# Node details
kubectl describe node <node-name>

# Node conditions
kubectl get nodes -o custom-columns=\
NAME:.metadata.name,\
READY:.status.conditions[?@.type==\"Ready\"].status,\
MEMORY:.status.conditions[?@.type==\"MemoryPressure\"].status,\
DISK:.status.conditions[?@.type==\"DiskPressure\"].status

# Node resource usage
kubectl top nodes

# Node labels
kubectl get nodes --show-labels
```

## Pre-Upgrade Commands

### Create etcd Snapshot

```bash
# On control plane node
ETCDCTL_API=3 etcdctl snapshot save /var/lib/etcd-backup/etcd-snapshot-$(date +%Y%m%d-%H%M%S).db \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/healthcheck-client.crt \
  --key=/etc/kubernetes/pki/etcd/healthcheck-client.key

# Verify snapshot
ETCDCTL_API=3 etcdutl snapshot status /var/lib/etcd-backup/etcd-snapshot-*.db
```

### Check Package Availability

```bash
# Update apt cache
apt-get update

# Check available kubeadm versions
apt-cache madison kubeadm

# Check specific version
apt-cache policy kubeadm | grep 1.29

# Verify all packages available
for pkg in kubeadm kubelet kubectl; do
  echo "=== $pkg ==="
  apt-cache policy $pkg | head -5
done
```

### PDB Status

```bash
# List all PDBs
kubectl get pdb -A

# Detailed PDB status
kubectl get pdb -A -o custom-columns=\
NAMESPACE:.metadata.namespace,\
NAME:.metadata.name,\
MIN:.spec.minAvailable,\
MAX:.spec.maxUnavailable,\
ALLOWED:.status.disruptionsAllowed,\
CURRENT:.status.currentHealthy,\
DESIRED:.status.desiredHealthy

# Find PDBs blocking disruption
kubectl get pdb -A -o json | \
  jq -r '.items[] | select(.status.disruptionsAllowed == 0) | "\(.metadata.namespace)/\(.metadata.name)"'
```

### Certificate Status

```bash
# Check certificate expiry
kubeadm certs check-expiration

# Certificate details
openssl x509 -in /etc/kubernetes/pki/apiserver.crt -noout -text | grep -A 2 Validity
```

## Control Plane Upgrade Commands

### First Control Plane Node

```bash
# Upgrade kubeadm
apt-mark unhold kubeadm
apt-get update
apt-get install -y kubeadm=1.29.1-1.1
apt-mark hold kubeadm

# Verify kubeadm version
kubeadm version

# Check upgrade plan
kubeadm upgrade plan

# Apply upgrade
kubeadm upgrade apply v1.29.1 --yes

# Upgrade kubelet and kubectl
apt-mark unhold kubelet kubectl
apt-get install -y kubelet=1.29.1-1.1 kubectl=1.29.1-1.1
apt-mark hold kubelet kubectl

# Restart kubelet
systemctl daemon-reload
systemctl restart kubelet
```

### Additional Control Plane Nodes

```bash
# Upgrade kubeadm
apt-mark unhold kubeadm
apt-get install -y kubeadm=1.29.1-1.1
apt-mark hold kubeadm

# Upgrade node configuration
kubeadm upgrade node

# Upgrade kubelet and kubectl
apt-mark unhold kubelet kubectl
apt-get install -y kubelet=1.29.1-1.1 kubectl=1.29.1-1.1
apt-mark hold kubelet kubectl

# Restart kubelet
systemctl daemon-reload
systemctl restart kubelet
```

## Worker Node Upgrade Commands

### Drain and Upgrade

```bash
# Cordon node (prevent new pods)
kubectl cordon <node-name>

# Drain node (evict pods)
kubectl drain <node-name> \
  --ignore-daemonsets \
  --delete-emptydir-data \
  --grace-period=60 \
  --timeout=300s

# SSH to node and upgrade packages
ssh <node-name>

# Upgrade packages
apt-mark unhold kubeadm kubelet kubectl
apt-get update
apt-get install -y kubeadm=1.29.1-1.1 kubelet=1.29.1-1.1 kubectl=1.29.1-1.1
apt-mark hold kubeadm kubelet kubectl

# Upgrade node configuration
kubeadm upgrade node

# Restart kubelet
systemctl daemon-reload
systemctl restart kubelet

# Exit and uncordon
exit
kubectl uncordon <node-name>
```

### Verify Worker

```bash
# Check node status
kubectl get node <node-name>

# Check node version
kubectl get node <node-name> -o jsonpath='{.status.nodeInfo.kubeletVersion}'

# Check pods on node
kubectl get pods -A -o wide --field-selector spec.nodeName=<node-name>
```

## Validation Commands

### Cluster Validation

```bash
# All nodes ready
kubectl get nodes

# All system pods running
kubectl get pods -n kube-system

# No pending pods
kubectl get pods -A --field-selector status.phase=Pending

# No failed pods
kubectl get pods -A --field-selector status.phase=Failed

# DNS resolution test
kubectl run dns-test --rm -it --restart=Never --image=busybox:1.35 \
  -- nslookup kubernetes.default

# API server health
curl -k https://localhost:6443/healthz
```

### etcd Validation

```bash
# etcd health
kubectl -n kube-system exec etcd-<node> -- \
  etcdctl endpoint health \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/healthcheck-client.crt \
  --key=/etc/kubernetes/pki/etcd/healthcheck-client.key

# etcd member list
kubectl -n kube-system exec etcd-<node> -- \
  etcdctl member list \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/healthcheck-client.crt \
  --key=/etc/kubernetes/pki/etcd/healthcheck-client.key

# etcd endpoint status
kubectl -n kube-system exec etcd-<node> -- \
  etcdctl endpoint status \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/healthcheck-client.crt \
  --key=/etc/kubernetes/pki/etcd/healthcheck-client.key \
  --write-out=table
```

### CNI Validation

```bash
# Calico pods
kubectl get pods -n kube-system -l k8s-app=calico-node

# Calico node status
kubectl exec -n kube-system calico-node-xxxxx -- calico-node -felix-live

# Network policy test
kubectl run test-1 --image=nginx --restart=Never
kubectl run test-2 --image=busybox --restart=Never -- sleep 3600
kubectl exec test-2 -- wget -qO- --timeout=5 test-1
kubectl delete pod test-1 test-2
```

## Rollback Commands

### Worker Rollback

```bash
# Cordon and drain
kubectl cordon <node-name>
kubectl drain <node-name> --ignore-daemonsets --delete-emptydir-data

# SSH and downgrade
ssh <node-name>
apt-mark unhold kubeadm kubelet kubectl
apt-get install -y --allow-downgrades \
  kubeadm=1.28.5-1.1 \
  kubelet=1.28.5-1.1 \
  kubectl=1.28.5-1.1
apt-mark hold kubeadm kubelet kubectl

# Restart
systemctl daemon-reload
systemctl restart kubelet

# Exit and uncordon
exit
kubectl uncordon <node-name>
```

### etcd Restore

```bash
# Stop kubelet
systemctl stop kubelet

# Backup current data
mv /var/lib/etcd /var/lib/etcd.broken.$(date +%s)

# Restore from snapshot
ETCDCTL_API=3 etcdutl snapshot restore /var/lib/etcd-backup/etcd-snapshot-XXXXXXXX.db \
  --data-dir=/var/lib/etcd \
  --name=<node-name> \
  --initial-cluster=<node1>=https://<ip1>:2380,<node2>=https://<ip2>:2380,<node3>=https://<ip3>:2380 \
  --initial-cluster-token=etcd-cluster-1 \
  --initial-advertise-peer-urls=https://<this-node-ip>:2380

# Fix permissions
chown -R etcd:etcd /var/lib/etcd

# Start kubelet
systemctl start kubelet
```

## Ansible Commands

### Playbook Execution

```bash
# Validate cluster
ansible-playbook -i ansible/inventory/hosts ansible/playbooks/validate-cluster.yml

# Upgrade control plane
ansible-playbook -i ansible/inventory/hosts ansible/playbooks/upgrade-control-plane.yml

# Upgrade workers
ansible-playbook -i ansible/inventory/hosts ansible/playbooks/upgrade-workers.yml

# Upgrade add-ons
ansible-playbook -i ansible/inventory/hosts ansible/playbooks/upgrade-addons.yml

# Rollback
ansible-playbook -i ansible/inventory/hosts ansible/playbooks/rollback.yml \
  --extra-vars "rollback_target_version=1.28.5"
```

### Common Options

```bash
# Dry run
ansible-playbook ... --check

# Limit to specific nodes
ansible-playbook ... --limit "worker1.example.com"

# Skip confirmation prompts
ansible-playbook ... --extra-vars "upgrade_require_confirmation=false"

# Verbose output
ansible-playbook ... -vvv

# Start at specific task
ansible-playbook ... --start-at-task="Upgrade kubelet"

# List tasks
ansible-playbook ... --list-tasks
```

## Troubleshooting Commands

### Log Collection

```bash
# kubelet logs
journalctl -u kubelet -n 100

# kubelet follow
journalctl -u kubelet -f

# Container runtime logs
journalctl -u containerd -n 100

# System logs
dmesg | tail -50

# Kubernetes events
kubectl get events -A --sort-by='.lastTimestamp' | tail -50
```

### Resource Issues

```bash
# Disk usage
df -h
du -sh /var/lib/containerd/*
du -sh /var/lib/kubelet/*

# Memory usage
free -m
ps aux --sort=-%mem | head -10

# Process list
ps aux | grep -E 'kube|etcd|containerd'
```

### Network Issues

```bash
# DNS test
nslookup kubernetes.default.svc.cluster.local

# Service endpoints
kubectl get endpoints -A

# Pod networking
kubectl exec <pod> -- ip addr
kubectl exec <pod> -- ip route
```

## One-Liners

### Quick Status Check

```bash
# All-in-one cluster status
echo "=== Nodes ===" && kubectl get nodes && \
echo "=== Control Plane ===" && kubectl get pods -n kube-system -l tier=control-plane && \
echo "=== System Pods ===" && kubectl get pods -n kube-system | grep -v Running && \
echo "=== PDBs ===" && kubectl get pdb -A
```

### Version Check All Nodes

```bash
# Check kubelet version on all nodes via kubectl
kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}: {.status.nodeInfo.kubeletVersion}{"\n"}{end}'
```

### Find Unhealthy Pods

```bash
# Pods not Running or Completed
kubectl get pods -A --no-headers | awk '$4 !~ /Running|Completed/ {print}'
```

### Recent Pod Restarts

```bash
# Pods with restarts in last hour
kubectl get pods -A -o json | \
  jq -r '.items[] | select(.status.containerStatuses[].restartCount > 0) | "\(.metadata.namespace)/\(.metadata.name): \(.status.containerStatuses[].restartCount) restarts"'
```

## Script: Full Pre-Upgrade Check

```bash
#!/bin/bash
echo "╔═══════════════════════════════════════════════════════════════════════╗"
echo "║                    PRE-UPGRADE CHECKLIST                              ║"
echo "╚═══════════════════════════════════════════════════════════════════════╝"

echo -e "\n[1/8] Cluster Version"
kubectl version --short 2>/dev/null || kubectl version

echo -e "\n[2/8] Node Status"
kubectl get nodes

echo -e "\n[3/8] Control Plane Pods"
kubectl get pods -n kube-system -l tier=control-plane

echo -e "\n[4/8] PDB Status"
kubectl get pdb -A

echo -e "\n[5/8] Unhealthy Pods"
UNHEALTHY=$(kubectl get pods -A --field-selector status.phase!=Running,status.phase!=Succeeded --no-headers 2>/dev/null | wc -l)
if [ "$UNHEALTHY" -eq 0 ]; then
  echo "All pods healthy"
else
  kubectl get pods -A --field-selector status.phase!=Running,status.phase!=Succeeded
fi

echo -e "\n[6/8] etcd Health"
kubectl -n kube-system exec etcd-$(kubectl get nodes -l node-role.kubernetes.io/control-plane -o jsonpath='{.items[0].metadata.name}') -- \
  etcdctl endpoint health \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/healthcheck-client.crt \
  --key=/etc/kubernetes/pki/etcd/healthcheck-client.key 2>/dev/null || echo "Could not check etcd"

echo -e "\n[7/8] Certificate Expiry"
kubeadm certs check-expiration 2>/dev/null | head -10 || echo "Run on control plane node"

echo -e "\n[8/8] Package Availability"
apt-cache madison kubeadm 2>/dev/null | head -3 || echo "Run on cluster node"

echo -e "\n╔═══════════════════════════════════════════════════════════════════════╗"
echo "║                    CHECKLIST COMPLETE                                 ║"
echo "╚═══════════════════════════════════════════════════════════════════════╝"
```

Save as `scripts/pre-check.sh` and run before upgrades.

