# rocky-sync — sync two Rocky Linux 10.3 PCs via a private git repo.
# `make` and `make help` print help and change nothing. Every target is
# documented with a `## description` comment; help is generated from those.

SHELL := /bin/bash
.DEFAULT_GOAL := help
DRY_RUN ?= 0
YES ?= 0
export DRY_RUN YES

SCRIPTS := ./scripts

##@ Sync
sync: ## Pull repo, apply this PC's state, export current state, commit + push (DRY_RUN=1, YES=1)
	@$(SCRIPTS)/sync.sh

export: ## Export this PC's package/config lists into the repo, no git push (DRY_RUN=1)
	@$(SCRIPTS)/export.sh

apply: ## Apply the repo state to this PC, Ansible --check --diff shown first (DRY_RUN=1, YES=1)
	@$(SCRIPTS)/apply.sh

diff: ## Show what apply would change on this PC, change nothing (Ansible --check --diff)
	@DRY_RUN=1 $(SCRIPTS)/apply.sh

status: ## Show this PC, its config, repo state and pending changes
	@$(SCRIPTS)/status.sh

##@ Setup
backup-init: ## Clone/update backup, or initialize from BACKUP_GIT_CONFIG=/path/to/git-config
	@$(SCRIPTS)/git-sync.sh init

install-dep: ## Install dependencies: EPEL+CRB, git, ansible-core, chezmoi, flatpak, jq (DRY_RUN=1)
	@$(SCRIPTS)/install-dep.sh

register-machine: ## Create this PC's config file (identified by machine-id hash) from the example
	@$(SCRIPTS)/register-machine.sh

git-auth: ## Show SSH and HTTPS token authentication options for the backup repository
	@printf '%s\n' \
	  'SSH (recommended): set an SSH GIT_REPO_URL in .env.' \
	  '  GIT_SSH_KEY is an optional path to a private SSH key, not a token.' \
	  '  Leave it empty to use your SSH configuration or agent.' \
	  'HTTPS: set an HTTPS GIT_REPO_URL and use a credential helper such as Git Credential Manager.' \
	  '  When prompted, use your username and a provider-issued personal access token as the password.' \
	  '  Give the token read/write access to the private repository; do not put it in .env or the URL.' \
	  'Alternatively: make backup-init BACKUP_GIT_CONFIG=/path/to/config uses its origin.' \
	  '  Tokens in that config are plaintext and may be exposed in process arguments; see README.' \
	  'Scheduled syncs need credentials available to Git without an interactive prompt.'

##@ Systemd
install-systemd: ## Install + enable a systemd user timer running `make sync` on SYNC_SCHEDULE (DRY_RUN=1)
	@$(SCRIPTS)/install-systemd.sh install

uninstall-systemd: ## Disable and remove the systemd user service + timer (DRY_RUN=1)
	@$(SCRIPTS)/install-systemd.sh uninstall

##@ Maintenance
test: ## Run checks: bash -n, shellcheck if present, help completeness, dry-run smoke tests
	@$(SCRIPTS)/test.sh

help: ## Show this help (also the default: plain `make` changes nothing)
	@$(SCRIPTS)/help.sh

.PHONY: sync export apply diff status backup-init install-dep register-machine git-auth \
        install-systemd uninstall-systemd test help
