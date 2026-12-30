SHELL := bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help

TOFU := tofu -chdir=infra
export KUBECONFIG := $(CURDIR)/kubeconfig
# Local, git-ignored settings such as HCLOUD_TOKEN (see .env.example).
-include .env
export HCLOUD_TOKEN

# Loaded lazily so targets that don't need them still work before the first build.
LAB_IP = $(shell $(TOFU) output -raw ipv4 2>/dev/null)
# The address the Lab VM sees us connecting from (exact even behind NAT/WARP);
# before the server exists, the best guess from ipify.
MY_IP = $(shell ssh -F ssh_config -o ConnectTimeout=5 -o BatchMode=yes cloudday-lab 'echo $${SSH_CLIENT%% *}' 2>/dev/null || curl -fsS -4 https://api.ipify.org)
WITH_ENV = set -a; source secrets.env; LAB_IP=$(LAB_IP); set +a;

BACKUP ?= $(CURDIR)/../../cloudday-lab-backup-$(shell date +%F)

.PHONY: help check stall queue up up-restored backup restore down destroy-all reset infra allow-me host core seed reseed apps smoke ssh ip

help: ## List targets
	@grep -hE '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-10s %s\n", $$1, $$2}'

up: check secrets.env infra host allow-me core queue seed apps smoke ## Build the whole Lab (idempotent)

up-restored: check secrets.env infra host allow-me core restore seed apps smoke ## Build the Lab and load BACKUP=<dir> into it

backup: secrets.env ## Save what lives only on the Lab VM to BACKUP=<dir>
	BACKUP="$(BACKUP)" scripts/backup.sh

restore: secrets.env ## Load BACKUP=<dir> into a fresh Core (used by up-restored)
	$(WITH_ENV) BACKUP="$(BACKUP)" scripts/restore.sh

down: ## Destroy the Lab VM and its data (keeps the public IP, still billed) and local per-build files
	$(TOFU) destroy -auto-approve -var 'allowed_cidrs=[]' -target=hcloud_server.lab
	rm -f kubeconfig known_hosts ssh_config ansible/inventory.ini

destroy-all: down ## Also release the public IP, SSH key and firewall
	$(TOFU) destroy -auto-approve -var 'allowed_cidrs=[]'

reset: down up ## Rebuild the Lab from zero

check: ## Check tools, SSH key and token before anything is created
	@for t in tofu ansible-playbook helm helmfile kubectl jq openssl git envsubst curl; do \
	  command -v $$t >/dev/null || { echo "Missing: $$t" >&2; exit 1; }; done
	@helm diff version >/dev/null 2>&1 || { echo "Missing: the helm-diff plugin, https://github.com/databus23/helm-diff" >&2; exit 1; }
	@test -n "$${HCLOUD_TOKEN:-}" || { echo "No Hetzner token: set HCLOUD_TOKEN in .env (see .env.example)" >&2; exit 1; }
	@k="$${TF_VAR_ssh_public_key_path:-$$HOME/.ssh/id_ed25519.pub}"; test -f "$${k/#\~/$$HOME}" || { echo "No SSH key: $$k" >&2; exit 1; }

stall: secrets.env ## Cause the talk's incident: the queue stops and stays stopped
	$(WITH_ENV) scripts/stall.sh

secrets.env:
	@umask 077; { \
	  echo "LAB_UI_USER=lab"; \
	  echo "LAB_UI_PASSWORD=$$(openssl rand -hex 12)"; \
	  echo "GRAFANA_ADMIN_PASSWORD=$$(openssl rand -hex 12)"; \
	} > $@
	@echo "Generated $@"

infra: ## Create/update the Hetzner server and firewall
	@test -n "$${HCLOUD_TOKEN:-}" || { echo "No Hetzner token: set HCLOUD_TOKEN in .env (see .env.example)" >&2; exit 1; }
	$(TOFU) init -input=false >/dev/null
	$(TOFU) apply -auto-approve -input=false -var 'allowed_cidrs=["$(MY_IP)/32"]'

allow-me: ## Allowlist your current public IP (after changing network)
	$(TOFU) apply -auto-approve -input=false -var 'allowed_cidrs=["$(MY_IP)/32"]'

host: ## Configure the Lab VM and install k3s (Ansible)
	cd ansible && ansible-playbook playbook.yml

core: secrets.env ## Install the Core: Argo CD and the Build Pipeline (helmfile)
	$(WITH_ENV) helmfile -f core/helmfile.yaml.gotmpl apply --suppress-diff

queue: secrets.env ## Build the queue's image from workloads/queue, unless lab/queue exists
	$(WITH_ENV) scripts/build-queue.sh

seed: secrets.env ## Push gitops/ to the Lab Repo, unless it already exists
	$(WITH_ENV) scripts/seed.sh

reseed: secrets.env ## Overwrite the Lab Repo with gitops/, dropping the agent's commits
	$(WITH_ENV) FORCE=1 scripts/seed.sh

apps: ## Point Argo CD at the Lab Repo (root App-of-Apps)
	LAB_DOMAIN=$(LAB_IP).sslip.io envsubst '$$LAB_DOMAIN' < gitops/root.yaml | kubectl apply -f -

smoke: secrets.env ## Verify the Lab is healthy and Traffic is flowing
	$(WITH_ENV) scripts/smoke.sh

ssh: ## SSH into the Lab VM
	ssh -F ssh_config cloudday-lab

ip: ## Print the Lab VM public IPv4
	@echo $(LAB_IP)
