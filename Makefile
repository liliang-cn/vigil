# 用 swiftc 直接编，没有 SwiftPM。
#
# 为什么不用 SPM：这台 Mac 的 CommandLineTools 里 libPackageDescription.dylib
# 和 PackageDescription.swiftmodule 是两次不同的安装装上的，任何 tools-version
# 的 manifest 都链接失败。而 vigil 零依赖、单二进制，SPM 带来的只有这一个故障点。
# brew 那边发的是预编译二进制，用户从来不需要构建。

SWIFTC  := swiftc
BUILD   := .build
MIN_OS  := 13.0

CORE    := $(wildcard Sources/VigilCore/*.swift)
CLI     := $(wildcard Sources/vigil/*.swift)
TESTS   := $(wildcard Tests/*.swift)

ARCHS   := arm64 x86_64

.PHONY: all build test universal clean install fmt

all: build

# ── 本机构建 ────────────────────────────────────────────────
build: $(BUILD)/vigil

$(BUILD):
	@mkdir -p $(BUILD)

# VigilCore 编成静态库 + swiftmodule，模块边界是真的，不是靠约定。
$(BUILD)/libVigilCore.a: $(CORE) | $(BUILD)
	$(SWIFTC) -O -emit-library -static \
		-emit-module -module-name VigilCore \
		-emit-module-path $(BUILD)/VigilCore.swiftmodule \
		-o $@ $(CORE)

$(BUILD)/vigil: $(BUILD)/libVigilCore.a $(CLI)
	$(SWIFTC) -O -I $(BUILD) -L $(BUILD) -lVigilCore -o $@ $(CLI)

# ── 测试 ────────────────────────────────────────────────────
test: $(BUILD)/vigil-tests
	@$(BUILD)/vigil-tests

$(BUILD)/vigil-tests: $(BUILD)/libVigilCore.a $(TESTS)
	$(SWIFTC) -I $(BUILD) -L $(BUILD) -lVigilCore -o $@ $(TESTS)

# ── 发布用的 universal 二进制 ───────────────────────────────
universal: $(BUILD)/vigil-universal

define ARCH_RULES
$(BUILD)/$(1)/libVigilCore.a: $(CORE)
	@mkdir -p $(BUILD)/$(1)
	$(SWIFTC) -O -target $(1)-apple-macos$(MIN_OS) \
		-emit-library -static -emit-module -module-name VigilCore \
		-emit-module-path $(BUILD)/$(1)/VigilCore.swiftmodule \
		-o $$@ $(CORE)

$(BUILD)/$(1)/vigil: $(BUILD)/$(1)/libVigilCore.a $(CLI)
	$(SWIFTC) -O -target $(1)-apple-macos$(MIN_OS) \
		-I $(BUILD)/$(1) -L $(BUILD)/$(1) -lVigilCore -o $$@ $(CLI)
endef
$(foreach a,$(ARCHS),$(eval $(call ARCH_RULES,$(a))))

$(BUILD)/vigil-universal: $(foreach a,$(ARCHS),$(BUILD)/$(a)/vigil)
	lipo -create -output $@ $^
	@lipo -info $@

# ── 其它 ────────────────────────────────────────────────────
install: build
	install -d $(DESTDIR)/usr/local/bin
	install -m 755 $(BUILD)/vigil $(DESTDIR)/usr/local/bin/vigil

clean:
	rm -rf $(BUILD)
