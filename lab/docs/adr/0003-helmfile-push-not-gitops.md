---
status: superseded by ADR-0006
---

# Cluster contents pushed with helmfile, not GitOps or k3s auto-deploy

Everything inside the Cluster is installed by `helmfile apply` run from the presenter's Mac. Argo CD/Flux and k3s auto-deploy manifests were rejected because both reconcile continuously (k3s re-applies its manifests directory on every restart), which would silently revert the fixes the agent applies live with `kubectl` during a Scenario.
