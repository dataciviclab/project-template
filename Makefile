# CLI toolkit del Lab. Le dipendenze vivono in pyproject.toml:
#   pip install -e ".[dev,pipeline,dashboard]"
# La memoria DuckDB è controllata da safe_connect (lab-connectors) via env
# DUCKDB_MEMORY_LIMIT; nei runner CI con RAM ridotta il pipeline imposta limiti
# conservativi.
TOOLKIT = toolkit

# Slug della repo: prefisso GCS e registry. Default = nome della dir, come fa
# la pipeline con github.event.repository.name: se cloni il template e la dir
# ha il nome definitivo non serve toccare nulla.
REPO_SLUG ?= $(notdir $(CURDIR))

# Selezione anni: vuoto = default del dataset (tutti gli anni configurati);
# "latest" = ultimo anno configurato; oppure lista esplicita (es. 2024,2025).
# In CI arriva dal reusable (input `years` -> DCL_PIPELINE_YEARS).
YEARS ?= $(DCL_PIPELINE_YEARS)
STEP ?= all

# --- Layer del repo (ADR-001, modello multi-dataset) ------------------------
#   datasets/  dataset principali (una dir per dataset, ognuna con dataset.yml)
#   compose/   dataset derivati che leggono più dataset o support (gira dopo)
#   support/   anagrafiche condivise usate dagli altri layer (gira prima)
# Ogni dir è un "dataset" a sé: il comando toolkit riceve il --config.

DATASETS := $(shell find datasets -name dataset.yml 2>/dev/null | sort)
COMPOSE  := $(shell find compose -name dataset.yml 2>/dev/null | sort)
SUPPORT  := $(shell find support -name dataset.yml 2>/dev/null | sort)

ALL_BATCH := .tmp/all.txt
SUPPORT_BATCH := .tmp/support.txt
COMPOSE_BATCH := .tmp/compose.txt

YEAR_FLAG = $(if $(strip $(YEARS)),--years $(strip $(YEARS)),)

# config_for(<slug>): dataset.yml di un singolo dataset (datasets/, compose/, support/)
config_for = $(firstword $(wildcard datasets/$(1)/dataset.yml compose/$(1)/dataset.yml support/$(1)/dataset.yml))

.PHONY: seeds run run-all run-batch run-raw run-clean run-mart compose batch-all \
        check test lint registry registry-write dashboard clean clean-runs help FORCE

# --- Batch toolkit -----------------------------------------------------------

$(ALL_BATCH): FORCE
	@mkdir -p .tmp
	@printf '%s\n' $(SUPPORT) $(DATASETS) $(COMPOSE) > $@

$(SUPPORT_BATCH): FORCE
	@mkdir -p .tmp
	@printf '%s\n' $(SUPPORT) > $@

$(COMPOSE_BATCH): FORCE
	@mkdir -p .tmp
	@printf '%s\n' $(COMPOSE) > $@

# Ordine: support → dataset → compose
run-all: $(ALL_BATCH)
	@$(TOOLKIT) run --batch $(ALL_BATCH) --step all $(YEAR_FLAG)

run: run-all

# Fasi del batch completo: richiedono gli input del layer in locale
# (raw per clean, clean per mart).
run-raw: $(ALL_BATCH)
	@$(TOOLKIT) run --batch $(ALL_BATCH) --step raw $(YEAR_FLAG)

run-clean: $(ALL_BATCH)
	@$(TOOLKIT) run --batch $(ALL_BATCH) --step clean $(YEAR_FLAG)

run-mart: $(ALL_BATCH)
	@$(TOOLKIT) run --batch $(ALL_BATCH) --step mart $(YEAR_FLAG)

# Support seeds: anagrafiche prima di tutto
seeds: $(SUPPORT_BATCH)
	@if grep -q . $(SUPPORT_BATCH); then \
		$(TOOLKIT) run --batch $(SUPPORT_BATCH) --step $(STEP) $(YEAR_FLAG); \
	else \
		echo "Nessun support dataset"; \
	fi

# Compose: leggono gli output dei dataset fratelli
compose: $(COMPOSE_BATCH)
	@if grep -q . $(COMPOSE_BATCH); then \
		$(TOOLKIT) run --batch $(COMPOSE_BATCH) --step $(STEP) $(YEAR_FLAG); \
	else \
		echo "Nessun compose dataset"; \
	fi

# Batch selettivo: batch.txt (un dataset.yml per riga) è generato dal workflow
# pipeline quando detect-paths è impostato, oppure da `make batch-all` in locale.
run-batch:
	@test -s batch.txt || (echo "❌ batch.txt vuoto — genera con: make batch-all"; exit 1)
	@$(TOOLKIT) run --batch batch.txt --step $(STEP) $(YEAR_FLAG)

batch-all:
	@printf '%s\n' $(SUPPORT) $(DATASETS) $(COMPOSE) > batch.txt
	@echo "📦 $$(grep -c . batch.txt) dataset in batch.txt"

# Singolo dataset: make run/<slug> (compat: make run-<slug>)
run/% run-%:
	@cfg="$(call config_for,$*)"; \
	test -n "$$cfg" || { echo "❌ Dataset '$*' non trovato"; exit 1; }; \
	$(TOOLKIT) run --config "$$cfg" $(YEAR_FLAG)

status/% status-%:
	@cfg="$(call config_for,$*)"; \
	test -n "$$cfg" || { echo "❌ Dataset '$*' non trovato"; exit 1; }; \
	$(TOOLKIT) inspect runs --config "$$cfg"

# --- Validazione config -----------------------------------------------------

# Preflight aggregato su tutti i dataset (config + raggiungibilità fonti, rete).
check: $(ALL_BATCH)
	@if grep -q . $(ALL_BATCH); then \
		$(TOOLKIT) run preflight --batch $(ALL_BATCH) $(YEAR_FLAG); \
	else \
		echo "✅ All configs valid (nessuna config)"; \
	fi

# --- Test -------------------------------------------------------------------

test:
	pytest tests/ dashboard/tests/ -v

# --- Registry (artifact catalogo — dry-run di default) ----------------------

registry:
	$(TOOLKIT) registry build --prefix $(REPO_SLUG)

registry-write:
	$(TOOLKIT) registry build --prefix $(REPO_SLUG) --write

# --- Dashboard (richiede: pip install -e ".[dashboard]") --------------------

dashboard:
	cd dashboard && streamlit run app.py --server.headless=true

# --- Pulizia -----------------------------------------------------------------

clean:
	rm -rf out/data/_runs out/data/probe out/data/raw out/data/clean out/data/mart out/data/cross .tmp/ batch.txt

clean-runs:
	rm -rf out/data/_runs/

FORCE:

help:
	@echo "dataset repo — Makefile (toolkit)"
	@echo ""
	@echo "  make check                       preflight aggregato di tutte le config (rete)"
	@echo "  make run-all | run               support → dataset → compose (RAW → CLEAN → MART)"
	@echo "  make run-raw|run-clean|run-mart  batch di tutte le config su un solo layer"
	@echo "  make run/<slug>                  pipeline di un dataset (es. run/demo-saldi-stato)"
	@echo "  make status/<slug>               ultimo run e stato di un dataset"
	@echo "  make seeds | compose             solo support / solo compose"
	@echo "  make batch-all + run-batch       esecuzione selettiva da batch.txt"
	@echo "  make test                        pytest su tests/ e dashboard/tests/"
	@echo "  make registry | registry-write   catalogo artifact"
	@echo "  make clean | clean-runs          pulizia output / run record"
	@echo ""
	@echo "Variabili: YEARS=latest|2024,2025  STEP=all|raw|clean|mart (batch/seeds/compose)"
