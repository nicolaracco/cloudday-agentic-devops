# Cloud Day: agentic DevOps Lab

A reproducible Lab for the talk: one Hetzner CAX31 (`fsn1`) running single-node k3s, with one Workload, the queue (`gitops/charts/queue`, image built from `workloads/queue`), Prometheus + Grafana as the Observability Stack (from the OpenTelemetry Demo chart, demo shop off), and a Build Pipeline (Forgejo, Tekton, zot) for images we build ourselves. Argo CD deploys everything except the Core from the Lab Repo in Forgejo. Vocabulary in [GLOSSARY.md](GLOSSARY.md), decisions in [docs/adr](docs/adr).

## Prerequisites

- `tofu`, `ansible`, `helm`, `helmfile`, `kubectl`, `jq`, `openssl`, `git`, `envsubst` (gettext), and the [helm-diff](https://github.com/databus23/helm-diff) plugin. Tried with OpenTofu 1.13, Helm 4.3, helmfile 1.9, helm-diff 3.15
- A token for the dedicated Hetzner Cloud project in a git-ignored `.env` (`cp .env.example .env`), read by the Makefile
- `~/.ssh/id_ed25519` and its `.pub` (uploaded to Hetzner as the `cloudday-lab` key). For another key set `TF_VAR_ssh_public_key_path` and `TF_VAR_ssh_private_key_path`

## Usage

Run everything from `lab/`. 
```sh
make up        # tofu -> cloud-init -> ansible (k3s) -> helmfile (Core) -> build the queue's image -> seed Lab Repo -> Argo CD -> smoke check
make stall     # cause the incident of the talk; recovery in docs/operators/queue.md
make ssh       # SSH as `lab` (passwordless sudo)
export KUBECONFIG=$PWD/kubeconfig
make allow-me  # re-allowlist your current IP after changing network
make reseed    # reset the Lab Repo to gitops/, dropping every commit made since
make reset     # destroy and rebuild from zero: Forgejo's data is lost
make down      # destroy the server and its data; the public IP stays, and is still billed
make destroy-all  # also release the IP, firewall and SSH key
make backup    # save what lives only on the server
```

`make up` prints the UI URLs (Grafana at `http://lab.<ip>.sslip.io/grafana/`, plus `git.`, `argocd.`, `registry.` and `tekton.` on the same domain), protected by basic auth (Forgejo and Argo CD by their own login, same user). Credentials are in `secrets.env`.

### Cost

One CAX31 server and one public IPv4, billed by the hour ([prices](https://www.hetzner.com/cloud)) until you destroy them. The destroy targets don't ask for confirmation. They read OpenTofu's state, which exists only in this directory: **don't delete the clone before `make destroy-all`**, and check in the Hetzner console that server and IP are gone.

### Exposure

It is a lab for a few days, not a hardened installation. The web interfaces, Git and the Kubernetes API accept only your public IP, which you may share with everyone behind the same network. SSH accepts any address, with a key only. The web interfaces and Git use plain HTTP and share one generated password.

| Layer | Owner | Where |
|---|---|---|
| Server, firewall, SSH key | OpenTofu | `infra/` |
| `lab` user, SSH hardening, python3 | cloud-init | `infra/cloud-init.yaml.tftpl` |
| OS tools, sysctls, k3s, `registry.lab` mirror, `./kubeconfig` | Ansible | `ansible/playbook.yml` |
| The Core: Argo CD, Build Pipeline, CloudNativePG operator, Lab credentials | helmfile | `core/` |
| Everything else inside the Cluster | Argo CD, from the Lab Repo | `gitops/` |

Generated per build and git-ignored: `kubeconfig`, `secrets.env`, `ssh_config`, `known_hosts`, `ansible/inventory.ini`, OpenTofu state.

## Backup and restore

`make up` rebuilds the Lab from this repository, but Forgejo's contents (repositories, users, tokens, branch protections) and the built images live only on the server. `make backup` saves them next to this repository, in `cloudday-lab-backup-<date>` (or `BACKUP=<dir>`), with a copy of `secrets.env`: the directory holds secrets, so keep it out of Git. Run it before `make down`. It needs the Kubernetes API: `make allow-me` first if your network changed.

```sh
cp ../../cloudday-lab-backup-<date>/secrets.env secrets.env   # if it is missing or has changed
make up-restored BACKUP=$PWD/../../cloudday-lab-backup-<date>
```

`up-restored` is `make up` with the backup loaded before Argo CD starts, so the queue's image is already in the registry. If the server's address changed, it commits the new domain to the Lab Repo. Not restored: metrics (Prometheus keeps 3 days, without a volume) and the queue's old jobs (`queue-app.dump`, kept for reference).

## GitOps

Helmfile installs only the Core (`core/`); Argo CD (`http://argocd.<ip>.sslip.io/`, Lab credentials) deploys everything else from the **Lab Repo**, `lab/cluster` in Forgejo (ADR 0006). `make seed` pushes `gitops/` there with an extra `apps/lab.yaml` holding the Lab's domain, and only if the repo doesn't exist yet, with the image that `make queue` built from `workloads/queue`; `make apps` applies the root App-of-Apps (`gitops/root.yaml`), which deploys one Application per file in `gitops/apps/templates/`. Every Application syncs automatically with prune and self-heal, so a `kubectl` change is reverted: change the Cluster by committing to the Lab Repo. Forgejo notifies Argo CD on every push, so a commit is applied within seconds.

```sh
git clone http://git.<ip>.sslip.io/lab/cluster.git
# edit values/…, commit, push
kubectl -n argocd get applications -w
```

Changes made in `gitops/` here reach the Lab only through `make reseed`, which overwrites the Lab Repo (and any commit the agent made). Secrets never go in the Lab Repo: the Core creates them per namespace (`core/charts/lab-auth`).

## Databases

The CloudNativePG operator runs in `cnpg-system`. Spawn a PostgreSQL database by applying a `Cluster` in any namespace:

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: my-db
  namespace: my-app
spec:
  instances: 1          # >1 adds streaming replicas
  storage:
    size: 1Gi           # local-path PVC
  inheritedMetadata:    # lets the Lab's Prometheus scrape the cnpg_* metrics
    annotations:
      prometheus.io/scrape: "true"
      prometheus.io/port: "9187"
```

`kubectl -n my-app wait cluster/my-db --for=condition=Ready` then connect through the `my-db-rw` (primary), `my-db-ro` (replicas) or `my-db-r` (any instance) Service on port 5432. Database `app`, owned by user `app`, with credentials and a ready-made `uri` in the `my-db-app` Secret. Delete the `Cluster` to drop it.

## Build Pipeline

Forgejo (`http://git.<ip>.sslip.io/`, Lab credentials) holds the source. Pushing to a new `<user>/<repo>` creates it, and every push to a branch starts a Tekton TaskRun in the `build` namespace that builds the repo's root `Dockerfile` (except the Lab Repo, which has none) and pushes `registry.lab/<user>/<repo>:<sha>` and `:latest` to zot. Pods use that image name as-is.

```sh
git remote add lab http://git.<ip>.sslip.io/lab/my-app.git
git push lab main
kubectl -n build get taskrun -w          # or the Tekton Dashboard at http://tekton.<ip>.sslip.io/
```

Builds are capped at 2 CPUs and 2 GiB each. The Tekton release manifests live in `core/charts/tekton/`: bump the versions in `scripts/vendor-tekton.sh` and rerun it to upgrade.

## Removed Workloads

On 2026-11-08 the Lab was cut down to the queue (ADR 0009): EIA, Temporal, Loki, Jaeger and the OpenTelemetry Demo shop are gone. Their ADRs stay as history.
