.PHONY: format format-check install-hooks test test-android test-scripts coverage integration-test

# Format Dart sources.
format:
	dart format lib test integration_test

# Verify formatting without writing (used by the pre-commit hook / CI).
format-check:
	dart format --output=none --set-exit-if-changed lib test integration_test

# Unit, widget and headless end-to-end tests (no device needed).
test:
	flutter test

# The Android side's unit tests (JUnit, android/app/src/test; needs JDK 17).
test-android:
	cd android && ./gradlew :app:testDebugUnitTest

# Release versioning and Xcode Cloud setup.
test-scripts:
	shellcheck scripts/*.sh ios/ci_scripts/*.sh
	sh scripts/version_test.sh
	sh scripts/ci_post_clone_test.sh

# The same as test, with line coverage in coverage/lcov.info and a summary printed.
coverage:
	flutter test --coverage
	@awk -F'[:,]' '/^SF:/{f=$$2} /^LF:/{t+=$$2} /^LH:/{h+=$$2} END{printf "Line coverage: %d/%d = %.1f%%\n", h, t, 100*h/t}' coverage/lcov.info

# The end-to-end flows on a device or simulator (`flutter devices` lists the
# ids). They clear the app's saved frames on that device first, so they are
# skipped unless asked for: make integration-test DEVICE=<id> CLEAR_APP_DATA=1
integration-test:
	flutter test integration_test $(if $(DEVICE),-d $(DEVICE),) \
		--dart-define=E2E_CLEAR_APP_DATA=$(if $(filter 1,$(CLEAR_APP_DATA)),true,false)

# Enable the repo's git hooks (pre-commit runs `make format-check`).
install-hooks:
	@git config core.hooksPath .githooks
	@echo "Git hooks enabled (core.hooksPath = .githooks)."
	@echo "Commits now run 'make format-check' first."
