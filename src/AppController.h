#import <Cocoa/Cocoa.h>
#import "CurlTaskRunner.h"
#import "HTMLParserEngine.h"

/*
 * 3ペインUI(左:見出しナビ/中央:本文/右:画像プレビュー)を
 * nib無し・コードだけで組み立てるアプリ本体。
 * NSApplicationのdelegateとして動作する。
 *
 * 右ペインは既定で幅0(折りたたみ)。画像リンクをクリックした時だけ
 * 展開し、別の画像をクリックしても閉じずに中身だけ差し替える。
 * 新しいページを読み込んだ時と手動の「隠す」ボタンでのみ閉じる。
 */

@interface AppController : NSObject <CurlTaskRunnerDelegate>
{
    NSWindow *window;

    NSView *topBarView;
    NSButton *backButton;
    NSButton *forwardButton;
    NSTextField *urlField;
    NSButton *addBookmarkButton;
    NSProgressIndicator *progressIndicator;

    NSMutableArray *navigationHistory; /* 戻る用: 訪問済みURLのスタック */
    NSMutableArray *forwardHistory; /* 進む用: 戻った分のURLのスタック */

    NSView *bookmarkBarView; /* 「▼ブックマーク」トグル行+ブックマーク行のコンテナ */
    NSButton *bookmarkToggleButton; /* 「▼/▲ ブックマーク」。常時表示、押すと開閉する */
    BOOL bookmarkBarExpanded; /* 既定は畳んだ状態(画面の狭いG4等でメイン領域を広く保つため) */
    NSMutableArray *bookmarks; /* {"title":..., "url":...}の配列。NSUserDefaultsで永続化 */
    float bookmarkBarHeight; /* ブックマーク行自体の高さ(展開時) */
    float bookmarkToggleStripHeight; /* 「▼ブックマーク」行の高さ(常時) */

    NSSplitView *splitView;

    NSScrollView *leftScrollView;
    NSTableView *headingTableView;
    NSTableColumn *headingColumn;

    NSScrollView *centerScrollView;
    NSTextView *bodyTextView;

    NSView *rightContainerView;
    NSButton *hideImageButton;
    NSScrollView *rightScrollView;
    NSImageView *imageView;

    NSMenuItem *aboutMenuItem;
    NSMenuItem *quitMenuItem;
    /* curlの選択(アプリケーションメニュー内のサブメニュー) */
    NSMenuItem *curlMenuItem;
    NSMenuItem *useBundledCurlMenuItem;
    NSMenuItem *chooseCurlMenuItem;
    NSMenuItem *curlInUseMenuItem;

    /* ダウンロード中だけ「▼ブックマーク」の帯の右側に出す進み具合の表示 */
    NSProgressIndicator *downloadBar;
    NSTextField *downloadLabel;
    BOOL downloadProgressShown;
    NSMenuItem *editMenuItem;
    NSMenuItem *undoItem;
    NSMenuItem *redoItem;
    NSMenuItem *cutItem;
    NSMenuItem *copyItem;
    NSMenuItem *pasteItem;
    NSMenuItem *selectAllItem;
    NSMenuItem *languageMenuItem;
    NSMenuItem *japaneseMenuItem;
    NSMenuItem *englishMenuItem;

    NSMenuItem *goMenuItem;
    NSMenuItem *goBackMenuItem;
    NSMenuItem *goForwardMenuItem;
    NSMenuItem *reloadMenuItem;
    NSMenuItem *openLocationMenuItem;
    id latestPageRequest; /* 最後に読み込みを始めたページ。これ以外の結果は捨てる(retainしない) */

    NSMenuItem *fontMenuItem;
    NSMenuItem *gothicMenuItem;
    NSMenuItem *minchoMenuItem;
    NSMenuItem *roundGothicMenuItem;
    NSMenuItem *largerTextMenuItem;
    NSMenuItem *smallerTextMenuItem;
    NSMenuItem *defaultTextSizeMenuItem;

    NSString *bodyFontKind; /* 本文の書体("gothic"/"mincho"/"roundGothic")。NSUserDefaultsで永続化 */
    float bodyFontSize; /* 本文の文字サイズ。同じくNSUserDefaultsで永続化 */

    PWRParsedPage *currentPage;
    NSURL *currentBaseURL;
    NSString *currentStatusKey; /* 現在表示中のステータスのローカライズキー */

    float rightPaneExpandedWidth; /* 画像クリック時に開く既定幅 */
    float rightPaneMinimumWidth; /* 画像クリック後に最低限確保する幅 */
}

- (void)applicationDidFinishLaunching:(NSNotification *)note;

@end
