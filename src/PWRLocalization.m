#import "PWRLocalization.h"
#import "PWRCompat.h"

NSString * const PWRLanguageChangedNotification = @"PWRLanguageChangedNotification";

static NSString *gCurrentLanguage = nil;
static NSDictionary *gJaStrings = nil;
static NSDictionary *gEnStrings = nil;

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
        PWRJPStr("フォント"), @"fontMenu",
        PWRJPStr("ゴシック体"), @"fontGothic",
        PWRJPStr("明朝体"), @"fontMincho",
        PWRJPStr("丸ゴシック体"), @"fontRoundGothic",
        PWRJPStr("文字を大きく"), @"textLarger",
        PWRJPStr("文字を小さく"), @"textSmaller",
        PWRJPStr("標準の大きさ"), @"textDefaultSize",
        PWRJPStr("画像を隠す"), @"hideImage",
        PWRJPStr("OK"), @"ok",
        PWRJPStr("curlを実行できません(同梱版が使用不可で、MacPorts/Tigerbrew版も見つかりません)"), @"curlNotFound",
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
        @"Font", @"fontMenu",
        @"Gothic (Sans-serif)", @"fontGothic",
        @"Mincho (Serif)", @"fontMincho",
        @"Round Gothic", @"fontRoundGothic",
        @"Larger Text", @"textLarger",
        @"Smaller Text", @"textSmaller",
        @"Default Size", @"textDefaultSize",
        @"Hide Image", @"hideImage",
        @"OK", @"ok",
        @"Cannot run curl (bundled copy unavailable and no MacPorts/Tigerbrew curl found)", @"curlNotFound",
        @"Request failed (curl exit code %d)", @"curlFailedFormat",
        @"Save Download", @"saveDownload",
        @"Failed to save the file", @"downloadWriteFailed",
        @"[ Show image %lu ]", @"showImage",
        @"[ Show image %lu: %@ ]", @"showImageWithAlt",
        nil];

    gCurrentLanguage = [@"ja" retain]; /* デフォルトは日本語 */
}

+ (void)setLanguage:(NSString *)langCode {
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
