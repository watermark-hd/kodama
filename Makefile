# コダマ(Kodama) ビルド設定
# PowerMac G4 (Mac OS X 10.4 Tiger) 上のXcode 2.5付属gcc/ldでのビルドを前提とする。
# Xcodeプロジェクトファイルは使わず、SSH越しに `make` だけで完結させる。

APP_NAME   = Kodama
BUILD_DIR  = build
APP_BUNDLE = $(BUILD_DIR)/$(APP_NAME).app
CONTENTS   = $(APP_BUNDLE)/Contents
MACOS_DIR  = $(CONTENTS)/MacOS
RES_DIR    = $(CONTENTS)/Resources

CC      ?= gcc
# G4実機(Tiger)上でネイティブビルドするため、デプロイターゲット指定は不要
# (このgcc 4.0.0はcc1objで-mmacosx-version-minを受け付けない)
# G4実機で/System/Library配下のCocoa.framework/Headersシンボリックリンクが
# 失われ`Cocoa/Cocoa.h`が見つからなくなる事象を確認した(2026-09-16)。
# システム側は直接いじらず、10.4uSDKがある場合だけ-isysrootで明示指定する。
# 開発機(モダンmacOS)にはこのSDKが無いため、その場合は付与せず素の
# システムフレームワークを使う(従来通り)。
TIGER_SDK := /Developer/SDKs/MacOSX10.4u.sdk
ifneq ($(wildcard $(TIGER_SDK)),)
SYSROOT_FLAG = -isysroot $(TIGER_SDK)
endif
CFLAGS  = -Wall -Isrc -Ithird_party/libwebp/src -I/usr/include/libxml2 $(SYSROOT_FLAG)
LDFLAGS = -framework Cocoa -lxml2

SRC_DIR = src
SOURCES = $(SRC_DIR)/main.m $(SRC_DIR)/AppController.m $(SRC_DIR)/HTMLParserEngine.m \
          $(SRC_DIR)/CurlTaskRunner.m $(SRC_DIR)/PWRLocalization.m \
          $(SRC_DIR)/PWRWebPImage.m
OBJECTS = $(SOURCES:.m=.o)

# WebP画像の読み込み用(libwebpのデコーダー部分のみ。詳細はREADME.kodama.md)
WEBP_DIR     = third_party/libwebp
WEBP_SOURCES = $(wildcard $(WEBP_DIR)/src/dec/*.c $(WEBP_DIR)/src/demux/*.c \
                          $(WEBP_DIR)/src/dsp/*.c $(WEBP_DIR)/src/utils/*.c)
WEBP_OBJECTS = $(WEBP_SOURCES:.c=.o)

PARSER_TEST_BIN = $(BUILD_DIR)/parse-test
PARSER_SOURCES  = src/HTMLParserEngine.m src/PWRLocalization.m tools/parse_test.m

CURL_TEST_BIN     = $(BUILD_DIR)/curl-test
CURL_TEST_SOURCES = src/CurlTaskRunner.m src/PWRLocalization.m tools/curl_test.m

.PHONY: all app run clean check-libxml2 test-parser test-curl

all: app

app: $(MACOS_DIR)/$(APP_NAME) $(CONTENTS)/Info.plist $(RES_DIR)/Kodama.icns \
     $(RES_DIR)/curl $(RES_DIR)/cacert.pem $(RES_DIR)/libwebp-LICENSE.txt

$(MACOS_DIR)/$(APP_NAME): $(OBJECTS) $(WEBP_OBJECTS)
	@mkdir -p $(MACOS_DIR)
	$(CC) $(OBJECTS) $(WEBP_OBJECTS) $(LDFLAGS) -o $@

$(CONTENTS)/Info.plist: Resources/Info.plist
	@mkdir -p $(CONTENTS)
	cp $< $@

$(RES_DIR)/Kodama.icns: Resources/Kodama.icns
	@mkdir -p $(RES_DIR)
	cp $< $@

# モダンなHTTPS(TLS1.2/1.3)用にビルドしたcurl(LibreSSL静的リンク・PPC)を
# アプリに同梱する。Tiger素の環境ではMacPorts/Tigerbrewが無いため、
# CurlTaskRunnerはまずこの同梱版を使う。cacert.pemはそのCA証明書。
$(RES_DIR)/curl: Resources/curl
	@mkdir -p $(RES_DIR)
	cp $< $@
	chmod 755 $@

$(RES_DIR)/cacert.pem: Resources/cacert.pem
	@mkdir -p $(RES_DIR)
	cp $< $@

# libwebpのライセンス(BSD)は、バイナリ配布時に著作権表示の同梱を求めている
$(RES_DIR)/libwebp-LICENSE.txt: $(WEBP_DIR)/COPYING $(WEBP_DIR)/PATENTS
	@mkdir -p $(RES_DIR)
	cat $(WEBP_DIR)/COPYING $(WEBP_DIR)/PATENTS > $@

# 画像の展開は計算量が多いため、ここだけ最適化を有効にする
$(WEBP_DIR)/%.o: $(WEBP_DIR)/%.c
	$(CC) -O2 -I$(WEBP_DIR) $(SYSROOT_FLAG) -c $< -o $@

%.o: %.m
	$(CC) $(CFLAGS) -c $< -o $@

run: app
	open $(APP_BUNDLE)

clean:
	rm -rf $(BUILD_DIR) $(SRC_DIR)/*.o $(WEBP_OBJECTS)

# Phase 0: libxml2がTigerに標準搭載されているかの疎通確認
check-libxml2:
	@mkdir -p $(BUILD_DIR)
	$(CC) -I/usr/include/libxml2 tools/check_libxml2.c -lxml2 -o $(BUILD_DIR)/check-libxml2
	$(BUILD_DIR)/check-libxml2

# Phase 1: HTMLParserEngineをGUI無しで単体テスト
# 例: make test-parser FILE=tools/sample.html
test-parser: $(PARSER_TEST_BIN)
	@if [ -z "$(FILE)" ]; then echo "FILEを指定してください 例: make test-parser FILE=tools/sample.html"; exit 1; fi
	$(PARSER_TEST_BIN) $(FILE) $(BASE)

$(PARSER_TEST_BIN): $(PARSER_SOURCES) src/HTMLParserEngine.h
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) $(PARSER_SOURCES) $(LDFLAGS) -o $@

# Phase 2: CurlTaskRunnerをGUI無しで単体テスト(実際にHTTPSサイトを取得する)
# 例: make test-curl URL=https://example.com
test-curl: $(CURL_TEST_BIN)
	@if [ -z "$(URL)" ]; then echo "URLを指定してください 例: make test-curl URL=https://example.com"; exit 1; fi
	$(CURL_TEST_BIN) $(URL)

$(CURL_TEST_BIN): $(CURL_TEST_SOURCES) src/CurlTaskRunner.h
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) $(CURL_TEST_SOURCES) $(LDFLAGS) -o $@
