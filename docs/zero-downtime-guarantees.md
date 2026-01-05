# Zero-Downtime Guarantees

## Definition

**Zero-downtime** in the context of this framework means:

1. **No dropped user traffic** - Existing connections complete gracefully
2. **No service unavailability** - At least one replica serves each workload
3. **Graceful pod termination** - Pods receive SIGTERM and shutdown cleanly
4. **Continuous API availability** - kubectl commands work throughout

## How Zero-Downtime is Achieved

### 1. Serial Node Execution

```yaml
# All playbooks use serial: 1
serial: 1
```

This ensures only one node is upgraded at any time. Other nodes continue serving traffic.

```
Timeline ───────────────────────────────────────────────────────────────►

Node 1: [═══UPGRADING═══]
Node 2:                   [═══UPGRADING═══]
Node 3:                                     [═══UPGRADING═══]
Node 4:                                                       [═══UPGRADING═══]

Capacity: ████████████████████████████████████████████████████████████████
          100%     75%        75%        75%        75%        75%    100%

At any point: At least 75% of nodes available
```

### 2. PodDisruptionBudget Enforcement

PDBs are validated **before** any drain operation:

```yaml
# Example PDB
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: my-app-pdb
spec:
  minAvailable: 2
  selector:
    matchLabels:
      app: my-app
```

The framework:
1. Checks all PDBs in the cluster
2. Calculates if drain would violate any PDB
3. Aborts with clear error if violation would occur

```
Pre-drain Check:

PDB: my-app-pdb
  Min Available: 2
  Current Healthy: 3
  Disruptions Allowed: 1
  
  ✓ Drain allowed - won't violate PDB
```

### 3. Graceful Pod Termination

The drain process respects pod lifecycle:

```
┌──────────────────────────────────────────────────────────────────────────┐
│                    POD TERMINATION SEQUENCE                              │
├──────────────────────────────────────────────────────────────────────────┤
│                                                                          │
│  1. kubectl drain issues eviction                                        │
│     │                                                                    │
│  2. Pod receives SIGTERM                                                 │
│     │                                                                    │
│  3. preStop hook executes (if defined)                                   │
│     │                                                                    │
│  4. Pod removed from Service endpoints                                   │
│     │                                                                    │
│  5. In-flight requests complete                                          │
│     │                                                                    │
│  6. Application performs graceful shutdown                               │
│     │                                                                    │
│  7. Grace period expires → SIGKILL (if needed)                           │
│     │                                                                    │
│  8. Pod terminated                                                       │
│                                                                          │
└──────────────────────────────────────────────────────────────────────────┘
```

Configuration:
```yaml
# Default: 60 seconds grace period
drain_grace_period: 60

# Configurable per upgrade
--extra-vars "drain_grace_period=120"
```

### 4. Service Continuity

Kubernetes Services automatically route around draining pods:

```
Before Drain:
┌─────────────────────────────────────────────────────────────────┐
│  Service: my-app                                                │
│  Endpoints:                                                     │
│    - pod-1 (worker-1) ✓                                        │
│    - pod-2 (worker-2) ✓                                        │
│    - pod-3 (worker-3) ✓                                        │
└─────────────────────────────────────────────────────────────────┘

During Drain of worker-1:
┌─────────────────────────────────────────────────────────────────┐
│  Service: my-app                                                │
│  Endpoints:                                                     │
│    - pod-1 (worker-1) ✗ (removed from endpoints)               │
│    - pod-2 (worker-2) ✓                                        │
│    - pod-3 (worker-3) ✓                                        │
│    - pod-4 (worker-3) ✓ (rescheduled, now ready)               │
└─────────────────────────────────────────────────────────────────┘

Traffic continues to flow to remaining pods
```

### 5. Control Plane High Availability

With 3+ control plane nodes, upgrading maintains quorum:

```
etcd Quorum with 3 nodes: Need 2 to function

Before:  CP1(v1.31) + CP2(v1.31) + CP3(v1.31) = 3/3 healthy
During:  CP1(upgrading) + CP2(v1.31) + CP3(v1.31) = 2/3 healthy ✓
After:   CP1(v1.32) + CP2(v1.31) + CP3(v1.31) = 3/3 healthy

API Server: Load balancer routes to healthy nodes
```

### 6. Load Balancer Health Checks

API server load balancer detects node upgrades:

```
Load Balancer Configuration:
  Health check: GET /healthz
  Interval: 5 seconds
  Unhealthy threshold: 2
  
  CP1: [unhealthy during upgrade] → removed from rotation
  CP2: [healthy] → receives traffic
  CP3: [healthy] → receives traffic
```

## Verification Methods

### Pre-Upgrade Verification

```bash
# Check PDB status
kubectl get pdb -A

# Expected: disruptionsAllowed > 0 for all PDBs

# Check node capacity
kubectl get nodes
kubectl describe nodes | grep -A 5 "Allocated resources"

# Check deployment replicas
kubectl get deployments -A
```

### During Upgrade Monitoring

```bash
# Watch node status
watch kubectl get nodes

# Monitor pod evictions
kubectl get events --watch

# Check service endpoints
kubectl get endpoints my-service -w
```

### Post-Upgrade Verification

```bash
# Verify no dropped connections (run during upgrade)
# Use application-level metrics or:
kubectl logs -l app=my-app | grep -i error

# Check pod restarts
kubectl get pods -A | awk '$4 > 0'

# Validate all pods running
kubectl get pods -A --field-selector status.phase!=Running,status.phase!=Succeeded
```

## Requirements for Zero-Downtime

### Application Requirements

| Requirement | Reason |
|-------------|--------|
| Multiple replicas | Single replica = unavoidable downtime |
| Proper readiness probes | Prevent traffic to unready pods |
| Graceful shutdown handling | Complete in-flight requests |
| PodDisruptionBudget | Protect minimum availability |
| Anti-affinity rules | Spread across nodes |

Example proper deployment:
```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: my-app
spec:
  replicas: 3  # Multiple replicas
  selector:
    matchLabels:
      app: my-app
  template:
    metadata:
      labels:
        app: my-app
    spec:
      affinity:
        podAntiAffinity:  # Spread across nodes
          requiredDuringSchedulingIgnoredDuringExecution:
          - labelSelector:
              matchLabels:
                app: my-app
            topologyKey: kubernetes.io/hostname
      containers:
      - name: app
        image: my-app:v1
        readinessProbe:  # Proper readiness check
          httpGet:
            path: /health
            port: 8080
          initialDelaySeconds: 5
          periodSeconds: 5
        lifecycle:
          preStop:  # Graceful shutdown
            exec:
              command: ["/bin/sh", "-c", "sleep 10"]
---
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: my-app-pdb
spec:
  minAvailable: 2  # Always keep 2 running
  selector:
    matchLabels:
      app: my-app
```

### Infrastructure Requirements

| Requirement | Reason |
|-------------|--------|
| ≥3 control plane nodes | Maintain etcd quorum |
| Load balancer for API | Route around unhealthy nodes |
| Sufficient spare capacity | Allow pod rescheduling |
| Network connectivity | All nodes reachable |

### Operational Requirements

| Requirement | Reason |
|-------------|--------|
| Recent etcd backup | Rollback capability |
| Maintenance window | Controlled environment |
| Monitoring active | Detect issues quickly |
| On-call available | Respond to problems |

## Scenarios Where Zero-Downtime Cannot Be Guaranteed

### 1. Single Replica Workloads

```
Deployment with replicas: 1

Before drain: 1 pod running
During drain: 0 pods (unavoidable gap)
After rescheduling: 1 pod running

Solution: Scale to ≥2 replicas before upgrade
```

### 2. Missing PodDisruptionBudgets

```
Without PDB:
  - Drain can evict all pods simultaneously
  - No protection for minimum availability

Solution: Create PDBs for critical workloads
```

### 3. No Readiness Probes

```
Without readiness probe:
  - Pod marked "Ready" immediately
  - Traffic sent before app actually ready
  - User sees errors

Solution: Implement proper readiness probes
```

### 4. Node-Local Storage

```
Pod with local PV:
  - Cannot be rescheduled to another node
  - Data bound to specific node
  
Solution: 
  - Use replicated storage
  - Or accept brief unavailability
```

### 5. DaemonSets

```
DaemonSet pods:
  - Run on every node
  - Restarted in-place during upgrade
  - Brief gap during restart

Solution:
  - Accept ~30s gap per node
  - Or use rollout strategies
```

## Metrics and SLOs

### Key Metrics During Upgrade

| Metric | Threshold | Action if Exceeded |
|--------|-----------|-------------------|
| Error rate | > 1% increase | Pause and investigate |
| Latency p99 | > 2x baseline | Pause and investigate |
| Pod restarts | > 5 per minute | Pause and investigate |
| API latency | > 5s | Pause and investigate |

### SLO Monitoring

```bash
# Example: Monitor HTTP error rate during upgrade
# If error rate exceeds threshold, abort upgrade

# Using Prometheus query
increase(http_requests_total{status=~"5.."}[1m]) / 
increase(http_requests_total[1m]) > 0.01
```

## Summary

| Guarantee | Mechanism |
|-----------|-----------|
| No dropped traffic | Graceful drain, endpoint removal |
| Service availability | PDB enforcement, multiple replicas |
| Graceful shutdown | Configurable grace period |
| API availability | HA control plane, load balancing |
| Rollback capability | etcd snapshots, package pinning |

