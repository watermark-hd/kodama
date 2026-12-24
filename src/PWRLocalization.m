#import "PWRLocalization.h"
#import "PWRCompat.h"

NSString * const PWRLanguageChangedNotification = @"PWRLanguageChangedNotification";

static NSString *gCurrentLanguage = nil;
static NSDictionary *gJaStrings = nil;
static NSDictionary *gEnStrings = nil;

@interface PWRLocalization (PWRPrivate)
+ (NSString *)initialLanguage;
@end

@implementation PWRLocalization

+ (void)initialize {
    if (self != [PWRLocalization class]) {
        return;
    }

    gJaStrings = [[NSDictionary alloc] initWithObjectsAndKeys:
        PWRJPStr("開く"), @"open",
        PWRJPStr("戻る"), @"back",
        PWRJPStr("進む"), @"forward",
        PWRJPStr("追加"), @"addBookmark",
        PWRJPStr("ブックマーク"), @"bookmarksToggle",
        PWRJPStr("削除"), @"deleteBookmark",
        PWRJPStr("名前を変更"), @"renameBookmark",
        PWRJPStr("新しい名前を入力してください"), @"renameBookmarkPrompt",
        PWRJPStr("キャンセル"), @"cancel",
        PWRJPStr("編集"), @"editMenu",
        PWRJPStr("切り取り"), @"cut",
        PWRJPStr("コピー"), @"copy",
        PWRJPStr("ペースト"), @"paste",
        PWRJPStr("すべてを選択"), @"selectAll",
        PWRJPStr("取り消す"), @"undo",
        PWRJPStr("やり直す"), @"redo",
        PWRJPStr("見出し"), @"headings",
        PWRJPStr("読み込み中..."), @"loading",
        PWRJPStr("準備完了"), @"ready",
        PWRJPStr("通信エラー"), @"networkError",
        PWRJPStr("HTMLの解析に失敗しました"), @"parseError",
        PWRJPStr("コダマ"), @"appName",
        PWRJPStr("コダマについて"), @"about",
        PWRJPStr("終了"), @"quit",
        PWRJPStr("言語"), @"languageMenu",
        PWRJPStr("移動"), @"goMenu",
        PWRJPStr("再読み込み"), @"reload",
        PWRJPStr("URL欄を選択"), @"openLocation",
        PWRJPStr("フォント"), @"fontMenu",
        PWRJPStr("ゴシック体"), @"fontGothic",
        PWRJPStr("明朝体"), @"fontMincho",
        PWRJPStr("丸ゴシック体"), @"fontRoundGothic",
        PWRJPStr("文字を大きく"), @"textLarger",
        PWRJPStr("文字を小さく"), @"textSmaller",
        PWRJPStr("標準の大きさ"), @"textDefaultSize",
        PWRJPStr("画像を隠す"), @"hideImage",
        PWRJPStr("画像を表示できません"), @"imageError",
        PWRJPStr("この画像の形式(%@)は、Mac OS X 10.4では表示できません。"), @"imageUnsupportedFormat",
        PWRJPStr("サーバーから画像が返ってきませんでした。"), @"imageNotReturned",
        PWRJPStr("画像データを読み取れませんでした。"), @"imageUnreadable",
        PWRJPStr("OK"), @"ok",
        PWRJPStr("curlを実行できません(同梱版が使用不可で、MacPorts/Tigerbrew版も見つかりません)"), @"curlNotFound",
        PWRJPStr("ダウンロード中"), @"downloading",
        PWRJPStr("ダウンロード中 %d%%"), @"downloadingPercent",
        @"curl", @"curlMenu",
        PWRJPStr("内蔵のcurlを使う"), @"curlUseBundled",
        PWRJPStr("別のcurlを選択…"), @"curlChooseOther",
        PWRJPStr("内蔵のcurl"), @"curlBuiltIn",
        PWRJPStr("使用中: %@"), @"curlInUse",
        PWRJPStr("Kodamaで使うcurlを選んでください(例: MacPortsの /opt/local/bin/curl)"), @"curlChooseMessage",
        PWRJPStr("このcurlを使います"), @"curlSelectedTitle",
        PWRJPStr("curlとして実行できませんでした"), @"curlInvalidTitle",
        PWRJPStr("%@ はcurlとして動きませんでした。設定は変更していません。"), @"curlInvalidFormat",
        PWRJPStr("通信に失敗しました(curl終了コード %d)"), @"curlFailedFormat",
        PWRJPStr("ダウンロードを保存"), @"saveDownload",
        PWRJPStr("ファイルの保存に失敗しました"), @"downloadWriteFailed",
        PWRJPStr("[ 画像%lu を表示 ]"), @"showImage",
        PWRJPStr("[ 画像%lu: %@ を表示 ]"), @"showImageWithAlt",
        nil];

    gEnStrings = [[NSDictionary alloc] initWithObjectsAndKeys:
        @"Open", @"open",
        @"Back", @"back",
        @"Forward", @"forward",
        @"Add", @"addBookmark",
        @"Bookmarks", @"bookmarksToggle",
        @"Delete", @"deleteBookmark",
        @"Rename", @"renameBookmark",
        @"Enter a new name", @"renameBookmarkPrompt",
        @"Cancel", @"cancel",
        @"Edit", @"editMenu",
        @"Cut", @"cut",
        @"Copy", @"copy",
        @"Paste", @"paste",
        @"Select All", @"selectAll",
        @"Undo", @"undo",
        @"Redo", @"redo",
        @"Headings", @"headings",
        @"Loading...", @"loading",
        @"Ready", @"ready",
        @"Network Error", @"networkError",
        @"Failed to parse HTML", @"parseError",
        @"Kodama", @"appName",
        @"About Kodama", @"about",
        @"Quit", @"quit",
        @"Language", @"languageMenu",
        @"Go", @"goMenu",
        @"Reload Page", @"reload",
        @"Select Address Bar", @"openLocation",
        @"Font", @"fontMenu",
        @"Gothic (Sans-serif)", @"fontGothic",
        @"Mincho (Serif)", @"fontMincho",
        @"Round Gothic", @"fontRoundGothic",
        @"Larger Text", @"textLarger",
        @"Smaller Text", @"textSmaller",
        @"Default Size", @"textDefaultSize",
        @"Hide Image", @"hideImage",
        @"Cannot Display Image", @"imageError",
        @"This image format (%@) is not supported on Mac OS X 10.4.", @"imageUnsupportedFormat",
        @"The server did not return an image.", @"imageNotReturned",
        @"The image data could not be read.", @"imageUnreadable",
        @"OK", @"ok",
        @"Cannot run curl (bundled copy unavailable and no MacPorts/Tigerbrew curl found)", @"curlNotFound",
        @"Downloading", @"downloading",
        @"Downloading %d%%", @"downloadingPercent",
        @"curl", @"curlMenu",
        @"Use Built-in curl", @"curlUseBundled",
        @"Choose Another curl...", @"curlChooseOther",
        @"built-in curl", @"curlBuiltIn",
        @"In use: %@", @"curlInUse",
        @"Choose the curl for Kodama to use (e.g. MacPorts: /opt/local/bin/curl)", @"curlChooseMessage",
        @"Kodama will use this curl", @"curlSelectedTitle",
        @"Could Not Run as curl", @"curlInvalidTitle",
        @"%@ did not work as curl. The setting was not changed.", @"curlInvalidFormat",
        @"Request failed (curl exit code %d)", @"curlFailedFormat",
        @"Save Download", @"saveDownload",
        @"Failed to save the file", @"downloadWriteFailed",
        @"[ Show image %lu ]", @"showImage",
        @"[ Show image %lu: %@ ]", @"showImageWithAlt",
        nil];

    gCurrentLanguage = [[self initialLanguage] copy];
}

/* 起動時の言語を決める。ユーザーがメニューで選んだ言語があればそれを、
 * 無ければMacの言語設定の最優先が日本語なら日本語、それ以外は英語を使う。 */
+ (NSString *)initialLanguage {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *saved = [defaults stringForKey:@"PWRLanguage"];
    if ([saved isEqualToString:@"ja"] || [saved isEqualToString:@"en"]) {
        return saved;
    }

    NSArray *preferred = [defaults arrayForKey:@"AppleLanguages"];
    if ([preferred count] > 0) {
        /* "ja"/"ja-JP"のほか、古い環境から引き継いだ"Japanese"表記もありうる */
        NSString *first = [[[preferred objectAtIndex:0] description] lowercaseString];
        if ([first isEqualToString:@"ja"] || [first hasPrefix:@"ja-"] ||
            [first hasPrefix:@"ja_"] || [first isEqualToString:@"japanese"]) {
            return @"ja";
        }
    }
    return @"en";
}

+ (void)setLanguage:(NSString *)langCode {
    /* 今と同じ言語を選んだ場合も、明示的な選択として保存する */
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:langCode forKey:@"PWRLanguage"];
    [defaults synchronize];

    if ([gCurrentLanguage isEqualToString:langCode]) {
        return;
    }
    [gCurrentLanguage release];
    gCurrentLanguage = [langCode copy];
    [[NSNotificationCenter defaultCenter] postNotificationName:PWRLanguageChangedNotification object:nil];
}

+ (NSString *)currentLanguage {
    return gCurrentLanguage;
}

+ (NSString *)stringForKey:(NSString *)key {
    NSDictionary *table = [gCurrentLanguage isEqualToString:@"en"] ? gEnStrings : gJaStrings;
    NSString *value = [table objectForKey:key];
    return value ? value : key;
}

@end
