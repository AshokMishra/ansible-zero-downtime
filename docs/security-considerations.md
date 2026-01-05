# Security Considerations

## Overview

This document outlines security considerations for Kubernetes cluster upgrades, including access controls, audit requirements, and security best practices.

## Access Control

### 1. Ansible Controller Security

The Ansible controller is a privileged system with access to all cluster nodes.

**Requirements:**
- [ ] Dedicated hardened system
- [ ] Limited user access
- [ ] SSH key management
- [ ] Audit logging enabled

**SSH Key Management:**

```bash
# Use dedicated SSH key for cluster operations
# Store in secure location (e.g., hardware token, vault)

# Key should have:
# - Strong encryption (ED25519 or RSA 4096)
# - Passphrase protection
# - Limited distribution

# Example key generation
ssh-keygen -t ed25519 -C "k8s-upgrade@example.com" -f ~/.ssh/k8s-cluster
```

**Ansible Vault for Secrets:**

```bash
# Encrypt sensitive variables
ansible-vault encrypt ansible/inventory/group_vars/secrets.yml

# Use during playbook execution
ansible-playbook --ask-vault-pass playbooks/upgrade-control-plane.yml

# Or use vault password file (protect this file!)
ansible-playbook --vault-password-file=.vault_pass playbooks/upgrade-control-plane.yml
```

### 2. Node Access Security

**Principle of Least Privilege:**

```bash
# Ansible user should have:
# - sudo access (required for package installation)
# - No interactive login (service account)
# - Restricted shell (optional)

# Example sudoers configuration
# /etc/sudoers.d/ansible
ansible ALL=(ALL) NOPASSWD: ALL
```

**SSH Configuration:**

```bash
# /etc/ssh/sshd_config on nodes
PermitRootLogin no
PasswordAuthentication no
PubkeyAuthentication yes
AllowUsers ansible ubuntu admin
MaxAuthTries 3
```

### 3. Kubernetes RBAC

**Upgrade operations require cluster-admin privileges:**

```yaml
# Verify RBAC permissions
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: upgrade-operator
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: cluster-admin
subjects:
  - kind: User
    name: upgrade-operator
    apiGroup: rbac.authorization.k8s.io
```

**Dedicated Service Account (optional):**

```yaml
# Create service account for automated upgrades
apiVersion: v1
kind: ServiceAccount
metadata:
  name: upgrade-sa
  namespace: kube-system
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: upgrade-sa-binding
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: cluster-admin
subjects:
  - kind: ServiceAccount
    name: upgrade-sa
    namespace: kube-system
```

## Package Security

### 1. Repository Authentication

**Verify Kubernetes apt repository:**

```bash
# Add Kubernetes repository with GPG key
curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.32/deb/Release.key | \
  sudo gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg

# Verify GPG key fingerprint
gpg --show-keys /etc/apt/keyrings/kubernetes-apt-keyring.gpg

# Configure apt to use signed packages
echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.32/deb/ /' | \
  sudo tee /etc/apt/sources.list.d/kubernetes.list
```

### 2. Package Verification

**Configuration:**

```yaml
# ansible/inventory/group_vars/all.yml
security_verify_packages: true
```

**Manual verification:**

```bash
# Check package signature
apt-get download kubeadm=1.32.0-1.1
dpkg-sig --verify kubeadm_1.32.0-1.1_amd64.deb
```

### 3. Version Pinning

**Hold packages at known versions:**

```bash
# After upgrade, hold at current version
apt-mark hold kubeadm kubelet kubectl

# Verify holds
apt-mark showhold

# Prevent accidental upgrades via apt-get upgrade
```

## Image Security

### 1. Container Image Verification

**Use verified registries:**

```yaml
# Configuration
kubernetes_image_repository: "registry.k8s.io"

# This is the official Kubernetes image registry
# Avoid third-party mirrors unless necessary
```

**Pre-pull and verify images:**

```bash
# Pull images before upgrade
kubeadm config images pull --kubernetes-version=1.32.0

# List pulled images
crictl images | grep registry.k8s.io
```

### 2. Image Signing (Advanced)

**For environments requiring image verification:**

```yaml
# Configuration (requires cosign/notation setup)
security_verify_images: true
```

**Verify with cosign:**

```bash
# Kubernetes images are signed with cosign
cosign verify registry.k8s.io/kube-apiserver:v1.32.0
```

## Network Security

### 1. Upgrade Traffic

**Network requirements during upgrade:**

| Source | Destination | Port | Purpose |
|--------|-------------|------|---------|
| Ansible Controller | All Nodes | 22 | SSH access |
| All Nodes | Package Repo | 443 | Package downloads |
| All Nodes | Container Registry | 443 | Image pulls |
| Nodes | Nodes | 2379-2380 | etcd communication |
| Nodes | Nodes | 6443 | API server |
| Nodes | Nodes | 10250 | kubelet API |

### 2. Firewall Considerations

```bash
# Ensure firewall allows upgrade traffic
# Example with ufw

# SSH (required)
ufw allow 22/tcp

# Kubernetes API (required)
ufw allow 6443/tcp

# etcd (required for control plane)
ufw allow 2379:2380/tcp

# kubelet (required)
ufw allow 10250/tcp
```

### 3. Air-Gapped Environments

For air-gapped environments:

```bash
# 1. Download packages on internet-connected system
apt-get download kubeadm=1.32.0-1.1 kubelet=1.32.0-1.1 kubectl=1.32.0-1.1

# 2. Download container images
kubeadm config images pull
docker save registry.k8s.io/kube-apiserver:v1.32.0 > kube-apiserver.tar

# 3. Transfer to air-gapped environment
# Use secure media (encrypted USB, secure file transfer)

# 4. Load in air-gapped environment
dpkg -i *.deb
docker load < kube-apiserver.tar
```

## Audit and Compliance

### 1. Audit Logging

**Framework audit logging:**

```yaml
# Configuration
audit_enabled: true
audit_log_dir: "/var/log/k8s-upgrade"
audit_log_retention: 90  # days
```

**Log format:**

```
2024-01-15T10:30:00Z | PLAYBOOK_START | type=control-plane | target=1.32.0 | user=admin
2024-01-15T10:31:00Z | PREFLIGHT_PASSED | checks=15 | node=cp1.example.com
2024-01-15T10:45:00Z | CP_UPGRADE_SUCCESS | node=cp1.example.com | version=v1.32.0
```

### 2. Kubernetes Audit Logs

**Enable Kubernetes audit logging:**

```yaml
# /etc/kubernetes/audit-policy.yaml
apiVersion: audit.k8s.io/v1
kind: Policy
rules:
  # Log pod changes at RequestResponse level
  - level: RequestResponse
    resources:
      - group: ""
        resources: ["pods"]
  # Log node operations
  - level: Metadata
    resources:
      - group: ""
        resources: ["nodes"]
```

### 3. Compliance Requirements

**SOC 2 / ISO 27001 considerations:**

| Requirement | Implementation |
|-------------|----------------|
| Access Control | RBAC, SSH keys, sudo logging |
| Change Management | Change tickets, approvals |
| Audit Trail | Comprehensive logging |
| Separation of Duties | Review before execution |
| Encryption | TLS for all communication |

### 4. Evidence Collection

**For audits, collect:**

```bash
# Pre-upgrade state
kubectl version > evidence/pre-upgrade-version.txt
kubectl get nodes > evidence/pre-upgrade-nodes.txt
date > evidence/upgrade-start-time.txt

# Post-upgrade state
kubectl version > evidence/post-upgrade-version.txt
kubectl get nodes > evidence/post-upgrade-nodes.txt
date > evidence/upgrade-end-time.txt

# Logs
cp /var/log/k8s-upgrade/*.log evidence/
```

## Secrets Management

### 1. Sensitive Data in Playbooks

**Never store secrets in playbooks directly:**

```yaml
# BAD - Don't do this
vars:
  api_password: "supersecret123"

# GOOD - Use ansible-vault
vars_files:
  - secrets.yml  # Encrypted with ansible-vault

# GOOD - Use environment variables
vars:
  api_password: "{{ lookup('env', 'API_PASSWORD') }}"
```

### 2. Kubernetes Secrets

**Backup secrets before upgrade:**

```bash
# Export secrets (encrypted)
kubectl get secrets -A -o yaml | \
  ansible-vault encrypt_string --stdin-name 'secrets_backup' > secrets-backup.yml

# Consider using external secrets management
# - HashiCorp Vault
# - AWS Secrets Manager
# - Azure Key Vault
```

### 3. Certificate Security

**Certificate handling during upgrades:**

```bash
# kubeadm upgrade renews certificates automatically
# Verify certificate expiry
kubeadm certs check-expiration

# Backup certificates before upgrade
tar czf /root/k8s-certs-backup.tar.gz /etc/kubernetes/pki/
```

## Incident Response

### 1. Security Incident During Upgrade

**If a security incident is detected during upgrade:**

1. **Stop** - Halt the upgrade immediately
2. **Isolate** - Cordon affected nodes
3. **Preserve** - Don't destroy evidence
4. **Notify** - Alert security team
5. **Document** - Record all observations

### 2. Compromise Indicators

**Watch for during upgrades:**

- Unexpected network connections
- Unknown processes
- Modified binaries
- Unauthorized access attempts
- Certificate errors

### 3. Post-Incident

```bash
# Collect forensic data
kubectl get events -A --sort-by='.lastTimestamp' > incident-events.txt
journalctl -u kubelet > incident-kubelet.log

# Preserve node state
tar czf /tmp/node-state.tar.gz /var/log /etc/kubernetes

# Follow incident response procedure
```

## Security Checklist

### Pre-Upgrade Security

- [ ] SSH keys rotated (if needed)
- [ ] RBAC permissions verified
- [ ] Package repositories verified
- [ ] Network rules reviewed
- [ ] Audit logging enabled
- [ ] Backup verified

### Post-Upgrade Security

- [ ] Package versions locked
- [ ] Certificates valid
- [ ] RBAC unchanged
- [ ] Audit logs reviewed
- [ ] No unexpected changes
- [ ] Security scanning passed

