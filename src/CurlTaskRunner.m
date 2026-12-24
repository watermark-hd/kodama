#import "CurlTaskRunner.h"
#include <stdlib.h>
#import "PWRCompat.h"
#import "PWRLocalization.h"

@interface CurlTaskRunner (PWRPrivate)
- (void)finalizeIfReady;
- (void)parseResponseHeaders;
- (void)parseHeaderText:(NSString *)headerText;
- (void)reportProgress;
- (void)fetchURL:(NSURL *)url context:(id)context extraArguments:(NSArray *)extraArguments;
+ (NSString *)bundledCurlPath;
+ (NSString *)bundledCABundlePath;
@end

NSString * const PWRCurlPathKey = @"PWRCurlPath";

static BOOL PWRDataLooksLikeFile(NSData *data, NSURL *url);

@implementation CurlTaskRunner

/* アプリに同梱したcurl(LibreSSL静的リンク・モダンTLS対応)のパス。
 * 実行権限が無い/存在しない場合はnil。GUI無しのCLIテスト時は
 * mainBundleにResourcesが無いため自然にnilになりシステム探索へ回る。 */
+ (NSString *)bundledCurlPath {
    NSString *path = [[NSBundle mainBundle] pathForResource:@"curl" ofType:nil];
    if (path && [[NSFileManager defaultManager] isExecutableFileAtPath:path]) {
        return path;
    }
    return nil;
}

/* 同梱curlに渡すCA証明書(cacert.pem)のパス。無ければnil。 */
+ (NSString *)bundledCABundlePath {
    NSString *path = [[NSBundle mainBundle] pathForResource:@"cacert" ofType:@"pem"];
    if (path && [[NSFileManager defaultManager] isReadableFileAtPath:path]) {
        return path;
    }
    return nil;
}

+ (NSString *)userCurlPath {
    NSString *path = [[NSUserDefaults standardUserDefaults] stringForKey:PWRCurlPathKey];
    if ([path length] > 0 && [[NSFileManager defaultManager] isExecutableFileAtPath:path]) {
        return path;
    }
    return nil;
}

+ (void)setUserCurlPath:(NSString *)path {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([path length] > 0) {
        [defaults setObject:path forKey:PWRCurlPathKey];
    } else {
        [defaults removeObjectForKey:PWRCurlPathKey];
    }
    [defaults synchronize];
}

+ (BOOL)isBundledCurlPath:(NSString *)path {
    NSString *bundled = [self bundledCurlPath];
    return (path != nil && bundled != nil && [path isEqualToString:bundled]);
}

+ (NSString *)versionLineOfCurlAtPath:(NSString *)path {
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:path]) {
        return nil;
    }

    NSTask *check = [[NSTask alloc] init];
    NSPipe *outPipe = [NSPipe pipe];
    [check setLaunchPath:path];
    [check setArguments:[NSArray arrayWithObject:@"--version"]];
    [check setStandardOutput:outPipe];
    [check setStandardError:[NSPipe pipe]];

    /* NS_DURING(setjmp)をまたいで値を保つためvolatileにする */
    NSString * volatile line = nil;
    NS_DURING
        [check launch];

        /* curl以外のプログラムを選ばれて終わらない場合に備え、5秒で打ち切る */
        NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:5.0];
        while ([check isRunning] && [limit timeIntervalSinceNow] > 0) {
            [NSThread sleepUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        }
        if ([check isRunning]) {
            [check terminate];
        } else {
            /* 終了コードは見ない(Tiger標準のcurl 7.16は--versionでも2を返す)。
             * 出力の1行目が"curl "で始まるかで判定する */
            NSData *data = [[outPipe fileHandleForReading] readDataToEndOfFile];
            NSString *text = [[[NSString alloc] initWithData:data encoding:NSASCIIStringEncoding] autorelease];
            NSString *first = [[text componentsSeparatedByString:@"\n"] objectAtIndex:0];
            if ([first hasPrefix:@"curl "]) {
                line = first;
            }
        }
    NS_HANDLER
        /* 実行形式でないファイル等はlaunchで例外になる。curlではないものとして扱う */
        line = nil;
    NS_ENDHANDLER

    [check release];
    return line;
}

+ (NSString *)detectCurlPath {
    NSFileManager *fm = [NSFileManager defaultManager];

    /* ユーザーがメニューで選んだcurlがあれば最優先(MacPorts版を自分で
     * 更新して使いたい人向け)。消された等で実行できなければ無視して次へ。 */
    NSString *userPath = [self userCurlPath];
    if (userPath) {
        return userPath;
    }

    /* 次に同梱版。Tiger素の環境(MacPorts/Tigerbrew無し)でも
     * 「ダウンロードして起動するだけ」で動かすため。 */
    NSString *bundled = [self bundledCurlPath];
    if (bundled) {
        return bundled;
    }

    NSArray *candidates = [NSArray arrayWithObjects:
        @"/opt/local/bin/curl",   /* MacPorts */
        @"/usr/local/bin/curl",   /* Tigerbrew(brew install curl)/手動インストール */
        nil];
    NSEnumerator *e = [candidates objectEnumerator];
    NSString *path;
    while ((path = [e nextObject])) {
        if ([fm isExecutableFileAtPath:path]) {
            return path;
        }
    }

    /* Tigerbrewが`brew doctor`実行時などに自前で取得する「ポータブルcurl」。
     * バージョン番号を含むディレクトリ名なので固定パスにせず走査する
     * (例: .../vendor/portable-curl/7.58.0-1/bin/curl) */
    NSString *vendorDir = @"/usr/local/Library/Homebrew/vendor/portable-curl";
    NSArray *versions = [fm directoryContentsAtPath:vendorDir];
    NSEnumerator *ve = [versions objectEnumerator];
    NSString *version;
    while ((version = [ve nextObject])) {
        NSString *candidate = [[vendorDir stringByAppendingPathComponent:version]
                                stringByAppendingPathComponent:@"bin/curl"];
        if ([fm isExecutableFileAtPath:candidate]) {
            return candidate;
        }
    }

    return nil;
}

- (id)initWithDelegate:(id<CurlTaskRunnerDelegate>)aDelegate {
    self = [super init];
    if (self) {
        delegate = aDelegate; /* weak参照。呼び出し側が生存を管理する */
    }
    return self;
}

- (void)dealloc {
    [task release];
    [receivedData release];
    [requestURL release];
    [requestContext release];
    [headerFilePath release];
    [responseContentType release];
    [responseSuggestedFilename release];
    [super dealloc];
}

- (void)fetchURL:(NSURL *)url context:(id)context {
    [self fetchURL:url context:context extraArguments:nil];
}

- (void)fetchImageURL:(NSURL *)url refererURL:(NSURL *)refererURL context:(id)context {
    /* 画像形式を出し分けるサーバーには、Tigerで表示できる形式を優先してもらう
     * (AVIF/SVGは表示できず、WebPは同梱のlibwebpで読めるがJPEGの方が軽い) */
    NSMutableArray *extra = [NSMutableArray arrayWithObjects:
        @"-H", @"Accept: image/jpeg,image/png,image/gif,*/*;q=0.1", nil];

    /* 参照元が無いと画像を返さないサイトがあるため、普通のブラウザと同じく
     * 参照元のサイト名だけ(パスは含めない)を送る */
    if ([[refererURL host] length] > 0) {
        [extra addObject:@"-e"];
        [extra addObject:[NSString stringWithFormat:@"%@://%@/", [refererURL scheme], [refererURL host]]];
    }
    [self fetchURL:url context:context extraArguments:extra];
}

- (void)postFormToURL:(NSURL *)url name:(NSString *)name value:(NSString *)value context:(id)context {
    NSArray *extra = [NSArray arrayWithObjects:
        @"-H", @"Content-Type: application/x-www-form-urlencoded;charset=UTF-8",
        @"--data-urlencode", [NSString stringWithFormat:@"%@=%@", name, value], nil];
    [self fetchURL:url context:context extraArguments:extra];
}

- (void)fetchURL:(NSURL *)url context:(id)context extraArguments:(NSArray *)extraArguments {
    NSString *curlPath = [CurlTaskRunner detectCurlPath];
    if (!curlPath) {
        NSString *msg = PWRL(@"curlNotFound");
        [delegate curlTaskRunner:self didFailWithError:msg context:context];
        return;
    }

    requestURL = [url retain];
    requestContext = [context retain];
    receivedData = [[NSMutableData alloc] init];
    didTerminate = NO;
    didReachEOF = NO;
    terminationStatus = 0;
    expectedContentLength = -1;
    progressState = 0;
    lastProgressTime = 0;

    /* レスポンスヘッダ(Content-Type/Content-Disposition)をファイルに
     * 書き出させる。標準出力(本文データ)とは別ファイルにすることで、
     * バイナリの本文データにヘッダ文字列が混入するのを避ける。 */
    headerFilePath = [[NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"kodama-headers-%@", [[NSProcessInfo processInfo] globallyUniqueString]]] retain];

    task = [[NSTask alloc] init];
    [task setLaunchPath:curlPath];

    NSMutableArray *args = [NSMutableArray arrayWithObjects:
        @"-sS",                 /* サイレント、ただしエラーは表示 */
        @"-L",                  /* リダイレクト追跡 */
        @"-D", headerFilePath,  /* レスポンスヘッダの書き出し先 */
        @"--max-time", @"30",
        /* サイト側の「対応ブラウザではありません」的な出し分け・警告を
         * 避けるため、モダンなFirefoxを名乗る。ダウンロード判定は
         * レスポンスヘッダ(Content-Disposition/Content-Type)ベースで
         * UAには依存しないため、この偽装が既存機能に影響することはない。 */
        @"-A", @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:109.0) Gecko/20100101 Firefox/121.0",
        nil];

    /* 同梱版curlを使う場合は、システムにCA証明書ストアが無い
     * (Tiger素の環境)可能性が高いので同梱のcacert.pemを明示的に渡す。
     * ユーザーが選んだcurlやMacPorts/Tigerbrew等のシステムcurlの場合は、
     * そちら側のCAストアを尊重して--cacertは渡さない。 */
    if ([CurlTaskRunner isBundledCurlPath:curlPath]) {
        NSString *caBundle = [CurlTaskRunner bundledCABundlePath];
        if (caBundle) {
            [args addObject:@"--cacert"];
            [args addObject:caBundle];
        }
    }

    if (extraArguments) {
        [args addObjectsFromArray:extraArguments];
    }
    [args addObject:[url absoluteString]];
    [task setArguments:args];

    NSPipe *outPipe = [NSPipe pipe];
    [task setStandardOutput:outPipe];
    [task setStandardError:[NSPipe pipe]]; /* エラーメッセージは今は破棄 */

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self
           selector:@selector(dataAvailable:)
               name:NSFileHandleReadCompletionNotification
             object:[outPipe fileHandleForReading]];
    [nc addObserver:self
           selector:@selector(taskTerminated:)
               name:NSTaskDidTerminateNotification
             object:task];

    /* 非同期処理が終わるまで自分自身を生かしておく(手動retain管理)。
     * finalizeIfReadyで対になるautoreleaseを呼ぶ。 */
    [self retain];

    [[outPipe fileHandleForReading] readInBackgroundAndNotify];
    [task launch];
}

- (void)dataAvailable:(NSNotification *)note {
    NSData *data = [[note userInfo] objectForKey:NSFileHandleNotificationDataItem];
    if ([data length] > 0) {
        [receivedData appendData:data];
        [self reportProgress];
        [[note object] readInBackgroundAndNotify];
    } else {
        /* 空データ = パイプのEOF。curlが全出力を書き終えたことを意味する */
        didReachEOF = YES;
        [self finalizeIfReady];
    }
}

- (void)taskTerminated:(NSNotification *)note {
    didTerminate = YES;
    terminationStatus = [task terminationStatus];
    [self finalizeIfReady];
}

/* タスク終了とパイプEOFの両方が揃うまで待つ。
 * 順序はOSやタイミングに依存するため、どちらか片方だけでは
 * 確定させない(取りこぼし・競合を避けるための待ち合わせ)。 */
- (void)finalizeIfReady {
    if (!didTerminate || !didReachEOF) {
        return;
    }

    [[NSNotificationCenter defaultCenter] removeObserver:self];

    if (terminationStatus == 0) {
        [self parseResponseHeaders];
        [delegate curlTaskRunner:self didFinishWithData:receivedData context:requestContext];
    } else {
        NSString *msg = [NSString stringWithFormat:PWRL(@"curlFailedFormat"), terminationStatus];
        [delegate curlTaskRunner:self didFailWithError:msg context:requestContext];
    }

    [self autorelease];
}

/* -Dで書き出させたヘッダファイルを読み、Content-Type/Content-Dispositionを
 * 拾う。-Lでリダイレクトを辿った場合はホップごとのヘッダが連続して
 * 書き込まれるため、後方のブロックほど上書きすることで最終レスポンスの
 * 値を採用する。 */
/* ヘッダファイルを文字列として読む(UTF-8で読めなければLatin-1で読む) */
static NSString *PWRReadHeaderFile(NSString *path) {
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (!text) {
        text = [NSString stringWithContentsOfFile:path encoding:NSISOLatin1StringEncoding error:NULL];
    }
    return text;
}

- (void)parseResponseHeaders {
    if (!headerFilePath) {
        return;
    }
    NSString *headerText = PWRReadHeaderFile(headerFilePath);
    [[NSFileManager defaultManager] removeFileAtPath:headerFilePath handler:nil];

    if (!headerText) {
        return;
    }
    [self parseHeaderText:headerText];
}

- (void)parseHeaderText:(NSString *)headerText {
    NSArray *lines = [headerText componentsSeparatedByString:@"\n"];
    NSEnumerator *le = [lines objectEnumerator];
    NSString *line;
    while ((line = [le nextObject])) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *lower = [trimmed lowercaseString];

        if ([lower hasPrefix:@"http/"]) {
            /* 新しいレスポンス(リダイレクトの次のホップ)の始まり。前のホップの
             * 値を引き継がないよう、ここで一旦リセットする */
            [responseContentType release];
            responseContentType = nil;
            [responseSuggestedFilename release];
            responseSuggestedFilename = nil;
            responseIsAttachment = NO;
            expectedContentLength = -1;
        } else if ([lower hasPrefix:@"content-length:"]) {
            /* -longLongValueはTiger(10.4)には無いためstrtollで読む */
            expectedContentLength = strtoll([[trimmed substringFromIndex:[@"content-length:" length]] UTF8String], NULL, 10);
            if (expectedContentLength <= 0) {
                expectedContentLength = -1;
            }
        } else if ([lower hasPrefix:@"content-type:"]) {
            NSString *value = [trimmed substringFromIndex:[@"content-type:" length]];
            [responseContentType release];
            responseContentType = [[value stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]] retain];
        } else if ([lower hasPrefix:@"content-disposition:"]) {
            responseIsAttachment = ([lower rangeOfString:@"attachment"].location != NSNotFound);

            NSRange filenameRange = [trimmed rangeOfString:@"filename=" options:NSCaseInsensitiveSearch];
            if (filenameRange.location != NSNotFound) {
                NSString *filenamePart = [trimmed substringFromIndex:NSMaxRange(filenameRange)];
                NSRange semiRange = [filenamePart rangeOfString:@";"];
                if (semiRange.location != NSNotFound) {
                    filenamePart = [filenamePart substringToIndex:semiRange.location];
                }
                filenamePart = [filenamePart stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceAndNewlineCharacterSet]];
                filenamePart = [filenamePart stringByTrimmingCharactersInSet:
                    [NSCharacterSet characterSetWithCharactersInString:@"\""]];
                [responseSuggestedFilename release];
                responseSuggestedFilename = [filenamePart retain];
            }
        }
    }
}

/* ヘッダファイルの最後のレスポンスが、本文の直前まで書き終わっているか。
 * リダイレクト(3xx)や100 Continueは本文の前の途中経過なので数えない */
static BOOL PWRFinalHeaderIsComplete(NSString *text) {
    NSRange last = [text rangeOfString:@"HTTP/" options:NSBackwardsSearch];
    if (last.location == NSNotFound) {
        return NO;
    }
    NSString *block = [text substringFromIndex:last.location];
    if ([block rangeOfString:@"\r\n\r\n"].location == NSNotFound &&
        [block rangeOfString:@"\n\n"].location == NSNotFound) {
        return NO;
    }
    NSArray *parts = [block componentsSeparatedByString:@" "];
    if ([parts count] < 2) {
        return NO;
    }
    int status = [[parts objectAtIndex:1] intValue];
    return !(status < 200 || (status >= 300 && status < 400));
}

/* 受信のたびに呼ばれる。最初にダウンロードかどうかを一度だけ判定し、
 * ダウンロードの場合だけ、間引きながら進み具合をdelegateに知らせる */
- (void)reportProgress {
    if (progressState == 2) {
        return;
    }
    if (progressState == 0) {
        NSString *text = headerFilePath ? PWRReadHeaderFile(headerFilePath) : nil;
        if (text && PWRFinalHeaderIsComplete(text)) {
            [self parseHeaderText:text];
            progressState = [self responseLooksLikeDownloadForData:receivedData] ? 1 : 2;
        } else if ([receivedData length] >= 65536) {
            /* ヘッダがまだ読めない場合でも、ある程度届いたら中身で判断する */
            progressState = PWRDataLooksLikeFile(receivedData, requestURL) ? 1 : 2;
        }
        if (progressState != 1) {
            return;
        }
    }

    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - lastProgressTime < 0.25) {
        return;
    }
    lastProgressTime = now;
    if ([(id)delegate respondsToSelector:@selector(curlTaskRunner:receivedBytes:expectedBytes:context:)]) {
        [(id)delegate curlTaskRunner:self receivedBytes:(long long)[receivedData length]
                       expectedBytes:expectedContentLength context:requestContext];
    }
}

/* Content-Typeが無いレスポンスがファイルらしいかを、URLの拡張子と中身で推測する */
static BOOL PWRDataLooksLikeFile(NSData *data, NSURL *url) {
    /* よく配布されるファイルの拡張子なら、中身を見るまでもなくファイル扱い */
    static NSString *exts[] = {
        @"dmg", @"img", @"iso", @"smi", @"zip", @"sit", @"sitx", @"hqx", @"bin",
        @"gz", @"tgz", @"bz2", @"tbz", @"xz", @"tar", @"7z", @"rar", @"lzh",
        @"pkg", @"mpkg", @"pdf", @"exe", @"mp3", @"mp4", @"mov", @"m4a", @"aac", nil };
    NSString *ext = [[[url path] pathExtension] lowercaseString];
    int i;
    for (i = 0; exts[i] != nil; i++) {
        if ([ext isEqualToString:exts[i]]) {
            return YES;
        }
    }

    /* 拡張子で決まらない場合は先頭部分を調べる。HTMLやテキストには
     * NULバイトが含まれないので、含まれていればバイナリ(ファイル)とみなす */
    unsigned len = [data length];
    if (len > 1024) {
        len = 1024;
    }
    const unsigned char *bytes = [data bytes];
    unsigned j;
    for (j = 0; j < len; j++) {
        if (bytes[j] == 0) {
            return YES;
        }
    }
    return NO;
}

- (BOOL)responseLooksLikeDownloadForData:(NSData *)data {
    if (responseIsAttachment) {
        return YES;
    }
    if (!responseContentType) {
        /* Content-Typeを返さない古いサーバーがある(例: dmgをヘッダ無しで返す)。
         * その場合は拡張子と中身で判断し、迷う場合はHTMLとして扱う(安全側) */
        return PWRDataLooksLikeFile(data, requestURL);
    }
    NSString *ct = [responseContentType lowercaseString];
    if ([ct hasPrefix:@"text/"] ||
        [ct rangeOfString:@"html"].location != NSNotFound ||
        [ct rangeOfString:@"xml"].location != NSNotFound) {
        return NO;
    }
    return YES;
}

- (NSString *)responseContentType {
    return responseContentType;
}

- (NSString *)responseSuggestedFilename {
    return responseSuggestedFilename;
}

@end
