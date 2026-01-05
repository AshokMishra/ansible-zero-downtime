# Upgrade Philosophy

## Core Principles

This framework is built on fundamental principles derived from years of production operations experience and industry best practices.

### 1. Safety First

**Every upgrade step must be reversible.**

The framework prioritizes safety over speed. An upgrade that takes 4 hours but completes successfully is infinitely better than one that takes 30 minutes but leaves the cluster in an unknown state.

Key safety mechanisms:
- Pre-upgrade snapshots for rollback capability
- Comprehensive health checks at each stage
- Human-in-the-loop confirmations for critical operations
- Automatic abort on SLO violations

### 2. Incremental Progress

**Upgrade one component at a time, validate, then proceed.**

```
Traditional Approach (Risky):
┌─────────────────────────────────────────────────────────────────┐
│  Upgrade ALL nodes simultaneously                               │
│  ├── High risk of total failure                                 │
│  ├── No rollback path if failure occurs mid-way                 │
│  └── Difficult to identify root cause of issues                 │
└─────────────────────────────────────────────────────────────────┘

Our Approach (Safe):
┌─────────────────────────────────────────────────────────────────┐
│  Node 1: Upgrade → Validate → ✓                                 │
│  Node 2: Upgrade → Validate → ✓                                 │
│  Node 3: Upgrade → Validate → ✓                                 │
│  ...                                                            │
│  ├── Failure isolated to single node                            │
│  ├── Clear rollback path                                        │
│  └── Easy root cause identification                             │
└─────────────────────────────────────────────────────────────────┘
```

### 3. Respect Workload Guarantees

**PodDisruptionBudgets exist for a reason. Honor them.**

The framework treats PDBs as hard constraints, not suggestions:
- Pre-drain PDB validation
- Abort if disruption would violate PDB
- Clear error messages explaining the conflict
- Options to proceed only with explicit override

### 4. Observability

**If you can't measure it, you can't manage it.**

Every operation is:
- Logged with timestamps
- Attributed to the execution context
- Queryable for post-mortem analysis
- Retained according to compliance requirements

### 5. Idempotency

**Running the same operation twice produces the same result.**

The framework is designed for safe re-runs:
- Already-upgraded nodes are detected and skipped
- Partial failures can be resumed
- State is validated before each operation

## Upgrade Strategy

### Control Plane Strategy

The control plane upgrade follows kubeadm's recommended procedure:

```
┌─────────────────────────────────────────────────────────────────┐
│                 CONTROL PLANE UPGRADE ORDER                     │
├─────────────────────────────────────────────────────────────────┤
│                                                                 │
│  1. First Control Plane Node (Primary)                         │
│     ├── kubeadm upgrade apply v1.X.Y                           │
│     ├── This updates cluster-wide resources                    │
│     └── Must complete before other CP nodes                    │
│                                                                 │
│  2. Second Control Plane Node                                  │
│     ├── kubeadm upgrade node                                   │
│     └── Joins at new version                                   │
│                                                                 │
│  3. Third Control Plane Node                                   │
│     ├── kubeadm upgrade node                                   │
│     └── Joins at new version                                   │
│                                                                 │
│  ✓ Cluster control plane now at v1.X.Y                         │
│                                                                 │
└─────────────────────────────────────────────────────────────────┘
```

Key considerations:
- **etcd quorum**: With 3 nodes, we can lose 1 during upgrade
- **API availability**: Load balancer distributes across healthy nodes
- **Certificate renewal**: Automatic during kubeadm upgrade

### Worker Strategy

Workers follow the drain-upgrade-uncordon pattern:

```
┌─────────────────────────────────────────────────────────────────┐
│                    WORKER UPGRADE PATTERN                       │
├─────────────────────────────────────────────────────────────────┤
│                                                                 │
│  ┌─────────┐   ┌─────────┐   ┌─────────┐   ┌─────────┐        │
│  │ CORDON  │ → │  DRAIN  │ → │ UPGRADE │ → │UNCORDON │        │
│  └─────────┘   └─────────┘   └─────────┘   └─────────┘        │
│       │             │             │             │              │
│       ▼             ▼             ▼             ▼              │
│   Prevent       Graceful      Install       Resume             │
│   new pod       pod           new           scheduling         │
│   scheduling    eviction      packages                         │
│                                                                 │
└─────────────────────────────────────────────────────────────────┘
```

### Version Skew Policy

Kubernetes enforces version skew policies:

| Component | Allowed Skew |
|-----------|--------------|
| kube-apiserver | Same minor version |
| kube-controller-manager | ±1 minor vs apiserver |
| kube-scheduler | ±1 minor vs apiserver |
| kubelet | -2 to 0 minor vs apiserver |
| kubectl | ±1 minor vs apiserver |

This framework enforces:
- Maximum 1 minor version jump per upgrade
- All control plane nodes upgraded before workers
- Version validation before and after each step

## Decision Tree

```
                              START
                                │
                                ▼
                    ┌─────────────────────┐
                    │ Is cluster healthy? │
                    └──────────┬──────────┘
                               │
               ┌───────────────┴───────────────┐
               │                               │
              YES                              NO
               │                               │
               ▼                               ▼
    ┌─────────────────────┐         ┌─────────────────────┐
    │ Pre-upgrade snapshot│         │ Fix cluster first   │
    └──────────┬──────────┘         └─────────────────────┘
               │
               ▼
    ┌─────────────────────┐
    │ Target version      │
    │ available?          │
    └──────────┬──────────┘
               │
       ┌───────┴───────┐
       │               │
      YES              NO
       │               │
       ▼               ▼
    ┌────────┐    ┌─────────────────┐
    │Proceed │    │Update repos     │
    └────┬───┘    └─────────────────┘
         │
         ▼
    ┌─────────────────────┐
    │ PDBs allow          │
    │ disruption?         │
    └──────────┬──────────┘
               │
       ┌───────┴───────┐
       │               │
      YES              NO
       │               │
       ▼               ▼
    ┌────────┐    ┌─────────────────┐
    │Proceed │    │Scale up or      │
    └────┬───┘    │modify PDBs      │
         │        └─────────────────┘
         ▼
    ┌─────────────────────┐
    │ Maintenance window? │
    └──────────┬──────────┘
               │
       ┌───────┴───────┐
       │               │
      YES              NO
       │               │
       ▼               ▼
    ┌────────┐    ┌─────────────────┐
    │UPGRADE │    │Schedule for     │
    └────────┘    │later            │
                  └─────────────────┘
```

## Failure Handling Philosophy

### Fail Fast, Fail Safe

When an error occurs:
1. **Stop immediately** - Don't continue and make things worse
2. **Preserve state** - Don't try to "clean up" and lose evidence
3. **Log everything** - Capture all context for investigation
4. **Notify operators** - Alert on-call personnel if configured
5. **Provide guidance** - Clear error messages with remediation steps

### Blast Radius Containment

Every failure mode is analyzed for blast radius:

| Failure Point | Blast Radius | Mitigation |
|---------------|--------------|------------|
| Single worker upgrade fails | 1 node | Uncordon and continue |
| Control plane node fails | 1 node | etcd quorum maintained |
| etcd corruption | Cluster | Restore from snapshot |
| Package repo unavailable | Upgrade blocked | Graceful abort |
| Network partition | Variable | Serial execution limits |

## When NOT to Upgrade

The framework includes explicit guards against dangerous upgrades:

1. **Skip version not allowed**
   - Cannot jump from 1.27 to 1.29
   - Must upgrade through 1.28 first

2. **Cluster unhealthy**
   - NotReady nodes
   - etcd quorum issues
   - Pending critical pods

3. **PDBs blocking**
   - Would violate availability guarantees
   - Workloads not scaled appropriately

4. **No backup available**
   - etcd snapshot required for rollback
   - Warning issued if missing

5. **Resource constraints**
   - Disk space < 85%
   - Memory too low

## Testing Philosophy

### Pre-Production Validation

Before any production upgrade:
1. **Stage environment** - Identical to production
2. **Workload simulation** - Representative traffic
3. **Failure injection** - Test rollback procedures
4. **Timing measurement** - Understand duration

### Production Safeguards

During production upgrades:
1. **Monitoring dashboards** - Watch key metrics
2. **SLO tracking** - Abort on violation
3. **Communication plan** - Stakeholder updates
4. **Rollback triggers** - Clear criteria

## Summary

| Principle | Implementation |
|-----------|----------------|
| Safety First | Snapshots, health checks, confirmations |
| Incremental | Serial execution, validation gates |
| Respect PDBs | Pre-drain validation, abort on violation |
| Observability | Comprehensive logging, audit trail |
| Idempotency | State detection, safe re-runs |

