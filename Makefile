.PHONY: lint format stylua-lint stylua-format license-lint license-format test docs wc

DEFAULT_GOAL := lint

PANVIMDOC ?= /tmp/panvimdoc/panvimdoc.sh

lint: stylua-lint license-lint

format: stylua-format license-format


stylua-lint:
	stylua --check .

stylua-format:
	stylua .


license-lint:
	@scripts/license-fix.sh lint

license-format:
	@scripts/license-fix.sh format

test:
	nvim --headless --clean -u ./scripts/minitest.lua

wc:
	@find lua/ plugin/ \
		-name '*.lua' \
		-not -path '*/ext/*' \
		-exec grep \
		-cve '^[[:space:]]*$$' \
		-e '^[[:space:]]*--' {} + \
		| awk -F: '{s+=$$2} END {print s " non-blank non-comment lines across " NR " files"}'

# Regenerates doc/slopcode.txt from README.md, same options as CI.
# Needs pandoc and a panvimdoc checkout (https://github.com/kdheepak/panvimdoc).
docs:
	$(PANVIMDOC) --project-name slopcode --input-file README.md \
		--vim-version "NVIM nightly" --toc true --dedup-subheadings false >/dev/null
