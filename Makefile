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

backup: ## Pull, export this PC's state, commit and push without applying (DRY_RUN=1)
	@$(SCRIPTS)/sync.sh backup

backup-state: ## Show aggregate backup checkout statistics without changing files
	@$(SCRIPTS)/backup-state.sh

restore: ## Pull, update DNF packages, and apply backup state (DRY_RUN=1, YES=1)
	@$(SCRIPTS)/sync.sh restore

export: ## Export this PC's package/config lists into the repo, no git push (DRY_RUN=1)
	@$(SCRIPTS)/export.sh

apply: ## Apply the repo state to this PC, Ansible --check --diff shown first (DRY_RUN=1, YES=1)
	@$(SCRIPTS)/apply.sh

diff: ## Show what apply would change on this PC, change nothing (Ansible --check --diff)
	@DRY_RUN=1 $(SCRIPTS)/apply.sh

status: ## Show this PC, its config, repo state and pending changes
	@$(SCRIPTS)/status.sh

##@ Setup
backup-init: ## Set up backup from BACKUP_GIT_CONFIG=/path/to/git-config, or update it
	@$(SCRIPTS)/git-sync.sh init

install-dep: ## Install dependencies: EPEL+CRB, git, ansible-core, chezmoi, flatpak, jq (DRY_RUN=1)
	@$(SCRIPTS)/install-dep.sh

register-machine: ## Create this PC's config file (identified by machine-id hash) from the example
	@$(SCRIPTS)/register-machine.sh

git-auth: ## Show Git personal access token setup guidance
	@printf '%s\n' \
		'Set origin in a local Git config to an HTTPS URL with your personal access token.' \
		'Initialize a new backup with: make backup-init BACKUP_GIT_CONFIG=/path/to/config' \
		'Give the token repository read/write access. Tokens are plaintext and may be exposed in process arguments.' \
		'Protect both Git config files and see README for setup and migration instructions.'

##@ Systemd
install-systemd: ## Install + enable a systemd user timer running `make sync` on SYNC_SCHEDULE (DRY_RUN=1)
	@$(SCRIPTS)/install-systemd.sh install

uninstall-systemd: ## Disable and remove the systemd user service + timer (DRY_RUN=1)
	@$(SCRIPTS)/install-systemd.sh uninstall

##@ Maintenance
backup-reset: ## Reset local and remote backup to machine YAML configs, replacing branch history (DRY_RUN=1)
	@$(SCRIPTS)/backup-reset.sh

test: ## Run checks: bash -n, shellcheck if present, help completeness, dry-run smoke tests
	@$(SCRIPTS)/test.sh

ZIP_NAME ?= $(notdir $(CURDIR))-$(shell date +%Y%m%d-%H%M%S).zip
zip: ## Zip everything in the working directory into ZIP_NAME (default: <folder>-<date-time>.zip)
	@command -v zip >/dev/null 2>&1 || { echo "error: 'zip' is not installed (sudo dnf install zip)"; exit 1; }
	@rm -f "$(ZIP_NAME)"
	@zip -r "$(ZIP_NAME)" . -x "$(ZIP_NAME)" ".git/*"
	@echo "Created $(ZIP_NAME)"

help: ## Show this help (also the default: plain `make` changes nothing)
	@$(SCRIPTS)/help.sh

.PHONY: sync backup backup-state restore export apply diff status backup-init backup-reset install-dep register-machine git-auth \
        install-systemd uninstall-systemd test zip help
