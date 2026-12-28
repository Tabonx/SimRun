# SimRun — build everything into build/. Each part's rules are in a fragment next to it (src/sim/sim.mk,
# src/host/host.mk, tools/tools.mk, tests/tests.mk), sharing mk/common.mk. They are one dependency graph, so a goal
# builds only what it needs, and -j works across all of it.
#   make                equivalent to `make core`
#   make core           SimRun.app (server + interface, simns, injected xpcservices.dylib and app.dylib, fake
#                       SimFramebuffer) and the simrun CLI
#   make host           simrund and simrun (build/bin; simrund runs from there too)
#   make sim            the sim side, for the iOS Simulator (build/bin/simns, build/lib)
#   make tools          tools for working on SimRun (build/bin)
#   make test-apps      sample/test apps (build/apps)
#   make showcase       just the Showcase app (build/apps/Showcase.app)
#   make test-programs  test programs (build/tests)
#   make test-bundles   test bundles for `simrun test` (build/xctest)
#   make tests          test apps, test programs and test bundles
#   make core tests tools  compile everything, without running the checks
#   make check          build all of that and run the checks (tests/checks, docs/checks.md); RUNTIME=27.2,26.5, JOBS=2,
#                       CHECK="name ...", TEST=name, CHANGED=1, SLOW=1 and REPEAT=5 choose the runtimes, how many at a time,
#                       which and how often
#   make install        install SimRun Dev into /Applications
#   make RELEASE=1 …    SimRun itself, in build/release, instead of SimRun Dev in build (tools/publish)
#   make format         clang-format the C and Objective-C lines changed since origin/main, uncommitted ones too
#   make help           print this list
#   make clean
#   make V=1 …          print the commands

include mk/common.mk
include src/sim/sim.mk
include src/host/host.mk
include tools/tools.mk
include tests/tests.mk

.DEFAULT_GOAL := all
.PHONY: all core host sim tools test-apps showcase test-programs test-bundles tests check install format help clean
all: core
core: $(APP) $(BIN)/simrun
host: $(BIN)/simrund $(BIN)/simrun $(BIN)/simbox
sim: $(BIN)/simns $(SIMLIBS)
tools: $(TOOLS)
test-apps: $(TEST_APPS)
showcase: $(APPS)/Showcase.app
test-programs: $(TEST_PROGS)
test-bundles: $(XCTEST_FIXTURES)
tests: test-apps test-programs test-bundles
check:
	@$$(command -v build-slot) $(MAKE) --no-print-directory core tests
	@tests/check.py $(if $(RUNTIME),--runtime "$(RUNTIME)") $(if $(JOBS),--jobs $(JOBS)) $(if $(TEST),--test "$(TEST)") $(if $(REPEAT),--repeat $(REPEAT)) $(if $(CHANGED),--changed) $(if $(SLOW),--slow) $(CHECK)

# the headers each object read (mk/common.mk)
-include $(OBJS:.o=.d)

# Install the built bundle into /Applications. ditto keeps the ad-hoc signature.
# A running SimRun must be quit first; the installed bundle is replaced in place.
INSTALLED = /Applications/$(shell plutil -extract CFBundleName raw $(APP_INFO)).app
install: $(APP)
	@if pgrep -qf "^$(INSTALLED)/"; then \
	  echo "$(INSTALLED) is running. Quit it, then run make install again." >&2; \
	  exit 1; \
	fi
	@rm -rf "$(INSTALLED)"
	@ditto $(APP) "$(INSTALLED)"
	@echo "installed $(INSTALLED)"

# Lines and not files: most files were never formatted as a whole.
CLANG_FORMAT = $(shell xcrun -f clang-format)
NEW_SOURCES  = $(shell git ls-files -o --exclude-standard '*.[chm]')
format:
	@git diff -U0 --no-color $$(git merge-base origin/main HEAD) -- '*.[chm]' | \
	  $(dir $(CLANG_FORMAT))clang-format-diff.py -p1 -i -binary $(CLANG_FORMAT)
	@$(if $(NEW_SOURCES),$(CLANG_FORMAT) -i $(NEW_SOURCES))

help:
	@sed -n '/^include/q; s/^#   //p' Makefile

clean:
	rm -rf $(BUILD)
