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

restore: ## Pull, optionally update DNF packages, and apply backup state (DRY_RUN=1, YES=1)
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


##@ Archiving
SHELL := /bin/bash
ZIP_PREFIX := $(notdir $(CURDIR))
ZIP_FORMAT ?= sfx
ZIP_EXT = $(if $(filter sfx,$(ZIP_FORMAT)),sh,$(if $(filter zip,$(ZIP_FORMAT)),zip,7z))
ZIP_NAME ?= $(ZIP_PREFIX)-$(shell date +%Y%m%d-%H%M%S).$(ZIP_EXT)

.PHONY: zip
zip: ## Archive working directory into ZIP_NAME (sfx default, or ZIP_FORMAT=7z|zip)
	@set -euo pipefail; \
	format="$(ZIP_FORMAT)"; \
	case "$$format" in \
	  sfx) \
	    for cmd in tar xz; do \
	      command -v "$$cmd" >/dev/null 2>&1 || { echo "error: '$$cmd' is not installed (sudo dnf install $$cmd)" >&2; exit 1; }; \
	    done ;; \
	  7z|7zip) \
	    sevenz=""; \
	    for cmd in 7z 7zz 7za; do if command -v "$$cmd" >/dev/null 2>&1; then sevenz="$$cmd"; break; fi; done; \
	    [ -n "$$sevenz" ] || { echo "error: '7z' is not installed (sudo dnf install 7zip)" >&2; exit 1; } ;; \
	  zip) \
	    command -v zip >/dev/null 2>&1 || { echo "error: 'zip' is not installed (sudo dnf install zip)" >&2; exit 1; } ;; \
	  *) \
	    echo "error: unsupported ZIP_FORMAT '$$format' (expected sfx, 7z, 7zip, or zip)" >&2; exit 1 ;; \
	esac; \
	zip_name="$(ZIP_NAME)"; \
	pwd_abs="$$(realpath -e -- .)"; \
	zip_abs="$$(realpath -m -- "$$zip_name")"; \
	shopt -s nullglob; \
	old_archives=( \
	  "$(ZIP_PREFIX)"-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].sh \
	  "$(ZIP_PREFIX)"-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].7z \
	  "$(ZIP_PREFIX)"-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].zip \
	); \
	if [ "$${#old_archives[@]}" -gt 0 ]; then rm -f -- "$${old_archives[@]}"; fi; \
	rm -f -- "$$zip_name"; \
	case "$$format" in \
	  sfx) \
	    tmp_sfx="$$(mktemp)"; \
	    trap 'rm -f -- "$$tmp_sfx"' EXIT; \
	    { \
	      printf '%s\n' \
	        '#!/bin/sh' \
	        'size=$$(wc -c < "$$0")' \
	        'if command -v pv >/dev/null 2>&1; then' \
	        '  tail -n +9 "$$0" | pv -s "$$size" | tar -xJf -' \
	        'else' \
	        '  tail -n +9 "$$0" | tar -xJvf -' \
	        'fi' \
	        'exit $$?'; \
	      XZ_OPT=-9 tar -cJf - .; \
	    } > "$$tmp_sfx"; \
	    chmod +x -- "$$tmp_sfx"; \
	    mv -- "$$tmp_sfx" "$$zip_name" ;; \
	  7z|7zip) \
	    sevenz_ex=(); \
	    case "$$zip_abs" in "$$pwd_abs"/*) sevenz_ex=(-x"!$${zip_abs#"$$pwd_abs"/}") ;; esac; \
	    "$$sevenz" a -t7z -mx9 -snl "$${sevenz_ex[@]}" -- "$$zip_name" . ;; \
	  zip) \
	    zip_ex=(); \
	    case "$$zip_abs" in "$$pwd_abs"/*) zip_rel="$${zip_abs#"$$pwd_abs"/}"; zip_ex=(-x "$$zip_rel" "./$$zip_rel") ;; esac; \
	    zip -r "$$zip_name" . "$${zip_ex[@]}" ;; \
	esac; \
	zip_bytes="$$(stat -c '%s' -- "$$zip_name")"; \
	zip_size="$$(awk -v b="$$zip_bytes" 'BEGIN { b += 0; split("B KB MB GB TB", u, " "); i = 1; while (b >= 1024 && i < 5) { b /= 1024; i++ } if (i == 1) printf "%d %s", b, u[i]; else printf "%.2f %s", b, u[i] }')"; \
	echo "Created $$zip_name ($$zip_size)"


help: ## Show this help (also the default: plain `make` changes nothing)
	@$(SCRIPTS)/help.sh

.PHONY: sync backup backup-state restore export apply diff status backup-init backup-reset install-dep register-machine git-auth \
        install-systemd uninstall-systemd test zip help
