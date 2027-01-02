# SkyRoom — build everything into build/. Each part's rules are in a fragment next to it (src/script/script.mk, src/keychain/keychain.mk,
# src/mac/mac.mk, src/sim/sim.mk, src/host/host.mk, tools/tools.mk, tests/tests.mk), sharing mk/common.mk. They are one dependency graph, so a goal
# builds only what it needs, and -j works across all of it.
#   make                equivalent to `make core`
#   make core           SkyRoom.app (server + interface, simns, injected xpcservices.dylib and app.dylib, fake
#                       SimFramebuffer) and the skyroom CLI
#   make host           skyroomd and skyroom (build/bin; skyroomd runs from there too)
#   make sim            the sim side, for the iOS Simulator (build/bin/simns, build/lib)
#   make tools          tools for working on SkyRoom (build/bin)
#   make test-apps      sample/test apps (build/apps)
#   make showcase       just the Showcase app (build/apps/Showcase.app)
#   make test-programs  test programs (build/tests)
#   make test-bundles   test bundles for `skyroom test` (build/xctest)
#   make tests          test apps, test programs and test bundles
#   make core tests tools  compile everything, without running the checks
#   make check          build all of that and run the checks (tests/checks, docs/checks.md); RUNTIME=27.2,26.5, JOBS=2,
#                       CHECK="name ...", TEST=name, CHANGED=1, SLOW=1, MAC=0, REPEAT=5 and BASE=1 choose the runtimes, how many at a
#                       time, which, how often and whether on origin/main too
#   make install        install SkyRoom Dev into /Applications
#   make RELEASE=1 …    SkyRoom itself, in build/release, instead of SkyRoom Dev in build (tools/publish)
#   make help           print this list
#   make clean
#   make V=1 …          print the commands

include mk/common.mk
include src/script/script.mk
include src/keychain/keychain.mk
include src/log/log.mk
include src/reload/reload.mk
include src/mac/mac.mk
include src/sim/sim.mk
include src/host/host.mk
include tools/tools.mk
include tests/tests.mk

.DEFAULT_GOAL := all
.PHONY: all core host sim tools test-apps showcase test-programs test-bundles tests check install help clean
all: core
core: $(APP) $(BIN)/skyroom
host: $(BIN)/skyroomd $(BIN)/skyroom $(BIN)/simbox
sim: $(BIN)/simns $(SIMLIBS)
tools: $(TOOLS)
test-apps: $(TEST_APPS)
showcase: $(APPS)/Showcase.app
test-programs: $(TEST_PROGS)
test-bundles: $(XCTEST_FIXTURES)
tests: test-apps test-programs test-bundles
check: core tests
	@tests/check.py $(if $(RUNTIME),--runtime "$(RUNTIME)") $(if $(JOBS),--jobs $(JOBS)) $(if $(TEST),--test "$(TEST)") $(if $(REPEAT),--repeat $(REPEAT)) $(if $(CHANGED),$(if $(filter 1,$(CHANGED)),--changed,--files "$(CHANGED)")) $(if $(SLOW),--slow) $(if $(BASE),--base) $(if $(filter 0,$(MAC)),--no-mac) $(CHECK)

# the headers each object read (mk/common.mk)
-include $(OBJS:.o=.d)

# Install the built bundle into /Applications. ditto keeps the ad-hoc signature.
# A running SkyRoom must be quit first; the installed bundle is replaced in place.
INSTALLED = /Applications/$(shell plutil -extract CFBundleName raw $(APP_INFO)).app
install: $(APP)
	@if pgrep -qf "^$(INSTALLED)/"; then \
	  echo "$(INSTALLED) is running. Quit it, then run make install again." >&2; \
	  exit 1; \
	fi
	@rm -rf "$(INSTALLED)"
	@ditto $(APP) "$(INSTALLED)"
	@echo "installed $(INSTALLED)"

help:
	@sed -n '/^include/q; s/^#   //p' Makefile

clean:
	rm -rf $(BUILD)
