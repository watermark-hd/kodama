# libwebp(読み込み部分のみ)

- 版: 1.6.0 (https://chromium.googlesource.com/webm/libwebp / コミット 4fa21912338357f89e4fd51cf2368325b59e9bd9)
- WebP画像の表示に必要なファイル(dec/demuxと、それが使うdsp/utils)だけを、変更せずにコピーしたもの。
  書き込み(エンコード)とSIMD(SSE/NEON等)の処理は含めていない
  (`encode.h`と`palette.*`は、読み込み側の共通部品から参照されるため入っている)。
- ライセンスはCOPYING(BSD 3-Clause)とPATENTSを参照。アプリにも同梱している。
