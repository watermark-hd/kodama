# コダマ (Kodama)

A lightweight 3-pane web reader for PowerPC Macs (G3/G4/G5) running Mac OS X 10.4 Tiger.

[日本語](#日本語) | [English](#english)

---

## 日本語

PowerPC Mac (G3/G4/G5) 上の Mac OS X 10.4 Tiger 向け、超軽量3ペイン型Webリーダーです。
WebKitを使わず、記事本文を構造化して読みやすく表示することに特化しています。

### ダウンロード

ビルド済みのアプリはこちら → **[Releasesページ](https://github.com/watermark-hd/kodama/releases/latest)**
最新版の`Kodama-x.x.x.zip`をダウンロードして展開し、`Kodama.app`を「アプリケーション」フォルダに
ドラッグするだけで使えます(ビルド不要)。上部の緑の「Code」ボタンの「Download ZIP」は
ソースコードのみなので、そちらではありません。

### これは何か

現代のWebページはJavaScript・広告・巨大な画像だらけで、当時のPowerPC Macでは
まともに開けません。コダマはそれらを一切読み込まず、libxml2でHTMLを解析して
「見出し・本文・画像リンク」だけを抽出し、OS標準のCocoaコンポーネントに
直接描画します。JavaScriptもCSSも実行しないため、G3 450MHz機でも軽快に動作する
ことを目標にしています。

- 左ペイン: 見出し(h1〜h3)の一覧。クリックで本文の該当箇所へジャンプ、
  または(見出しがリンクの場合は)別記事へ直接遷移
- 中央ペイン: 記事本文。画像は`[ 画像N を表示 ]`というリンクに置き換わり、
  クリックした時だけ読み込む(JPEG/PNG/GIFのほか、WebPにも対応)
- 右ペイン: クリックした画像のプレビュー。普段は隠れている「隠れ3ペイン」方式
- アドレスバー下に折りたたみ式のブックマークバー
- 「フォント」メニューで本文の書体(ゴシック体/明朝体/丸ゴシック体)と文字サイズを変更可能
  (⌘+ / ⌘- / ⌘0)。設定は次回起動時も保持され、青空文庫などの長い文章を読むのにも向きます
- 「移動」メニューとショートカット: 戻る ⌘[ (または⌘←)、進む ⌘] (または⌘→)、
  再読み込み ⌘R、URL欄を選択 ⌘L。⌘←/⌘→はURL欄で入力中は通常のカーソル移動になります
- 日本語/英語のUI切り替え(初回はMacの言語設定に合わせ、選んだ言語は次回も保持)
- ファイルダウンロード(.dmg/.zip/.pdf等)は実際のレスポンスヘッダから判定し、
  保存ダイアログで保存。ダウンロード中は「▼ブックマーク」の帯の右側に進捗バーと
  「7.3 MB / 12.0 MB」を表示。種類を知らせない古いサーバーでも、拡張子と中身から判定します

### 動作要件

- Mac OS X 10.4 (Tiger)、PowerPC G3/G4/G5
- モダンなHTTPS(TLS1.2/1.3)通信用の`curl`(LibreSSL静的リンク・PPC)を
  アプリに同梱しているため、追加のインストールは不要です。Tiger標準の
  システムcurl(OpenSSLが古い)は使いません。
- MacPorts / Tigerbrew で新しい`curl`を導入済みの場合は、同梱版が使えない
  ときのフォールバックとして自動的に利用します(`/opt/local/bin/curl` →
  `/usr/local/bin/curl` の順)。
- 自分で管理しているcurl(MacPortsで更新しているものなど)を使いたい場合は、
  アプリケーションメニューの「curl」→「別のcurlを選択…」で指定できます。
  「内蔵のcurlを使う」でいつでも同梱版に戻せます。

### ビルド方法

Xcodeプロジェクトは使わず、Makefileだけで完結します。PowerPC実機(または実機と
SSH接続できる環境)で以下を実行してください。

```sh
make app   # build/Kodama.app が生成されます
make run   # ビルドして起動
```

Xcode 2.5相当のgcc 4.0.0を前提にしています。開発は別のMac(Apple Silicon/Intel)で
行い、`rsync`でPowerPC実機へ転送してビルドする、という運用を想定しています。

### 既知の制限

- HTMLフォーム(検索ボックス等)には対応していません。URL欄に検索語を入力すると
  DuckDuckGoのHTML版検索(`html.duckduckgo.com`)に問い合わせる簡易対応のみです
- サイトごとのナビゲーション除外は簡易的なヒューリスティックのため、
  レイアウトによっては広告・メニュー等が本文に混ざることがあります

---

## English

An ultra-lightweight 3-pane web reader for PowerPC Macs (G3/G4/G5) running Mac OS X
10.4 Tiger. Built without WebKit, focused on turning article pages into a
structured, readable layout.

### Download

Get the pre-built app here → **[Releases page](https://github.com/watermark-hd/kodama/releases/latest)**
Download the latest `Kodama-x.x.x.zip`, unzip it, and drag `Kodama.app` into your
Applications folder — no build required. The green "Code" button's "Download ZIP"
above is source code only, not this.

### What is this

Modern web pages are full of JavaScript, ads, and huge images that a PowerPC Mac
from the mid-2000s simply cannot handle. Kodama loads none of that: it parses the
raw HTML with libxml2, extracts only headings, body text, and image links, and
draws them directly with stock Cocoa components. No JavaScript, no CSS engine —
the goal is to stay usable even on a 450MHz G3.

- Left pane: a list of headings (h1–h3). Click to jump to that spot in the body,
  or to navigate straight to another article if the heading is itself a link
- Center pane: the article body. Images are replaced with `[ Show image N ]`
  links and only fetched on click (JPEG, PNG, GIF, and WebP)
- Right pane: a preview of whichever image you clicked. Hidden by default —
  a "hidden third pane" layout
- A collapsible bookmark bar under the address bar
- A Font menu for the body text: Gothic, Mincho (serif), or Round Gothic, plus text size
  (Cmd + / Cmd - / Cmd 0). Settings are remembered — handy for long reads such as Aozora Bunko
- A Go menu with shortcuts: Back Cmd-[ (or Cmd-Left), Forward Cmd-] (or Cmd-Right),
  Reload Cmd-R, Select Address Bar Cmd-L. Cmd-Left/Right still move the cursor while
  you're typing in the address bar
- Japanese/English UI switch, live at runtime (follows your Mac's language at first launch,
  and your choice is remembered)
- File downloads (.dmg/.zip/.pdf/etc.) are detected from the actual response
  headers and saved via a save dialog. While downloading, a progress bar and
  "7.3 MB / 12.0 MB" appear on the right of the bookmarks strip. Old servers
  that send no Content-Type are handled by checking the file extension and data

### Requirements

- Mac OS X 10.4 (Tiger), PowerPC G3/G4/G5
- No extra install needed: a modern `curl` (PPC, statically linked against
  LibreSSL) is bundled inside the app for real TLS 1.2/1.3 HTTPS. Tiger's stock
  system `curl` (ancient OpenSSL) is not used.
- If you already have a newer `curl` from MacPorts / Tigerbrew, it is used
  automatically as a fallback when the bundled copy is unavailable
  (`/opt/local/bin/curl`, then `/usr/local/bin/curl`).
- To use your own `curl` (for example one you keep updated with MacPorts),
  choose Kodama menu > curl > "Choose Another curl...". "Use Built-in curl"
  switches back to the bundled copy at any time.

### Building

No Xcode project — just a Makefile. Run this on real PowerPC hardware (or
something you can SSH into):

```sh
make app   # produces build/Kodama.app
make run   # build and launch
```

Assumes gcc 4.0.0 (the compiler that shipped with Xcode 2.5). The intended
workflow is: edit on a separate, modern Mac, `rsync` the source over to the
PowerPC machine, and build there.

### Known limitations

- No HTML form support (e.g. search boxes on a page). Typing a non-URL string
  into the address bar falls back to DuckDuckGo's HTML search endpoint
  (`html.duckduckgo.com`) instead
- Per-site navigation stripping is a simple heuristic, so ads/menus can still
  leak into the article body depending on how a given site is marked up

---

## License / ライセンス

MIT License

WebP画像の表示に [libwebp](https://chromium.googlesource.com/webm/libwebp) (BSD 3-Clause、`third_party/libwebp`)を使用しています。
WebP decoding uses [libwebp](https://chromium.googlesource.com/webm/libwebp) (BSD 3-Clause, in `third_party/libwebp`).
