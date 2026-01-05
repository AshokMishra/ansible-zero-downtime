# Operational Best Practices

## Overview

This document provides operational best practices for managing Kubernetes cluster upgrades in production environments.

## Planning and Preparation

### 1. Upgrade Cadence

**Recommendation:** Upgrade within 3 months of a new Kubernetes release.

```
Release Timeline Example:
─────────────────────────────────────────────────────────────────────────────────

Kubernetes 1.29 Release: December 2023
    │
    ├── Month 1: Evaluate release notes, test in dev
    ├── Month 2: Test in staging, prepare production plan
    ├── Month 3: Production upgrade
    │
    └── Stay within supported version window
```

**Why:**
- Security patches only available for supported versions
- 3 minor versions supported at any time
- Falling behind creates larger upgrade jumps

### 2. Change Management

**Always follow change management process:**

| Step | Description |
|------|-------------|
| 1. Change Request | Document scope, impact, rollback plan |
| 2. Review | Peer review of upgrade plan |
| 3. Approval | Obtain required sign-offs |
| 4. Communication | Notify stakeholders |
| 5. Execution | Perform during maintenance window |
| 6. Verification | Validate success |
| 7. Closure | Document outcome |

### 3. Maintenance Windows

**Best practices for maintenance windows:**

- Schedule during lowest traffic periods
- Allow sufficient time (plan for 2x expected duration)
- Have rollback window available
- Avoid adjacent to other changes

```
Example Schedule:
───────────────────────────────────────────────────────────────────
Maintenance Window: Saturday 02:00 - 08:00 UTC
Expected Duration: 3 hours
Buffer Time: 3 hours for issues/rollback
On-Call: Primary + Secondary engineer
Communication: Posted 48h in advance
───────────────────────────────────────────────────────────────────
```

## Pre-Upgrade Best Practices

### 1. Staging First

**Always upgrade staging before production:**

```
Upgrade Pipeline:
──────────────────────────────────────────────────────────────────

  Development    Staging       Production
  ───────────    ───────       ──────────
       │             │              │
       ▼             │              │
  [Upgrade Dev]      │              │
       │             │              │
       ├──── Wait 24h ────┐         │
       │                  ▼         │
       │           [Upgrade Staging]│
       │                  │         │
       │                  ├── Wait 48h+ ─┐
       │                  │              ▼
       │                  │      [Upgrade Production]
       │                  │              │
──────────────────────────────────────────────────────────────────
```

### 2. Pre-Upgrade Testing

**Test these scenarios in staging:**

- [ ] Normal upgrade path completes
- [ ] Node drain respects PDBs
- [ ] Rollback procedure works
- [ ] Application health post-upgrade
- [ ] Add-on compatibility verified

### 3. Backups

**Always before upgrading:**

```bash
# 1. Create etcd snapshot
./scripts/pre-upgrade-snapshot.sh --verify

# 2. Backup Kubernetes resources (optional but recommended)
kubectl get all -A -o yaml > cluster-backup-$(date +%Y%m%d).yaml

# 3. Backup persistent volumes if critical
velero backup create pre-upgrade-$(date +%Y%m%d)
```

### 4. Documentation Check

- [ ] Review Kubernetes release notes
- [ ] Check for deprecated APIs
- [ ] Verify add-on compatibility
- [ ] Update runbook for version-specific changes

## During Upgrade Best Practices

### 1. Monitoring

**Active monitoring during upgrades:**

```bash
# Terminal 1: Node status
watch -n 5 kubectl get nodes

# Terminal 2: Pod status
watch -n 5 "kubectl get pods -A | grep -v Running | grep -v Completed"

# Terminal 3: Events
kubectl get events -A --watch

# Terminal 4: Metrics (if available)
# Open Grafana dashboard for cluster health
```

### 2. Communication

**Regular status updates:**

```
Update Schedule:
- Start: "Upgrade starting on [cluster]"
- Per Node: "Node [X] of [Y] complete"
- Issue: "Issue encountered, investigating..."
- Complete: "Upgrade complete, validating..."
- Final: "Upgrade verified successful"
```

### 3. Pause Points

**Use pause points at critical stages:**

```yaml
# Configuration
upgrade_require_confirmation: true

# This forces manual confirmation at:
# - Before each control plane node
# - Before each worker node
# - Before add-on upgrades
```

**When to pause:**
- After first control plane node
- After first worker node
- If any issues observed
- If SLO metrics degrade

### 4. SLO Monitoring

**Define abort criteria before upgrade:**

| Metric | Normal | Warning | Abort |
|--------|--------|---------|-------|
| Error Rate | < 0.1% | < 1% | > 1% |
| Latency p99 | < 200ms | < 500ms | > 1s |
| Pod Restarts | < 5/min | < 10/min | > 20/min |
| Node NotReady | 0 | 1 | > 1 |

## Post-Upgrade Best Practices

### 1. Validation

**Run comprehensive validation:**

```bash
# Full cluster validation
ansible-playbook -i ansible/inventory/hosts \
  ansible/playbooks/validate-cluster.yml

# Health check script
./scripts/health-check.sh

# Application-specific tests
./run-smoke-tests.sh
```

### 2. Bake Time

**Allow stabilization period:**

```
Post-Upgrade Timeline:
──────────────────────────────────────────────────────────────────

  Complete                    1 Hour            24 Hours
     │                           │                  │
     ▼                           ▼                  ▼
  [Upgrade Done]          [Close Ticket]    [Remove Rollback]
     │                           │                  │
     ├── Active monitoring ──────┤                  │
     │                           │                  │
     ├── Rollback available ─────┴──────────────────┤
     │                                              │
──────────────────────────────────────────────────────────────────
```

### 3. Documentation Update

**Update after every upgrade:**

- [ ] Cluster version documentation
- [ ] Runbook revision if needed
- [ ] Known issues from this upgrade
- [ ] Timing actuals vs estimates

### 4. Cleanup

```bash
# Clean up old package versions
apt-get autoremove

# Clean up old etcd snapshots (keep last 3)
ls -t /var/lib/etcd-backup/*.db | tail -n +4 | xargs rm -f

# Update hold status on packages
apt-mark hold kubeadm kubelet kubectl
```

## Workload Best Practices

### 1. High Availability Configuration

**Ensure workloads are upgrade-safe:**

```yaml
apiVersion: apps/v1
kind: Deployment
spec:
  replicas: 3  # Multiple replicas
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxUnavailable: 1
      maxSurge: 1
  template:
    spec:
      # Spread across nodes
      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: DoNotSchedule
          labelSelector:
            matchLabels:
              app: my-app
      # Anti-affinity
      affinity:
        podAntiAffinity:
          preferredDuringSchedulingIgnoredDuringExecution:
            - weight: 100
              podAffinityTerm:
                labelSelector:
                  matchLabels:
                    app: my-app
                topologyKey: kubernetes.io/hostname
```

### 2. PodDisruptionBudgets

**Every production workload should have a PDB:**

```yaml
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: my-app-pdb
spec:
  # Option 1: Minimum available
  minAvailable: 2
  # Option 2: Maximum unavailable
  # maxUnavailable: 1
  selector:
    matchLabels:
      app: my-app
```

### 3. Graceful Shutdown

**Configure proper shutdown behavior:**

```yaml
apiVersion: apps/v1
kind: Deployment
spec:
  template:
    spec:
      terminationGracePeriodSeconds: 60
      containers:
        - name: app
          lifecycle:
            preStop:
              exec:
                command:
                  - /bin/sh
                  - -c
                  - |
                    # Signal application to stop accepting new requests
                    kill -SIGTERM $(pidof app)
                    # Wait for in-flight requests to complete
                    sleep 30
```

### 4. Readiness Probes

**Accurate readiness probes prevent traffic to unhealthy pods:**

```yaml
readinessProbe:
  httpGet:
    path: /healthz
    port: 8080
  initialDelaySeconds: 5
  periodSeconds: 5
  failureThreshold: 3
  successThreshold: 1
```

## Security Best Practices

### 1. Access Control

**Limit who can perform upgrades:**

```yaml
# RBAC for upgrade operations
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: cluster-upgrade-operator
rules:
  - apiGroups: [""]
    resources: ["nodes"]
    verbs: ["get", "list", "patch", "update"]
  - apiGroups: [""]
    resources: ["pods/eviction"]
    verbs: ["create"]
```

### 2. Audit Trail

**Maintain audit logs:**

```bash
# All upgrade operations are logged
tail -f /var/log/k8s-upgrade/upgrade.log

# Example log entries:
# 2024-01-15T10:30:00Z | PLAYBOOK_START | type=control-plane | target=1.29.1
# 2024-01-15T10:45:00Z | CP_UPGRADE_SUCCESS | node=cp1 | version=v1.29.1
```

### 3. Package Verification

```yaml
# Configuration
security_verify_packages: true

# Verifies GPG signatures on packages
```

## Troubleshooting Best Practices

### 1. Log Collection

**Know where to find logs:**

| Component | Log Location |
|-----------|--------------|
| kubelet | `journalctl -u kubelet` |
| Container runtime | `journalctl -u containerd` |
| API Server | `kubectl logs -n kube-system kube-apiserver-*` |
| etcd | `kubectl logs -n kube-system etcd-*` |
| Ansible | Check terminal output, ~/.ansible.log |

### 2. Common Commands

```bash
# Node issues
kubectl describe node <node>
kubectl get events --field-selector involvedObject.name=<node>

# Pod issues  
kubectl describe pod <pod>
kubectl logs <pod> --previous

# Cluster issues
kubectl cluster-info dump

# etcd issues
etcdctl endpoint status
etcdctl endpoint health
```

### 3. Escalation Path

**Define clear escalation:**

```
Level 1: On-call engineer (0-15 min)
    └── Basic troubleshooting
    └── Standard rollback procedures

Level 2: Platform team lead (15-30 min)
    └── Complex troubleshooting
    └── Decision on rollback

Level 3: Architecture/SRE lead (30-60 min)
    └── Major incidents
    └── Disaster recovery

Level 4: Vendor support (as needed)
    └── Kubernetes upstream issues
    └── Infrastructure provider issues
```

## Summary Checklist

### Before Upgrade
- [ ] Staging tested
- [ ] Backups verified
- [ ] Change approved
- [ ] Communication sent
- [ ] Rollback plan ready

### During Upgrade
- [ ] Monitoring active
- [ ] Communication ongoing
- [ ] SLOs tracked
- [ ] Pause points observed

### After Upgrade
- [ ] Validation complete
- [ ] Documentation updated
- [ ] Bake time observed
- [ ] Cleanup done
- [ ] Post-mortem if issues

