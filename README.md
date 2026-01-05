# Kubernetes Zero-Downtime Upgrade Framework

A production-grade, operator-safe framework for performing zero-downtime Kubernetes cluster upgrades on self-managed (kubeadm-based) clusters.

**Current Target Version: Kubernetes 1.32.0** (January 2026)

## Overview

This framework provides:
- **Serial node upgrades** with safety gates
- **PodDisruptionBudget awareness** for workload protection
- **Automated health validation** at each step
- **Explicit rollback procedures** for failure recovery
- **Comprehensive audit logging** for compliance
- **Human-in-the-loop checkpoints** for critical operations

## Quick Start

```bash
# 1. Configure inventory
cp ansible/inventory/hosts.example ansible/inventory/hosts
vim ansible/inventory/hosts

# 2. Set target version (default: 1.32.0)
vim ansible/inventory/group_vars/all.yml

# 3. Setup package repositories (required for new minor versions)
ansible-playbook -i ansible/inventory/hosts ansible/playbooks/setup-repositories.yml

# 4. Create etcd backup
./scripts/pre-upgrade-snapshot.sh

# 5. Run preflight checks
ansible-playbook -i ansible/inventory/hosts ansible/playbooks/validate-cluster.yml

# 6. Upgrade control plane (one node at a time)
ansible-playbook -i ansible/inventory/hosts ansible/playbooks/upgrade-control-plane.yml

# 7. Upgrade workers (serial execution)
ansible-playbook -i ansible/inventory/hosts ansible/playbooks/upgrade-workers.yml

# 8. Upgrade add-ons
ansible-playbook -i ansible/inventory/hosts ansible/playbooks/upgrade-addons.yml

# 9. Final validation
ansible-playbook -i ansible/inventory/hosts ansible/playbooks/validate-cluster.yml
```

## Directory Structure

```
├── ansible/
│   ├── ansible.cfg                   # Ansible configuration
│   ├── roles/
│   │   ├── k8s-preflight-checks/    # Pre-upgrade validation
│   │   ├── k8s-control-plane-upgrade/# Control plane upgrade
│   │   ├── k8s-worker-upgrade/       # Worker node upgrade
│   │   ├── k8s-addon-upgrade/        # Add-on upgrades (CNI, CoreDNS, etc.)
│   │   ├── k8s-validation/           # Cluster health validation
│   │   └── k8s-rollback/             # Rollback procedures
│   ├── playbooks/
│   │   ├── setup-repositories.yml    # Package repo setup
│   │   ├── upgrade-control-plane.yml
│   │   ├── upgrade-workers.yml
│   │   ├── upgrade-addons.yml
│   │   ├── validate-cluster.yml
│   │   └── rollback.yml
│   └── inventory/
│       ├── hosts.example
│       └── group_vars/
│           └── all.yml              # Version configuration
├── scripts/
│   ├── safe-drain.sh               # Node drain safety wrapper
│   ├── pre-upgrade-snapshot.sh     # Pre-upgrade snapshot hook
│   └── health-check.sh             # Post-upgrade health check
├── docs/
│   ├── architecture.md
│   ├── upgrade-philosophy.md
│   ├── zero-downtime-guarantees.md
│   ├── preconditions-checklist.md
│   ├── upgrade-runbook.md
│   ├── failure-modes.md
│   ├── rollback-playbook.md
│   ├── operational-best-practices.md
│   ├── security-considerations.md
│   └── appendix-commands.md
└── README.md
```

## Requirements

- Ansible 2.12+
- kubectl configured with cluster-admin access
- SSH access to all cluster nodes
- Kubernetes 1.24+ (source version)
- Ubuntu 20.04+ on all nodes

## Documentation

See the [docs/](docs/) directory for:
- [Architecture Overview](docs/architecture.md)
- [Upgrade Runbook](docs/upgrade-runbook.md)
- [Failure Modes & Mitigations](docs/failure-modes.md)
- [Rollback Procedures](docs/rollback-playbook.md)

## Safety Features

| Feature | Implementation |
|---------|----------------|
| Serial execution | `serial: 1` in all node playbooks |
| PDB validation | Pre-drain PDB check with abort on violation |
| Health gates | Cluster health validated before each node |
| Version skew | Maximum 1 minor version skip enforced |
| Quorum protection | etcd quorum validated before control plane changes |
| Graceful drain | Configurable drain timeout with delete-emptydir-data |
| Audit logging | All operations logged with timestamps |

## License

Apache 2.0

