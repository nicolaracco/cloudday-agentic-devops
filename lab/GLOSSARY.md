# Agentic DevOps Lab

A reproducible lab environment for the Cloud Day talk on agentic DevOps: a production-like system in which an AI agent diagnoses and remediates incidents.

## Language

**Lab**:
The whole environment as a unit: the Lab VM, its Cluster, and everything running in it. Rebuilt from zero on demand.
_Avoid_: Environment, sandbox, demo

**Lab VM**:
The single Linux virtual machine that hosts the Cluster. Chosen over a container-based setup so its resources (disk I/O, network bandwidth) can later be constrained to mimic production conditions.
_Avoid_: Host, node, box

**Cluster**:
The single-node Kubernetes cluster running inside the Lab VM.
_Avoid_: k8s, k3s (as a noun for the cluster)

**Workload**:
A production-like application running in the Cluster that the agent operates on. The Lab runs one: the queue.
_Avoid_: App, demo app, service

**Traffic**:
Synthetic user load continuously driven against the Workload so it behaves like a system in production.
_Avoid_: Load test, stress

**Build Pipeline**:
The in-Cluster path from source to running image: a push to the Lab's Forgejo builds the repo's Dockerfile with Tekton and stores the image in zot as `registry.lab/<owner>/<repo>`.
_Avoid_: CI, CI/CD

**Core**:
The minimal set of Cluster components installed directly, before anything is deployed from Git: Argo CD, the Build Pipeline, and the database operator Forgejo depends on. Everything else is deployed from Git by Argo CD.
_Avoid_: Platform, bootstrap, base

**Lab Repo**:
The repository in the Lab's Forgejo that declares everything outside the Core; the Cluster converges to it. Seeded from this project, then changed only by commits, including the agent's remediations.
_Avoid_: Config repo, GitOps repo, manifests repo

**Observability Stack**:
The metrics, logs and traces collected from the Cluster and Workload, which the agent reads to diagnose incidents.
_Avoid_: Monitoring, telemetry stack

## Incidents

**Scenario**:
One scripted incident shown during the talk, which the agent must diagnose and remediate.
_Avoid_: Demo, use case, exercise

**Fault**:
A deliberate failure or resource degradation injected into the Lab to start a Scenario.
_Avoid_: Chaos, error, bug
