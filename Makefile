# MIT License - Copyright (c) fintonlabs.com
.PHONY: help build test ui-check icon app run release-check clean
help: ## Show this list
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | sed -E 's/:.*## /	/' | expand -t 12
build: ## Debug build
	swift build
test: ## Core tests
	swift test
ui-check: ## Drive the real app against a throwaway folder
	scripts/ui-check.sh
icon: ## Redraw Resources/Strata.icns
	rm -rf build/Strata.iconset && swift scripts/icon.swift build/Strata.iconset && iconutil -c icns build/Strata.iconset -o Resources/Strata.icns
app: ## Signed release build in build/Strata.app
	scripts/bundle.sh
run: app ## Build and open the app
	open build/Strata.app
release-check: ## Everything a release does except publish: make release-check V=0.2.0
	scripts/release.sh $(V) --dry-run
clean: ## Remove build output
	rm -rf .build build
