#import <Cocoa/Cocoa.h>

/*
 * curlバイナリをNSTask経由で起動し、非同期でURLを取得するクラス。
 * OS X 10.4標準のNSURLConnectionは現代のTLS1.2/1.3ハンドシェイクに
 * 失敗するため、MacPorts等で導入したモダンなcurlバイナリに丸投げする。
 *
 * このgcc(4.0.0)にはblocks/GCDが無いため、NSTaskDidTerminateNotification
 * と NSFileHandleReadCompletionNotification によるdelegateコールバック
 * パターンで非同期化する。
 *
 * 1回のfetchURL:context:呼び出しにつき1つのインスタンスを使うこと
 * (内部でNSTask/NSPipeの状態を1リクエスト分だけ保持する設計)。
 * 非同期処理が完了するまでは自分自身を保持(retain)するため、
 * 呼び出し側が参照を捨てても問題ない。
 */

@class CurlTaskRunner;

@protocol CurlTaskRunnerDelegate
- (void)curlTaskRunner:(CurlTaskRunner *)runner didFinishWithData:(NSData *)data context:(id)context;
- (void)curlTaskRunner:(CurlTaskRunner *)runner didFailWithError:(NSString *)message context:(id)context;
@end

/* 任意で実装する通知。レスポンスがファイルのダウンロードだと分かった場合だけ、
 * 受信中に0.25秒に1回まで呼ばれる。expectedはサーバーが大きさを
 * 知らせてこない場合は-1。 */
@interface NSObject (CurlTaskRunnerProgress)
- (void)curlTaskRunner:(CurlTaskRunner *)runner receivedBytes:(long long)received
         expectedBytes:(long long)expected context:(id)context;
@end

@interface CurlTaskRunner : NSObject
{
    id<CurlTaskRunnerDelegate> delegate;
    NSTask *task;
    NSMutableData *receivedData;
    NSURL *requestURL;
    id requestContext;
    BOOL didTerminate;
    BOOL didReachEOF;
    int terminationStatus;

    NSString *headerFilePath;
    NSString *responseContentType;
    NSString *responseSuggestedFilename;
    BOOL responseIsAttachment;

    /* ダウンロードの進み具合の通知用 */
    long long expectedContentLength; /* Content-Length。不明なら-1 */
    int progressState;               /* 0=未判定 1=ダウンロード 2=ページ(通知しない) */
    NSTimeInterval lastProgressTime;
}

/* ユーザーが選んだcurlのパスを保存するNSUserDefaultsのキー */
extern NSString * const PWRCurlPathKey;

/* 使えるcurlバイナリのパスを探す。優先順位は
 *   1. ユーザーがメニューで選んだcurl(実行できる場合のみ)
 *   2. アプリ同梱版(Contents/Resources/curl、LibreSSL静的リンク)
 *   3. /opt/local/bin/curl (MacPorts)
 *   4. /usr/local/bin/curl (Tigerbrew/手動)
 *   5. Tigerbrewのportable-curl
 * 見つからなければnilを返す(通常は同梱版があるので発生しない)。 */
+ (NSString *)detectCurlPath;

/* ユーザーが選んだcurlのパス。未設定、または実行できなければnil */
+ (NSString *)userCurlPath;

/* ユーザーが選んだcurlを保存する。nilを渡すと解除して同梱版に戻す */
+ (void)setUserCurlPath:(NSString *)path;

/* pathがアプリ同梱のcurlかどうか */
+ (BOOL)isBundledCurlPath:(NSString *)path;

/* pathのプログラムを`--version`付きで実行し、curlなら1行目
 * (例: "curl 8.11.1 (powerpc-apple-darwin8) ...")を返す。
 * curlでない、実行できない、5秒以内に終わらない場合はnil。 */
+ (NSString *)versionLineOfCurlAtPath:(NSString *)path;

- (id)initWithDelegate:(id<CurlTaskRunnerDelegate>)aDelegate;

/* 非同期でURLを取得する。完了/失敗はdelegateに通知される。 */
- (void)fetchURL:(NSURL *)url context:(id)context;

/* 画像の取得用。refererURLには画像が載っているページのURLを渡す(nil可) */
- (void)fetchImageURL:(NSURL *)url refererURL:(NSURL *)refererURL context:(id)context;

/* フォームの1項目をPOSTで送る(値はcurlがURLエンコードする) */
- (void)postFormToURL:(NSURL *)url name:(NSString *)name value:(NSString *)value context:(id)context;

/* 最終レスポンスのContent-Type(取れなかった場合はnil) */
- (NSString *)responseContentType;

/* 取得完了後(didFinishWithData:context:内)でのみ有効。
 * レスポンスがHTMLページではなくファイルダウンロードらしいかどうかを、
 * Content-Disposition: attachment / Content-Typeから判定する。
 * URLの拡張子だけでは/download/kodamaのような拡張子なしのダウンロード
 * ルートを判定できないため、実際のレスポンスヘッダを見て決める。
 * Content-Typeを返さないサーバーの場合だけ、URLの拡張子と
 * データの中身(バイナリかどうか)で判断する。 */
- (BOOL)responseLooksLikeDownloadForData:(NSData *)data;

/* Content-Dispositionのfilenameから取得したファイル名。無ければnil。 */
- (NSString *)responseSuggestedFilename;

@end
