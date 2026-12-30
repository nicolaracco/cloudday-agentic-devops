# A Hetzner cloud VM instead of a local cluster

The Lab runs on a single Hetzner CAX31 (arm64, 8 vCPU, 16 GB, `fsn1`) with k3s inside, not on k3d/OrbStack or a local Lima VM. A real VM with its own kernel lets us later throttle disk and network I/O from inside the guest (cgroup v2 `io.max`, `tc`) to mimic production conditions, which container-based local clusters can't do reliably; a local VM was the first choice but the laptop can't spare the resources for the Workload plus the Observability Stack while presenting.

## Consequences

- The Lab is on the public internet: kube API and ingress ports are allowlisted to the presenter's IP (`make allow-me`), SSH is key-only, UI passwords are generated per build.
- At the venue the allowlisted IP is the conference NAT, shared with the audience.
- Resource degradation must stay in-guest; there are no hypervisor-level knobs.
