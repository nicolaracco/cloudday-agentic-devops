# Working in the Cloud Day Lab

This directory builds a reproducible Lab for live agentic DevOps scenarios.
Read [README.md](README.md) for the layer ownership and commands, and
[GLOSSARY.md](GLOSSARY.md) for project terminology before changing the Lab.
For architecture changes, read the relevant [ADRs](docs/adr); ADR 0006
supersedes ADR 0003.

Run the commands below from `lab/`.

## Changes and validation

- Keep infrastructure in `infra/`, host configuration in `ansible/`, Core
  releases in `core/`, and the seed for Argo CD applications in `gitops/`.
- Distinguish this source directory from the running Lab Repo in Forgejo.
  Live Workload remediations belong in the Lab Repo: Argo CD self-heal reverts
  direct changes to managed resources. Editing `gitops/` here changes the seed,
  not the running Lab. See the README's GitOps section before deployment.
- Read the Makefile target and called scripts before running them. `make up`,
  `infra`, `host`, `allow-me`, `core`, `seed`, and `apps` change infrastructure
  or the Cluster. `make reseed` overwrites Lab Repo history; `down`,
  `destroy-all`, and `reset` destroy resources. Run these only within the
  user's authorized operational scope.
- Use local checks appropriate to the edit: `bash -n scripts/<script>.sh`
  for shell syntax, `tofu -chdir=infra fmt -check` for Terraform formatting,
  and `helm lint` / `helm template` for changed charts with their required
  values. Report which checks ran and any prerequisites that prevented them.
- `make smoke` is a live integration check: it force-pushes a smoke repository,
  triggers a build, and creates/deletes a test pod. Use it when live validation
  is in scope, not as a local lint command.
- Keep generated credentials and state out of commits and handoffs. See
  `.gitignore`; avoid printing `.env`, `secrets.env`, kubeconfig credentials,
  or OpenTofu state. For Cluster commands use this Lab's `kubeconfig` explicitly
  (`export KUBECONFIG="$PWD/kubeconfig"` from `lab/`).
