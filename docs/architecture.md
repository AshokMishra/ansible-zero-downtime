# Architecture Overview

## System Architecture

This document describes the architecture of the Kubernetes Zero-Downtime Upgrade Framework.

```
┌──────────────────────────────────────────────────────────────────────────────┐
│                        UPGRADE ORCHESTRATION LAYER                          │
├──────────────────────────────────────────────────────────────────────────────┤
│                                                                              │
│  ┌─────────────────┐  ┌─────────────────┐  ┌─────────────────┐              │
│  │   Ansible       │  │   Playbooks     │  │   Inventory     │              │
│  │   Controller    │──│                 │──│                 │              │
│  └─────────────────┘  └─────────────────┘  └─────────────────┘              │
│           │                                                                  │
│           ▼                                                                  │
│  ┌─────────────────────────────────────────────────────────────────┐        │
│  │                         ANSIBLE ROLES                           │        │
│  ├──────────────┬──────────────┬──────────────┬──────────────┬────┤        │
│  │  Preflight   │  Control     │  Worker      │  Add-on      │    │        │
│  │  Checks      │  Plane       │  Upgrade     │  Upgrade     │ .. │        │
│  └──────────────┴──────────────┴──────────────┴──────────────┴────┘        │
│                                                                              │
└──────────────────────────────────────────────────────────────────────────────┘
                                    │
                                    ▼
┌──────────────────────────────────────────────────────────────────────────────┐
│                          KUBERNETES CLUSTER                                  │
├──────────────────────────────────────────────────────────────────────────────┤
│                                                                              │
│  ┌─────────────────────────────────────────────────────────────────┐        │
│  │                      CONTROL PLANE                              │        │
│  │  ┌──────────────┐  ┌──────────────┐  ┌──────────────┐          │        │
│  │  │ CP Node 1    │  │ CP Node 2    │  │ CP Node 3    │          │        │
│  │  │ ┌──────────┐ │  │ ┌──────────┐ │  │ ┌──────────┐ │          │        │
│  │  │ │API Server│ │  │ │API Server│ │  │ │API Server│ │          │        │
│  │  │ │Controller│ │  │ │Controller│ │  │ │Controller│ │          │        │
│  │  │ │Scheduler │ │  │ │Scheduler │ │  │ │Scheduler │ │          │        │
│  │  │ │etcd      │ │  │ │etcd      │ │  │ │etcd      │ │          │        │
│  │  │ └──────────┘ │  │ └──────────┘ │  │ └──────────┘ │          │        │
│  │  └──────────────┘  └──────────────┘  └──────────────┘          │        │
│  └─────────────────────────────────────────────────────────────────┘        │
│                                                                              │
│  ┌─────────────────────────────────────────────────────────────────┐        │
│  │                       WORKER NODES                              │        │
│  │  ┌────────────┐  ┌────────────┐  ┌────────────┐  ┌────────────┐│        │
│  │  │ Worker 1   │  │ Worker 2   │  │ Worker 3   │  │ Worker N   ││        │
│  │  │ ┌────────┐ │  │ ┌────────┐ │  │ ┌────────┐ │  │ ┌────────┐ ││        │
│  │  │ │ Pods   │ │  │ │ Pods   │ │  │ │ Pods   │ │  │ │ Pods   │ ││        │
│  │  │ └────────┘ │  │ └────────┘ │  │ └────────┘ │  │ └────────┘ ││        │
│  │  └────────────┘  └────────────┘  └────────────┘  └────────────┘│        │
│  └─────────────────────────────────────────────────────────────────┘        │
│                                                                              │
└──────────────────────────────────────────────────────────────────────────────┘
```

## Component Description

### Orchestration Layer

| Component | Description |
|-----------|-------------|
| Ansible Controller | Machine running Ansible playbooks |
| Playbooks | Top-level orchestration scripts |
| Inventory | Cluster node definitions and variables |
| Roles | Modular, reusable upgrade logic |

### Ansible Roles

| Role | Purpose |
|------|---------|
| `k8s-preflight-checks` | Pre-upgrade validation |
| `k8s-control-plane-upgrade` | Control plane node upgrades |
| `k8s-worker-upgrade` | Worker node upgrades |
| `k8s-addon-upgrade` | Add-on component upgrades |
| `k8s-validation` | Post-upgrade health checks |
| `k8s-rollback` | Emergency rollback procedures |

## Upgrade Flow

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                           UPGRADE SEQUENCE                                  │
└─────────────────────────────────────────────────────────────────────────────┘

     START
       │
       ▼
┌──────────────────┐
│  Pre-Upgrade     │──── Creates etcd snapshot
│  Snapshot        │     Backs up cluster state
└────────┬─────────┘
         │
         ▼
┌──────────────────┐     Validates:
│  Preflight       │──── • Version skew
│  Checks          │     • Cluster health
│                  │     • PDB status
│                  │     • Resource availability
└────────┬─────────┘
         │
         ▼
┌──────────────────┐     For each control plane node (serial: 1):
│  Control Plane   │──── • Upgrade kubeadm
│  Upgrade         │     • Run kubeadm upgrade
│                  │     • Upgrade kubelet/kubectl
│                  │     • Validate node ready
└────────┬─────────┘
         │
         ▼
┌──────────────────┐     For each worker node (serial: 1):
│  Worker          │──── • Cordon node
│  Upgrade         │     • Drain pods (respect PDBs)
│                  │     • Upgrade packages
│                  │     • Restart kubelet
│                  │     • Uncordon node
└────────┬─────────┘
         │
         ▼
┌──────────────────┐     In order:
│  Add-on          │──── • CNI
│  Upgrade         │     • CoreDNS
│                  │     • CSI drivers
│                  │     • Ingress controllers
└────────┬─────────┘
         │
         ▼
┌──────────────────┐     Validates:
│  Final           │──── • All nodes ready
│  Validation      │     • All pods running
│                  │     • DNS working
│                  │     • Version consistency
└────────┬─────────┘
         │
         ▼
      COMPLETE
```

## Serial Execution Model

The framework enforces serial execution (one node at a time) to maintain availability:

```
Timeline ─────────────────────────────────────────────────────────────►

Control Plane:
  CP1: [====UPGRADE====]
  CP2:                   [====UPGRADE====]
  CP3:                                     [====UPGRADE====]

Workers:
  W1:                                                         [==UPGRADE==]
  W2:                                                                       [==UPGRADE==]
  W3:                                                                                     [==UPGRADE==]

Legend:
  [====] = Node being upgraded (unavailable for new scheduling)
  Other nodes continue serving traffic
```

## State Diagram

```
                    ┌─────────────┐
                    │   READY     │
                    │  (Normal)   │
                    └──────┬──────┘
                           │
                    ┌──────▼──────┐
                    │  PREFLIGHT  │
                    │   CHECKS    │
                    └──────┬──────┘
                           │
              ┌────────────┼────────────┐
              │                         │
       ┌──────▼──────┐           ┌──────▼──────┐
       │    PASS     │           │    FAIL     │
       └──────┬──────┘           └──────┬──────┘
              │                         │
       ┌──────▼──────┐           ┌──────▼──────┐
       │  UPGRADING  │           │   ABORTED   │
       └──────┬──────┘           └─────────────┘
              │
       ┌──────▼──────┐
       │  VALIDATING │
       └──────┬──────┘
              │
    ┌─────────┼─────────┐
    │                   │
┌───▼───┐         ┌─────▼─────┐
│ PASS  │         │   FAIL    │
└───┬───┘         └─────┬─────┘
    │                   │
┌───▼───┐         ┌─────▼─────┐
│COMPLETE│         │ ROLLBACK  │
└────────┘         └───────────┘
```

## Network Topology

```
                           ┌─────────────────┐
                           │  Load Balancer  │
                           │  (API Server)   │
                           └────────┬────────┘
                                    │
              ┌─────────────────────┼─────────────────────┐
              │                     │                     │
       ┌──────▼──────┐       ┌──────▼──────┐       ┌──────▼──────┐
       │  CP Node 1  │       │  CP Node 2  │       │  CP Node 3  │
       │  10.0.1.10  │       │  10.0.1.11  │       │  10.0.1.12  │
       └──────┬──────┘       └──────┬──────┘       └──────┬──────┘
              │                     │                     │
              └─────────────────────┼─────────────────────┘
                                    │
                            ┌───────▼───────┐
                            │ etcd Cluster  │
                            │  (Raft)       │
                            └───────────────┘

       ┌─────────────────────────────────────────────────────────┐
       │                    WORKER NODES                         │
       │  ┌────────┐  ┌────────┐  ┌────────┐  ┌────────┐        │
       │  │Worker 1│  │Worker 2│  │Worker 3│  │Worker N│        │
       │  │10.0.2.x│  │10.0.2.x│  │10.0.2.x│  │10.0.2.x│        │
       │  └────────┘  └────────┘  └────────┘  └────────┘        │
       └─────────────────────────────────────────────────────────┘
```

## File Structure

```
ansible-zero-downtime/
├── ansible/
│   ├── roles/
│   │   ├── k8s-preflight-checks/
│   │   │   ├── tasks/main.yml
│   │   │   ├── defaults/main.yml
│   │   │   └── meta/main.yml
│   │   ├── k8s-control-plane-upgrade/
│   │   │   ├── tasks/main.yml
│   │   │   ├── defaults/main.yml
│   │   │   └── meta/main.yml
│   │   ├── k8s-worker-upgrade/
│   │   │   ├── tasks/main.yml
│   │   │   ├── defaults/main.yml
│   │   │   └── meta/main.yml
│   │   ├── k8s-addon-upgrade/
│   │   │   ├── tasks/
│   │   │   │   ├── main.yml
│   │   │   │   ├── cni/calico.yml
│   │   │   │   ├── coredns.yml
│   │   │   │   ├── csi.yml
│   │   │   │   ├── metrics-server.yml
│   │   │   │   └── ingress/nginx.yml
│   │   │   ├── defaults/main.yml
│   │   │   └── meta/main.yml
│   │   ├── k8s-validation/
│   │   │   ├── tasks/main.yml
│   │   │   ├── defaults/main.yml
│   │   │   └── meta/main.yml
│   │   └── k8s-rollback/
│   │       ├── tasks/main.yml
│   │       ├── defaults/main.yml
│   │       └── meta/main.yml
│   ├── playbooks/
│   │   ├── upgrade-control-plane.yml
│   │   ├── upgrade-workers.yml
│   │   ├── upgrade-addons.yml
│   │   ├── validate-cluster.yml
│   │   └── rollback.yml
│   └── inventory/
│       ├── hosts.example
│       └── group_vars/
│           └── all.yml
├── scripts/
│   ├── safe-drain.sh
│   ├── pre-upgrade-snapshot.sh
│   └── health-check.sh
├── docs/
│   ├── architecture.md
│   ├── upgrade-philosophy.md
│   ├── zero-downtime-guarantees.md
│   └── ...
└── README.md
```

## Security Model

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                           SECURITY LAYERS                                   │
├─────────────────────────────────────────────────────────────────────────────┤
│                                                                             │
│  ┌─────────────────────────────────────────────────────────────────────┐   │
│  │  NETWORK LAYER                                                      │   │
│  │  • SSH key-based authentication                                     │   │
│  │  • Firewall rules limiting access                                   │   │
│  │  • VPN/bastion for remote access                                    │   │
│  └─────────────────────────────────────────────────────────────────────┘   │
│                                                                             │
│  ┌─────────────────────────────────────────────────────────────────────┐   │
│  │  AUTHENTICATION LAYER                                               │   │
│  │  • Kubernetes RBAC                                                  │   │
│  │  • kubeconfig with cluster-admin                                    │   │
│  │  • Certificate-based etcd access                                    │   │
│  └─────────────────────────────────────────────────────────────────────┘   │
│                                                                             │
│  ┌─────────────────────────────────────────────────────────────────────┐   │
│  │  PACKAGE SECURITY                                                   │   │
│  │  • GPG-signed packages                                              │   │
│  │  • Verified container images                                        │   │
│  │  • Pinned versions                                                  │   │
│  └─────────────────────────────────────────────────────────────────────┘   │
│                                                                             │
│  ┌─────────────────────────────────────────────────────────────────────┐   │
│  │  AUDIT LAYER                                                        │   │
│  │  • All operations logged                                            │   │
│  │  • Timestamps and user attribution                                  │   │
│  │  • Retention policies                                               │   │
│  └─────────────────────────────────────────────────────────────────────┘   │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘
```

