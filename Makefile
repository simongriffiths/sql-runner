.PHONY: test lint smoke-history db-test road-secrets-test road-secrets-release

test: lint smoke-history

lint:
	bash -n bin/*.sh bin/sql/*.sh test/*.sh skills/sql-runner/scripts/*.sh tools/road-secrets/scripts/*.sh
	@if command -v shellcheck >/dev/null 2>&1; then \
		shellcheck bin/*.sh bin/sql/*.sh test/*.sh skills/sql-runner/scripts/*.sh; \
	else \
		echo "[WARN] shellcheck not found; skipped shell lint"; \
	fi

smoke-history:
	test/run-offline-tests.sh

# Tests bin/sql/*.sql in the saved connection sql_runner_dev. Not part of make test.
db-test:
	test/run-db-tests.sh

# The Command Line Tools toolchain sometimes fails a build with "plugin for module TestingMacros not
# found", occasionally twice in a row. A later build succeeds, so try up to three times. --skip-build
# then runs the tests that were just built, never a stale copy.
road-secrets-test:
	cd tools/road-secrets && (swift build --build-tests >/dev/null 2>&1 || swift build --build-tests >/dev/null 2>&1 || swift build --build-tests) && swift test --skip-build

# Release build with the commit and build time baked in, as the installer does. Prints the version.
road-secrets-release:
	tools/road-secrets/scripts/build-release.sh >/dev/null && tools/road-secrets/.build/release/road-secrets --version
