#import "AppController.h"
#import "PWRWebPImage.h"
#import "PWRCompat.h"
#import "PWRLocalization.h"

/* -setAppleMenu:は公開ヘッダには無いが実在する古典的なNSApplicationの
 * セレクタ(nib無しでメニューバーを組む際の定番)。これを呼んで自分の
 * appMenuを「本物のアプリケーションメニュー」として登録しないと、
 * AppKitが独自にもう一つアプリケーションメニューを生成してしまい、
 * 同じ名前のメニューが2つ並ぶ不具合が起きることを実機で確認した。 */
@interface NSApplication (PWRPrivateAppleMenu)
- (void)setAppleMenu:(NSMenu *)menu;
@end

/* 戻る履歴1件分(URL+当時のページタイトル)。
 * 「戻る」ボタンを右クリックした時の履歴一覧メニュー表示に使う。 */
@interface PWRHistoryEntry : NSObject
{
    NSURL *url;
    NSString *title;
}
- (id)initWithURL:(NSURL *)aURL title:(NSString *)aTitle;
- (NSURL *)url;
- (NSString *)title;
@end

@implementation PWRHistoryEntry

- (id)initWithURL:(NSURL *)aURL title:(NSString *)aTitle {
    self = [super init];
    if (self) {
        url = [aURL retain];
        title = [aTitle copy];
    }
    return self;
}

- (void)dealloc {
    [url release];
    [title release];
    [super dealloc];
}

- (NSURL *)url {
    return url;
}

- (NSString *)title {
    return title;
}

@end

/* URL取得中に一時的に保持しておく、遷移リクエスト1件分の情報。
 * CurlTaskRunnerのcontextとして渡す(画像取得は素のNSURLをcontextに
 * 使っているため、区別できるよう専用クラスにしている)。
 * pushCurrentToHistoryは、取得完了時にHTMLだと確定した場合にだけ
 * 現在のページを履歴へ積むかどうかを表す(navigateToURL:はYES、
 * 戻る/進む操作はNO)。 */
@interface PWRNavigationRequest : NSObject
{
    NSURL *url;
    BOOL pushCurrentToHistory;
}
- (id)initWithURL:(NSURL *)aURL pushCurrentToHistory:(BOOL)aPush;
- (NSURL *)url;
- (BOOL)pushCurrentToHistory;
@end

/* Google Newsの記事URLを調べている途中の状態(curlのcontextとして渡す) */
@interface PWRGoogleNewsLookup : NSObject
{
    PWRNavigationRequest *request;
    NSData *relayData; /* 取得済みの中継ページ。nilなら1段階目 */
}
- (id)initWithRequest:(PWRNavigationRequest *)aRequest;
- (PWRNavigationRequest *)request;
- (NSData *)relayData;
- (void)setRelayData:(NSData *)data;
@end

@implementation PWRGoogleNewsLookup
- (id)initWithRequest:(PWRNavigationRequest *)aRequest {
    self = [super init];
    if (self) {
        request = [aRequest retain];
    }
    return self;
}
- (void)dealloc {
    [request release];
    [relayData release];
    [super dealloc];
}
- (PWRNavigationRequest *)request { return request; }
- (NSData *)relayData { return relayData; }
- (void)setRelayData:(NSData *)data {
    [relayData release];
    relayData = [data retain];
}
@end

/* Google Newsの記事への中継リンク(news.google.com/read/...等)か */
static BOOL PWRIsGoogleNewsArticleURL(NSURL *url) {
    NSString *path = [url path];
    return [[[url host] lowercaseString] isEqualToString:@"news.google.com"] &&
           ([path hasPrefix:@"/read/"] || [path hasPrefix:@"/articles/"] || [path hasPrefix:@"/rss/articles/"]);
}

/* HTML中の最初の name="..." の値を返す(無ければnil)。中継ページは1MBほどあり、
 * 必要な値は末尾近くにあるため、HTMLとして解析せずバイト列を直接探す */
static NSString *PWRFindQuotedAttribute(NSData *data, const char *name) {
    const char *bytes = (const char *)[data bytes];
    unsigned length = [data length];
    unsigned nameLength = strlen(name);
    unsigned i;

    for (i = 0; i + nameLength + 2 < length; i++) {
        if (bytes[i] == name[0] && memcmp(bytes + i, name, nameLength) == 0 &&
            bytes[i + nameLength] == '=' && bytes[i + nameLength + 1] == '"') {
            unsigned start = i + nameLength + 2;
            unsigned end = start;
            while (end < length && bytes[end] != '"' && end - start < 1024) {
                end++;
            }
            if (end >= length || bytes[end] != '"') {
                return nil;
            }
            return [[[NSString alloc] initWithBytes:bytes + start length:end - start
                                           encoding:NSUTF8StringEncoding] autorelease];
        }
    }
    return nil;
}

/* Googleの応答 ...[\"garturlres\",\"https://...\",1]... から記事のURLを取り出す */
static NSURL *PWRArticleURLFromGoogleNewsResponse(NSData *data) {
    NSString *text = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    NSString *marker = @"garturlres\\\",\\\"";
    NSRange start = [text rangeOfString:marker];
    if (start.location == NSNotFound) {
        return nil;
    }
    NSString *rest = [text substringFromIndex:NSMaxRange(start)];
    NSRange end = [rest rangeOfString:@"\\\""];
    if (end.location == NSNotFound) {
        return nil;
    }
    NSString *escaped = [rest substringToIndex:end.location];

    /* JSONの中のJSON文字列なので、\\u003d のような二重のエスケープを戻す */
    NSMutableString *result = [NSMutableString string];
    unsigned i = 0;
    unsigned length = [escaped length];
    while (i < length) {
        unichar c = [escaped characterAtIndex:i];
        if (c == '\\') {
            while (i < length && [escaped characterAtIndex:i] == '\\') {
                i++;
            }
            if (i < length && [escaped characterAtIndex:i] == 'u' && i + 5 <= length) {
                unsigned value = 0;
                NSScanner *scanner = [NSScanner scannerWithString:[escaped substringWithRange:NSMakeRange(i + 1, 4)]];
                if ([scanner scanHexInt:&value]) {
                    unichar decoded = (unichar)value;
                    [result appendString:[NSString stringWithCharacters:&decoded length:1]];
                    i += 5;
                    continue;
                }
            }
            continue; /* \\/ などは後ろの文字をそのまま使う */
        }
        [result appendString:[NSString stringWithCharacters:&c length:1]];
        i++;
    }

    NSURL *url = [NSURL URLWithString:result];
    NSString *scheme = [[url scheme] lowercaseString];
    if ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) {
        return url;
    }
    return nil;
}

/* ⌘←/⌘→で戻る/進むを行うためのウィンドウ。
 * この2つは文字入力中は「行頭/行末へ移動」というMac標準の操作なので、メニューの
 * ショートカットにはせず、URL欄で入力中でない時だけここで横取りする。 */
@interface PWRWindow : NSWindow
@end

@implementation PWRWindow
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    unsigned int modifiers = [event modifierFlags] &
        (NSCommandKeyMask | NSShiftKeyMask | NSAlternateKeyMask | NSControlKeyMask);
    NSString *keys = [event charactersIgnoringModifiers];

    if ([event type] == NSKeyDown && modifiers == NSCommandKeyMask && [keys length] == 1) {
        unichar key = [keys characterAtIndex:0];
        id responder = [self firstResponder];
        BOOL editingText = [responder isKindOfClass:[NSText class]] && [(NSText *)responder isFieldEditor];

        if (!editingText && (key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey)) {
            SEL action = (key == NSLeftArrowFunctionKey) ? @selector(backAction:) : @selector(forwardAction:);
            /* 宛先nilでレスポンダチェーンに流すと、最後にアプリのdelegate(AppController)へ届く */
            [NSApp sendAction:action to:nil from:self];
            return YES;
        }
    }
    return [super performKeyEquivalent:event];
}
@end

@implementation PWRNavigationRequest

- (id)initWithURL:(NSURL *)aURL pushCurrentToHistory:(BOOL)aPush {
    self = [super init];
    if (self) {
        url = [aURL retain];
        pushCurrentToHistory = aPush;
    }
    return self;
}

- (void)dealloc {
    [url release];
    [super dealloc];
}

- (NSURL *)url {
    return url;
}

- (BOOL)pushCurrentToHistory {
    return pushCurrentToHistory;
}

@end

@interface AppController (PWRPrivate)
- (void)buildMenuBar;
- (void)buildWindow;
- (void)updateLanguageCheckmarks;
- (void)updateCurlMenu;
- (void)hideDownloadProgress;
- (void)layoutDownloadProgress;
- (NSMenuItem *)addFontMenuItemTo:(NSMenu *)menu titleKey:(NSString *)titleKey
                            action:(SEL)action keyEquivalent:(NSString *)keyEquivalent;
- (void)loadFontSettings;
- (void)updateFontCheckmarks;
- (void)showBodyText;
- (void)fontSettingsDidChange;
- (void)refreshLocalizedText;
- (void)setStatus:(NSString *)text statusKey:(NSString *)key;
- (void)loadURL:(NSURL *)url;
- (void)navigateToURL:(NSURL *)url;
- (void)beginLoad:(NSURL *)url pushCurrentToHistory:(BOOL)pushCurrentToHistory;
- (void)saveDownloadedData:(NSData *)data suggestedFilename:(NSString *)suggestedFilename;
- (void)showImageErrorForData:(NSData *)data contentType:(NSString *)contentType;
- (void)displayParsedPage:(PWRParsedPage *)page;
- (void)continueGoogleNewsLookup:(PWRGoogleNewsLookup *)lookup data:(NSData *)data;
- (void)handlePageData:(NSData *)data runner:(CurlTaskRunner *)runner request:(PWRNavigationRequest *)req;
- (void)layoutRightPaneWithWidth:(float)width;
- (void)collapseRightPane;
- (void)expandRightPane;
- (void)rebuildHistoryMenu;
- (void)loadBookmarks;
- (void)saveBookmarks;
- (void)rebuildBookmarkBarButtons;
- (void)clearBookmarkChips;
- (void)updateBookmarkToggleTitle;
- (void)relayoutForBookmarkBarVisibility;
@end

@implementation AppController

#pragma mark - ライフサイクル

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [bodyFontKind release];
    [currentPage release];
    [currentBaseURL release];
    [currentStatusKey release];
    [navigationHistory release];
    [forwardHistory release];
    [bookmarks release];
    [window release];
    [super dealloc];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    rightPaneExpandedWidth = 260.0;
    rightPaneMinimumWidth = 100.0;
    bookmarkBarHeight = 20.0;
    bookmarkToggleStripHeight = 13.0;
    /* 起動直後だけは開いた状態にしておき、すぐにブックマークをクリック
     * できるようにする(記事を読んでいる最中は今まで通り手動で畳める)。 */
    bookmarkBarExpanded = YES;
    navigationHistory = [[NSMutableArray alloc] init];
    forwardHistory = [[NSMutableArray alloc] init];
    [self loadBookmarks];
    [self loadFontSettings];

    [self buildMenuBar];
    [self buildWindow];
    [self rebuildHistoryMenu];
    [self rebuildBookmarkBarButtons];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                              selector:@selector(languageDidChange:)
                                                  name:PWRLanguageChangedNotification
                                                object:nil];

    [self setStatus:PWRL(@"ready") statusKey:@"ready"];

    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

#pragma mark - メニューバー構築

- (void)buildMenuBar {
    NSMenu *menubar = [[NSMenu alloc] initWithTitle:@""];

    /* アプリケーションメニュー(先頭のアイテム)。
     * Cocoaは表示上ここに実行中のアプリ名を自動で出すが、それは描画時の
     * 差し替えに過ぎず、クリック判定領域の幅はtitleプロパティの実際の
     * 文字列長から計算される。空文字列のままだと表示(広い)と判定領域
     * (ほぼ0幅)がずれてクリックできなくなるため、実際のアプリ名を設定する。 */
    NSMenuItem *appMenuItem = [[NSMenuItem alloc] initWithTitle:@"Kodama" action:NULL keyEquivalent:@""];
    [menubar addItem:appMenuItem];

    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"Kodama"];
    aboutMenuItem = [[NSMenuItem alloc] initWithTitle:PWRL(@"about") action:@selector(aboutAction:) keyEquivalent:@""];
    [aboutMenuItem setTarget:self];
    [appMenu addItem:aboutMenuItem];
    [appMenu addItem:[NSMenuItem separatorItem]];

    /* 使うcurlを選ぶサブメニュー。普段は同梱版のままで良いが、
     * MacPorts等で自分で更新しているcurlを使いたい人向け */
    curlMenuItem = [[NSMenuItem alloc] initWithTitle:PWRL(@"curlMenu") action:NULL keyEquivalent:@""];
    [appMenu addItem:curlMenuItem];
    NSMenu *curlMenu = [[NSMenu alloc] initWithTitle:PWRL(@"curlMenu")];
    useBundledCurlMenuItem = [self addFontMenuItemTo:curlMenu titleKey:@"curlUseBundled"
                                              action:@selector(useBundledCurlAction:) keyEquivalent:@""];
    chooseCurlMenuItem = [self addFontMenuItemTo:curlMenu titleKey:@"curlChooseOther"
                                          action:@selector(chooseCurlAction:) keyEquivalent:@""];
    [curlMenu addItem:[NSMenuItem separatorItem]];
    /* 今使っているcurlの表示用(押せない項目) */
    curlInUseMenuItem = [self addFontMenuItemTo:curlMenu titleKey:@"curlBuiltIn"
                                         action:NULL keyEquivalent:@""];
    [curlInUseMenuItem setEnabled:NO];
    [curlMenuItem setSubmenu:curlMenu];
    [curlMenu release];
    [curlMenuItem release];
    [self updateCurlMenu];

    [appMenu addItem:[NSMenuItem separatorItem]];
    quitMenuItem = [[NSMenuItem alloc] initWithTitle:PWRL(@"quit") action:@selector(terminate:) keyEquivalent:@"q"];
    [quitMenuItem setTarget:NSApp];
    [appMenu addItem:quitMenuItem];
    [appMenuItem setSubmenu:appMenu];
    [NSApp setAppleMenu:appMenu];
    [appMenu release];
    [appMenuItem release];

    /* 編集メニュー。target=nilで作ることで「今フォーカスしている
     * 入力欄」に自動的にコマンドが飛ぶ(標準的なCocoaの作法)。
     * これが無いとCmd+V等の編集ショートカットがURL欄で効かない。
     * 各項目をivarに保持し、refreshLocalizedTextで言語切り替えに
     * 追従させる(以前ここを更新対象に入れ忘れていた不具合の修正)。 */
    editMenuItem = [[NSMenuItem alloc] initWithTitle:PWRL(@"editMenu") action:NULL keyEquivalent:@""];
    [menubar addItem:editMenuItem];

    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:PWRL(@"editMenu")];
    undoItem = [[NSMenuItem alloc] initWithTitle:PWRL(@"undo") action:@selector(undo:) keyEquivalent:@"z"];
    [editMenu addItem:undoItem];
    [undoItem release];
    redoItem = [[NSMenuItem alloc] initWithTitle:PWRL(@"redo") action:@selector(redo:) keyEquivalent:@"Z"];
    [redoItem setKeyEquivalentModifierMask:(NSCommandKeyMask | NSShiftKeyMask)];
    [editMenu addItem:redoItem];
    [redoItem release];
    [editMenu addItem:[NSMenuItem separatorItem]];
    cutItem = [[NSMenuItem alloc] initWithTitle:PWRL(@"cut") action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItem:cutItem];
    [cutItem release];
    copyItem = [[NSMenuItem alloc] initWithTitle:PWRL(@"copy") action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItem:copyItem];
    [copyItem release];
    pasteItem = [[NSMenuItem alloc] initWithTitle:PWRL(@"paste") action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItem:pasteItem];
    [pasteItem release];
    [editMenu addItem:[NSMenuItem separatorItem]];
    selectAllItem = [[NSMenuItem alloc] initWithTitle:PWRL(@"selectAll") action:@selector(selectAll:) keyEquivalent:@"a"];
    [editMenu addItem:selectAllItem];
    [selectAllItem release];
    [editMenuItem setSubmenu:editMenu];
    [editMenu release];
    [editMenuItem release];

    /* 移動メニュー(戻る/進む/再読み込み/URL欄)。⌘[ ⌘]はSafariと同じ。
     * ⌘←/⌘→はPWRWindowで扱う(文字入力中のカーソル移動と両立させるため) */
    goMenuItem = [[NSMenuItem alloc] initWithTitle:PWRL(@"goMenu") action:NULL keyEquivalent:@""];
    [menubar addItem:goMenuItem];

    NSMenu *goMenu = [[NSMenu alloc] initWithTitle:PWRL(@"goMenu")];
    goBackMenuItem = [self addFontMenuItemTo:goMenu titleKey:@"back"
                                      action:@selector(backAction:) keyEquivalent:@"["];
    goForwardMenuItem = [self addFontMenuItemTo:goMenu titleKey:@"forward"
                                         action:@selector(forwardAction:) keyEquivalent:@"]"];
    [goMenu addItem:[NSMenuItem separatorItem]];
    reloadMenuItem = [self addFontMenuItemTo:goMenu titleKey:@"reload"
                                      action:@selector(reloadAction:) keyEquivalent:@"r"];
    openLocationMenuItem = [self addFontMenuItemTo:goMenu titleKey:@"openLocation"
                                            action:@selector(openLocationAction:) keyEquivalent:@"l"];
    [goMenuItem setSubmenu:goMenu];
    [goMenu release];

    /* フォントメニュー(本文の書体と文字サイズ) */
    fontMenuItem = [[NSMenuItem alloc] initWithTitle:PWRL(@"fontMenu") action:NULL keyEquivalent:@""];
    [menubar addItem:fontMenuItem];

    NSMenu *fontMenu = [[NSMenu alloc] initWithTitle:PWRL(@"fontMenu")];
    gothicMenuItem = [self addFontMenuItemTo:fontMenu titleKey:@"fontGothic"
                                      action:@selector(selectFontKind:) keyEquivalent:@""];
    [gothicMenuItem setRepresentedObject:@"gothic"];
    minchoMenuItem = [self addFontMenuItemTo:fontMenu titleKey:@"fontMincho"
                                      action:@selector(selectFontKind:) keyEquivalent:@""];
    [minchoMenuItem setRepresentedObject:@"mincho"];
    roundGothicMenuItem = [self addFontMenuItemTo:fontMenu titleKey:@"fontRoundGothic"
                                           action:@selector(selectFontKind:) keyEquivalent:@""];
    [roundGothicMenuItem setRepresentedObject:@"roundGothic"];
    [fontMenu addItem:[NSMenuItem separatorItem]];
    largerTextMenuItem = [self addFontMenuItemTo:fontMenu titleKey:@"textLarger"
                                          action:@selector(makeTextLarger:) keyEquivalent:@"+"];
    smallerTextMenuItem = [self addFontMenuItemTo:fontMenu titleKey:@"textSmaller"
                                           action:@selector(makeTextSmaller:) keyEquivalent:@"-"];
    defaultTextSizeMenuItem = [self addFontMenuItemTo:fontMenu titleKey:@"textDefaultSize"
                                               action:@selector(resetTextSize:) keyEquivalent:@"0"];
    [fontMenuItem setSubmenu:fontMenu];
    [fontMenu release];
    [self updateFontCheckmarks];

    /* 言語メニュー */
    languageMenuItem = [[NSMenuItem alloc] initWithTitle:PWRL(@"languageMenu") action:NULL keyEquivalent:@""];
    [menubar addItem:languageMenuItem];

    NSMenu *languageMenu = [[NSMenu alloc] initWithTitle:PWRL(@"languageMenu")];

    japaneseMenuItem = [[NSMenuItem alloc] initWithTitle:PWRJPStr("日本語") action:@selector(selectJapanese:) keyEquivalent:@""];
    [japaneseMenuItem setTarget:self];
    [languageMenu addItem:japaneseMenuItem];

    englishMenuItem = [[NSMenuItem alloc] initWithTitle:@"English" action:@selector(selectEnglish:) keyEquivalent:@""];
    [englishMenuItem setTarget:self];
    [languageMenu addItem:englishMenuItem];

    [languageMenuItem setSubmenu:languageMenu];
    [languageMenu release];

    [self updateLanguageCheckmarks];

    [NSApp setMainMenu:menubar];
    [menubar release];
}

- (void)updateLanguageCheckmarks {
    BOOL isJapanese = ![[PWRLocalization currentLanguage] isEqualToString:@"en"];
    [japaneseMenuItem setState:(isJapanese ? NSOnState : NSOffState)];
    [englishMenuItem setState:(isJapanese ? NSOffState : NSOnState)];
}

#pragma mark - curlの選択

/* チェックマークと「使用中」の表示を、実際に使われるcurlに合わせる
 * (選んだcurlが消された場合などは同梱版に戻っているため) */
- (void)updateCurlMenu {
    NSString *path = [CurlTaskRunner detectCurlPath];
    BOOL bundled = [CurlTaskRunner isBundledCurlPath:path];
    [useBundledCurlMenuItem setState:(bundled ? NSOnState : NSOffState)];
    [chooseCurlMenuItem setState:((path && !bundled) ? NSOnState : NSOffState)];

    NSString *shown = bundled ? PWRL(@"curlBuiltIn") : (path ? path : @"-");
    [curlInUseMenuItem setTitle:[NSString stringWithFormat:PWRL(@"curlInUse"), shown]];
    [curlMenuItem setTitle:PWRL(@"curlMenu")];
    [[curlMenuItem submenu] setTitle:PWRL(@"curlMenu")];
    [useBundledCurlMenuItem setTitle:PWRL(@"curlUseBundled")];
    [chooseCurlMenuItem setTitle:PWRL(@"curlChooseOther")];
}

- (void)useBundledCurlAction:(id)sender {
    [CurlTaskRunner setUserCurlPath:nil];
    [self updateCurlMenu];
}

- (void)chooseCurlAction:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:NO];
    [panel setResolvesAliases:YES];
    [panel setTreatsFilePackagesAsDirectories:YES];
    [panel setTitle:PWRL(@"curlChooseOther")];
    [panel setMessage:PWRL(@"curlChooseMessage")];

    /* /optや/usrはFinderでは見えないので、よくある置き場所から開く */
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *startDir = @"/usr/bin";
    NSString *current = [CurlTaskRunner userCurlPath];
    if (current) {
        startDir = [current stringByDeletingLastPathComponent];
    } else if ([fm fileExistsAtPath:@"/opt/local/bin"]) {
        startDir = @"/opt/local/bin";
    } else if ([fm fileExistsAtPath:@"/usr/local/bin"]) {
        startDir = @"/usr/local/bin";
    }

    if ([panel runModalForDirectory:startDir file:nil types:nil] != NSOKButton) {
        return;
    }
    NSString *path = [[panel filenames] objectAtIndex:0];

    NSString *version = [CurlTaskRunner versionLineOfCurlAtPath:path];
    NSAlert *alert = [[NSAlert alloc] init];
    [alert addButtonWithTitle:PWRL(@"ok")];
    if (!version) {
        /* curlとして動かないものは保存しない(今の設定のまま) */
        [alert setAlertStyle:NSWarningAlertStyle];
        [alert setMessageText:PWRL(@"curlInvalidTitle")];
        [alert setInformativeText:[NSString stringWithFormat:PWRL(@"curlInvalidFormat"), path]];
    } else {
        if ([CurlTaskRunner isBundledCurlPath:path]) {
            [CurlTaskRunner setUserCurlPath:nil];
        } else {
            [CurlTaskRunner setUserCurlPath:path];
        }
        [self updateCurlMenu];
        [alert setMessageText:PWRL(@"curlSelectedTitle")];
        [alert setInformativeText:[NSString stringWithFormat:@"%@\n\n%@", path, version]];
    }
    [alert runModal];
    [alert release];
}

- (void)aboutAction:(id)sender {
    NSMutableDictionary *options = [NSMutableDictionary dictionary];
    [options setObject:PWRJPStr("コダマ (Kodama)") forKey:@"ApplicationName"];
    [options setObject:@"0.2.9" forKey:@"ApplicationVersion"];

    /* PPC Mac利用者は国内より海外の方が多いと見込み、Aboutパネルの説明文は
     * 常に日英併記にする(UI言語設定とは独立) */
    NSString *creditsText = PWRJPStr(
        "PowerPC Mac (G3/G4/G5) 向け超軽量3ペインWebリーダー\n"
        "A lightweight 3-pane web reader for PowerPC Macs (G3/G4/G5)\n\n"
        "https://github.com/watermark-hd/kodama\n\n"
        "サポートはありませんが、ご意見ご要望はウェブサイトからお願いします。\n"
        "No support is provided, but feedback and requests are welcome on the website.\n"
        "https://oldmac.policy-log.jp/");

    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    [style setAlignment:NSCenterTextAlignment];
    NSMutableDictionary *creditsAttrs = [NSMutableDictionary dictionary];
    [creditsAttrs setObject:[NSFont systemFontOfSize:11.0] forKey:NSFontAttributeName];
    [creditsAttrs setObject:style forKey:NSParagraphStyleAttributeName];
    [style release];

    NSMutableAttributedString *credits = [[NSMutableAttributedString alloc] initWithString:creditsText
                                                                                  attributes:creditsAttrs];
    /* URLはクリックすると既定のブラウザで開くリンクにする */
    NSArray *links = [NSArray arrayWithObjects:@"https://github.com/watermark-hd/kodama",
                                               @"https://oldmac.policy-log.jp/", nil];
    NSEnumerator *linkEnumerator = [links objectEnumerator];
    NSString *linkText;
    while ((linkText = [linkEnumerator nextObject])) {
        NSRange range = [creditsText rangeOfString:linkText];
        [credits addAttribute:NSLinkAttributeName value:[NSURL URLWithString:linkText] range:range];
        [credits addAttribute:NSForegroundColorAttributeName value:[NSColor blueColor] range:range];
        [credits addAttribute:NSUnderlineStyleAttributeName
                         value:[NSNumber numberWithInt:NSUnderlineStyleSingle] range:range];
    }
    [options setObject:credits forKey:@"Credits"];
    [credits release];

    [NSApp orderFrontStandardAboutPanelWithOptions:options];
}

- (void)selectJapanese:(id)sender {
    [PWRLocalization setLanguage:@"ja"];
}

- (void)selectEnglish:(id)sender {
    [PWRLocalization setLanguage:@"en"];
}

- (void)languageDidChange:(NSNotification *)note {
    [self refreshLocalizedText];
}

- (void)refreshLocalizedText {
    [addBookmarkButton setTitle:PWRL(@"addBookmark")];
    [backButton setTitle:PWRL(@"back")];
    [forwardButton setTitle:PWRL(@"forward")];
    [[headingColumn headerCell] setStringValue:PWRL(@"headings")];
    [aboutMenuItem setTitle:PWRL(@"about")];
    [quitMenuItem setTitle:PWRL(@"quit")];
    [self updateCurlMenu];
    [editMenuItem setTitle:PWRL(@"editMenu")];
    [undoItem setTitle:PWRL(@"undo")];
    [redoItem setTitle:PWRL(@"redo")];
    [cutItem setTitle:PWRL(@"cut")];
    [copyItem setTitle:PWRL(@"copy")];
    [pasteItem setTitle:PWRL(@"paste")];
    [selectAllItem setTitle:PWRL(@"selectAll")];
    [languageMenuItem setTitle:PWRL(@"languageMenu")];
    [goMenuItem setTitle:PWRL(@"goMenu")];
    [[goMenuItem submenu] setTitle:PWRL(@"goMenu")];
    [goBackMenuItem setTitle:PWRL(@"back")];
    [goForwardMenuItem setTitle:PWRL(@"forward")];
    [reloadMenuItem setTitle:PWRL(@"reload")];
    [openLocationMenuItem setTitle:PWRL(@"openLocation")];
    [fontMenuItem setTitle:PWRL(@"fontMenu")];
    [[fontMenuItem submenu] setTitle:PWRL(@"fontMenu")];
    [gothicMenuItem setTitle:PWRL(@"fontGothic")];
    [minchoMenuItem setTitle:PWRL(@"fontMincho")];
    [roundGothicMenuItem setTitle:PWRL(@"fontRoundGothic")];
    [largerTextMenuItem setTitle:PWRL(@"textLarger")];
    [smallerTextMenuItem setTitle:PWRL(@"textSmaller")];
    [defaultTextSizeMenuItem setTitle:PWRL(@"textDefaultSize")];
    [hideImageButton setTitle:PWRL(@"hideImage")];
    [self updateBookmarkToggleTitle];
    [self rebuildBookmarkBarButtons]; /* 削除メニューの文言を言語切り替えに追従させる */

    [self updateLanguageCheckmarks];

    if (currentStatusKey) {
        [self setStatus:PWRL(currentStatusKey) statusKey:currentStatusKey];
    } else if ([[currentPage pageTitle] length] > 0) {
        /* ページタイトル表示中(currentStatusKey==nil)でも、末尾のアプリ名部分は
         * 言語切り替えに追従させる */
        [window setTitle:[NSString stringWithFormat:@"%@ - %@", [currentPage pageTitle], PWRL(@"appName")]];
    }
}

#pragma mark - 本文のフォント設定

#define PWR_DEFAULT_FONT_SIZE 12.0

/* 「大きく/小さく」で順に切り替わる文字サイズ */
static const float PWRFontSizes[] = { 9.0, 10.0, 11.0, 12.0, 13.0, 14.0, 16.0, 18.0, 20.0, 24.0, 28.0, 36.0 };
static const int PWRFontSizeCount = sizeof(PWRFontSizes) / sizeof(PWRFontSizes[0]);

/* 書体名から実際のフォントを得る。該当フォントが入っていない環境では
 * 標準のゴシック体(Helvetica+ヒラギノ角ゴの自動代替)に戻す。 */
static NSFont *PWRBodyFont(NSString *kind, float size, BOOL isHeading) {
    NSFont *font = nil;
    if ([kind isEqualToString:@"mincho"]) {
        font = [NSFont fontWithName:(isHeading ? @"HiraMinPro-W6" : @"HiraMinPro-W3") size:size];
    } else if ([kind isEqualToString:@"roundGothic"]) {
        /* 丸ゴシックはW4しか無いため、見出しも同じ太さ(大きさだけで区別)にする */
        font = [NSFont fontWithName:@"HiraMaruPro-W4" size:size];
    }
    if (!font) {
        font = isHeading ? [NSFont boldSystemFontOfSize:size] : [NSFont fontWithName:@"Helvetica" size:size];
    }
    return font ? font : [NSFont userFontOfSize:size];
}

- (NSMenuItem *)addFontMenuItemTo:(NSMenu *)menu titleKey:(NSString *)titleKey
                            action:(SEL)action keyEquivalent:(NSString *)keyEquivalent {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:PWRL(titleKey) action:action keyEquivalent:keyEquivalent];
    [item setTarget:self];
    [menu addItem:item];
    [item release]; /* 以後はメニューが保持する */
    return item;
}

- (void)loadFontSettings {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *kind = [defaults stringForKey:@"PWRBodyFontKind"];
    if (![kind isEqualToString:@"mincho"] && ![kind isEqualToString:@"roundGothic"]) {
        kind = @"gothic";
    }
    [bodyFontKind release];
    bodyFontKind = [kind copy];

    bodyFontSize = [defaults floatForKey:@"PWRBodyFontSize"];
    if (bodyFontSize < PWRFontSizes[0] || bodyFontSize > PWRFontSizes[PWRFontSizeCount - 1]) {
        bodyFontSize = PWR_DEFAULT_FONT_SIZE; /* 未設定(0)の場合もここに来る */
    }
}

- (void)updateFontCheckmarks {
    NSMenuItem *items[3];
    int i;
    items[0] = gothicMenuItem;
    items[1] = minchoMenuItem;
    items[2] = roundGothicMenuItem;
    for (i = 0; i < 3; i++) {
        BOOL selected = [[items[i] representedObject] isEqualToString:bodyFontKind];
        [items[i] setState:(selected ? NSOnState : NSOffState)];
    }
}

/* 現在のページの本文に、選択中の書体と文字サイズを適用して表示する。
 * パーサーがフォントを付けているのは見出しだけなので、フォント属性の有無で
 * 見出しと本文を区別できる。 */
- (void)showBodyText {
    NSMutableAttributedString *text = [[currentPage bodyText] mutableCopy];
    NSFont *bodyFont = PWRBodyFont(bodyFontKind, bodyFontSize, NO);
    NSFont *headingFont = PWRBodyFont(bodyFontKind, bodyFontSize + 1.0, YES);
    unsigned length = [text length];
    unsigned location = 0;

    [text beginEditing];
    while (location < length) {
        NSRange range;
        id existing = [text attribute:NSFontAttributeName atIndex:location
                longestEffectiveRange:&range inRange:NSMakeRange(location, length - location)];
        [text addAttribute:NSFontAttributeName value:(existing ? headingFont : bodyFont) range:range];
        location = NSMaxRange(range);
    }
    [text endEditing];

    [[bodyTextView textStorage] setAttributedString:text];
    [text release];
}

/* 設定を保存し、読んでいた位置を保ったまま本文を表示し直す */
- (void)fontSettingsDidChange {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:bodyFontKind forKey:@"PWRBodyFontKind"];
    [defaults setFloat:bodyFontSize forKey:@"PWRBodyFontSize"];
    [defaults synchronize];
    [self updateFontCheckmarks];

    if (!currentPage || [[bodyTextView textStorage] length] == 0) {
        return;
    }

    NSLayoutManager *layoutManager = [bodyTextView layoutManager];
    NSTextContainer *container = [bodyTextView textContainer];
    NSClipView *clipView = [centerScrollView contentView];
    float originY = [bodyTextView textContainerOrigin].y;

    /* 今いちばん上に見えている文字を覚えておく */
    NSRect visible = [clipView bounds];
    BOOL atTop = (visible.origin.y <= originY);
    visible.origin.y -= originY;
    NSRange glyphs = [layoutManager glyphRangeForBoundingRect:visible inTextContainer:container];
    unsigned topCharacter = [layoutManager characterIndexForGlyphAtIndex:glyphs.location];
    NSRange selection = [bodyTextView selectedRange];

    [self showBodyText];
    [bodyTextView setSelectedRange:selection];

    NSPoint target = NSMakePoint(0.0, 0.0);
    if (!atTop) {
        /* 全文のレイアウトを済ませて本文ビューの高さを確定させてから位置を求める */
        [layoutManager glyphRangeForTextContainer:container];
        [bodyTextView sizeToFit];
        glyphs = [layoutManager glyphRangeForCharacterRange:NSMakeRange(topCharacter, 1)
                                       actualCharacterRange:NULL];
        target.y = [layoutManager lineFragmentRectForGlyphAtIndex:glyphs.location
                                                  effectiveRange:NULL].origin.y + originY;
    }
    [clipView scrollToPoint:[clipView constrainScrollPoint:target]];
    [centerScrollView reflectScrolledClipView:clipView];
}

- (void)selectFontKind:(id)sender {
    NSString *kind = [sender representedObject];
    if ([kind isEqualToString:bodyFontKind]) {
        return;
    }
    [bodyFontKind release];
    bodyFontKind = [kind copy];
    [self fontSettingsDidChange];
}

- (void)makeTextLarger:(id)sender {
    int i;
    for (i = 0; i < PWRFontSizeCount; i++) {
        if (PWRFontSizes[i] > bodyFontSize) {
            bodyFontSize = PWRFontSizes[i];
            [self fontSettingsDidChange];
            return;
        }
    }
}

- (void)makeTextSmaller:(id)sender {
    int i;
    for (i = PWRFontSizeCount - 1; i >= 0; i--) {
        if (PWRFontSizes[i] < bodyFontSize) {
            bodyFontSize = PWRFontSizes[i];
            [self fontSettingsDidChange];
            return;
        }
    }
}

- (void)resetTextSize:(id)sender {
    if (bodyFontSize != PWR_DEFAULT_FONT_SIZE) {
        bodyFontSize = PWR_DEFAULT_FONT_SIZE;
        [self fontSettingsDidChange];
    }
}

#pragma mark - ウィンドウ/ビュー構築(nib不使用)

- (void)buildWindow {
    NSRect windowFrame = NSMakeRect(80.0, 80.0, 900.0, 600.0);
    unsigned int styleMask = NSTitledWindowMask | NSClosableWindowMask |
                              NSMiniaturizableWindowMask | NSResizableWindowMask;
    window = [[PWRWindow alloc] initWithContentRect:windowFrame
                                          styleMask:styleMask
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    [window setMinSize:NSMakeSize(500.0, 320.0)];
    [window setTitle:PWRL(@"appName")];

    NSView *contentView = [window contentView];
    NSRect contentBounds = [contentView bounds];
    float topBarHeight = 36.0;

    /* --- 上部バー(URL入力 + 開くボタン) --- */
    NSRect topBarFrame = NSMakeRect(0.0, contentBounds.size.height - topBarHeight,
                                     contentBounds.size.width, topBarHeight);
    topBarView = [[NSView alloc] initWithFrame:topBarFrame];
    [topBarView setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];

    /* 左: 戻る/進む。右: ブックマーク追加+読み込み中スピナー。中央: URL欄。
     * 「開く」ボタンはEnterキーで代用できるため廃止した。 */
    float backButtonWidth = 70.0;
    float forwardButtonWidth = 70.0;
    float addBookmarkWidth = 50.0;
    float spinnerWidth = 20.0;

    NSRect backButtonFrame = NSMakeRect(8.0, 5.0, backButtonWidth, 26.0);
    backButton = [[NSButton alloc] initWithFrame:backButtonFrame];
    [backButton setAutoresizingMask:NSViewMaxXMargin];
    [backButton setBezelStyle:NSRoundedBezelStyle];
    [backButton setTitle:PWRL(@"back")];
    [backButton setTarget:self];
    [backButton setAction:@selector(backAction:)];
    [backButton setEnabled:NO];
    [topBarView addSubview:backButton];

    NSRect forwardButtonFrame = NSMakeRect(8.0 + backButtonWidth + 6.0, 5.0, forwardButtonWidth, 26.0);
    forwardButton = [[NSButton alloc] initWithFrame:forwardButtonFrame];
    [forwardButton setAutoresizingMask:NSViewMaxXMargin];
    [forwardButton setBezelStyle:NSRoundedBezelStyle];
    [forwardButton setTitle:PWRL(@"forward")];
    [forwardButton setTarget:self];
    [forwardButton setAction:@selector(forwardAction:)];
    [forwardButton setEnabled:NO];
    [topBarView addSubview:forwardButton];

    float urlFieldX = 8.0 + backButtonWidth + 6.0 + forwardButtonWidth + 8.0;
    float rightClusterW = addBookmarkWidth + 6.0 + spinnerWidth;
    NSRect urlFieldFrame = NSMakeRect(urlFieldX, 7.0,
                                       topBarFrame.size.width - urlFieldX - rightClusterW - 16.0, 22.0);
    urlField = [[NSTextField alloc] initWithFrame:urlFieldFrame];
    [urlField setAutoresizingMask:NSViewWidthSizable];
    [urlField setTarget:self];
    [urlField setAction:@selector(openAction:)];
    [topBarView addSubview:urlField];


    NSRect addBookmarkFrame = NSMakeRect(NSMaxX(urlFieldFrame) + 8.0, 5.0, addBookmarkWidth, 26.0);
    addBookmarkButton = [[NSButton alloc] initWithFrame:addBookmarkFrame];
    [addBookmarkButton setAutoresizingMask:NSViewMinXMargin];
    [addBookmarkButton setBezelStyle:NSRoundedBezelStyle];
    [addBookmarkButton setTitle:PWRL(@"addBookmark")];
    [addBookmarkButton setTarget:self];
    [addBookmarkButton setAction:@selector(addBookmarkAction:)];
    [topBarView addSubview:addBookmarkButton];

    NSRect spinnerFrame = NSMakeRect(NSMaxX(addBookmarkFrame) + 6.0, 8.0, spinnerWidth, spinnerWidth);
    progressIndicator = [[NSProgressIndicator alloc] initWithFrame:spinnerFrame];
    [progressIndicator setAutoresizingMask:NSViewMinXMargin];
    [progressIndicator setStyle:NSProgressIndicatorSpinningStyle];
    [progressIndicator setDisplayedWhenStopped:NO];
    [topBarView addSubview:progressIndicator];

    [contentView addSubview:topBarView];
    [topBarView release];
    [backButton release];
    [forwardButton release];
    [urlField release];
    [addBookmarkButton release];
    [progressIndicator release];

    /* --- ブックマークバー ---
     * 「▼ブックマーク」の細い帯は常時表示し、押した時だけ実際の
     * ブックマーク行が下に現れる折りたたみ式。画面が狭いG4等(1024x768)
     * でもメイン領域を広く保てるように、既定では畳んだ状態にしている。 */
    float initialTotalH = bookmarkToggleStripHeight;
    NSRect bookmarkBarFrame = NSMakeRect(0.0, contentBounds.size.height - topBarHeight - initialTotalH,
                                          contentBounds.size.width, initialTotalH);
    bookmarkBarView = [[NSView alloc] initWithFrame:bookmarkBarFrame];
    [bookmarkBarView setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [contentView addSubview:bookmarkBarView];

    NSRect toggleFrame = NSMakeRect(0.0, initialTotalH - bookmarkToggleStripHeight,
                                     contentBounds.size.width, bookmarkToggleStripHeight);
    bookmarkToggleButton = [[NSButton alloc] initWithFrame:toggleFrame];
    [bookmarkToggleButton setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [bookmarkToggleButton setBordered:NO];
    [[bookmarkToggleButton cell] setAlignment:NSCenterTextAlignment];
    [bookmarkToggleButton setTarget:self];
    [bookmarkToggleButton setAction:@selector(toggleBookmarkBarAction:)];
    [bookmarkBarView addSubview:bookmarkToggleButton];
    [bookmarkToggleButton release];
    [self updateBookmarkToggleTitle];

    /* ダウンロードの進み具合。帯(トグルボタン)の子として置き、普段は隠す。
     * 位置は表示のたびにウィンドウ幅から決める(layoutDownloadProgress) */
    downloadLabel = [[NSTextField alloc] initWithFrame:NSZeroRect];
    [downloadLabel setEditable:NO];
    [downloadLabel setSelectable:NO];
    [downloadLabel setBezeled:NO];
    [downloadLabel setDrawsBackground:NO];
    [downloadLabel setAlignment:NSRightTextAlignment];
    [downloadLabel setFont:[NSFont systemFontOfSize:9.0]];
    [downloadLabel setTextColor:[NSColor grayColor]];
    [downloadLabel setHidden:YES];
    [bookmarkToggleButton addSubview:downloadLabel];
    [downloadLabel release];

    downloadBar = [[NSProgressIndicator alloc] initWithFrame:NSZeroRect];
    [downloadBar setStyle:NSProgressIndicatorBarStyle];
    [downloadBar setControlSize:NSSmallControlSize];
    [downloadBar setIndeterminate:NO];
    [downloadBar setMinValue:0.0];
    [downloadBar setHidden:YES];
    [bookmarkToggleButton addSubview:downloadBar];
    [downloadBar release];

    [bookmarkBarView release];

    /* --- 3ペインsplit view(右ペインは既定で幅0=折りたたみ) --- */
    NSRect splitFrame = NSMakeRect(0.0, 0.0, contentBounds.size.width,
                                    contentBounds.size.height - topBarHeight - initialTotalH);
    splitView = [[NSSplitView alloc] initWithFrame:splitFrame];
    [splitView setVertical:YES];
    [splitView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [splitView setDelegate:self];

    float dividerThickness = [splitView dividerThickness];
    float leftWidth = 200.0;
    float rightWidth = 0.0;
    float centerWidth = splitFrame.size.width - leftWidth - rightWidth - (dividerThickness * 2.0);

    NSRect leftFrame = NSMakeRect(0.0, 0.0, leftWidth, splitFrame.size.height);
    NSRect centerFrame = NSMakeRect(leftWidth + dividerThickness, 0.0, centerWidth, splitFrame.size.height);
    NSRect rightFrame = NSMakeRect(NSMaxX(centerFrame) + dividerThickness, 0.0, rightWidth, splitFrame.size.height);

    /* 左: 見出しテーブル */
    leftScrollView = [[NSScrollView alloc] initWithFrame:leftFrame];
    [leftScrollView setHasVerticalScroller:YES];
    [leftScrollView setAutohidesScrollers:YES];
    [leftScrollView setBorderType:NSBezelBorder];

    headingTableView = [[NSTableView alloc] initWithFrame:[[leftScrollView contentView] bounds]];
    headingColumn = [[NSTableColumn alloc] initWithIdentifier:@"heading"];
    [headingColumn setWidth:180.0];
    [[headingColumn headerCell] setStringValue:PWRL(@"headings")];
    [headingTableView addTableColumn:headingColumn];
    [headingColumn release];
    [headingTableView setDataSource:self];
    [headingTableView setDelegate:self];

    [leftScrollView setDocumentView:headingTableView];
    [headingTableView release];

    /* 中央: 本文 */
    centerScrollView = [[NSScrollView alloc] initWithFrame:centerFrame];
    [centerScrollView setHasVerticalScroller:YES];
    [centerScrollView setAutohidesScrollers:YES];
    [centerScrollView setBorderType:NSBezelBorder];

    bodyTextView = [[NSTextView alloc] initWithFrame:[[centerScrollView contentView] bounds]];
    [bodyTextView setEditable:NO];
    [bodyTextView setSelectable:YES];
    [bodyTextView setDelegate:self];
    [bodyTextView setVerticallyResizable:YES];
    [bodyTextView setHorizontallyResizable:NO];
    [bodyTextView setAutoresizingMask:NSViewWidthSizable];
    [[bodyTextView textContainer] setWidthTracksTextView:YES];

    [centerScrollView setDocumentView:bodyTextView];
    [bodyTextView release];

    /* 右: 画像プレビュー(隠すボタン + 画像) */
    rightContainerView = [[NSView alloc] initWithFrame:rightFrame];

    float hideButtonHeight = 24.0;
    NSRect hideButtonFrame = NSMakeRect(4.0, rightFrame.size.height - hideButtonHeight - 4.0,
                                         rightFrame.size.width - 8.0, hideButtonHeight);
    hideImageButton = [[NSButton alloc] initWithFrame:hideButtonFrame];
    [hideImageButton setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [hideImageButton setBezelStyle:NSRoundedBezelStyle];
    [hideImageButton setTitle:PWRL(@"hideImage")];
    [hideImageButton setTarget:self];
    [hideImageButton setAction:@selector(hideImageAction:)];
    [rightContainerView addSubview:hideImageButton];
    [hideImageButton release];

    NSRect rightScrollFrame = NSMakeRect(0.0, 0.0, rightFrame.size.width,
                                          rightFrame.size.height - hideButtonHeight - 8.0);
    rightScrollView = [[NSScrollView alloc] initWithFrame:rightScrollFrame];
    [rightScrollView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [rightScrollView setHasVerticalScroller:YES];
    [rightScrollView setAutohidesScrollers:YES];
    [rightScrollView setBorderType:NSBezelBorder];

    imageView = [[NSImageView alloc] initWithFrame:[[rightScrollView contentView] bounds]];
    [imageView setImageScaling:NSScaleProportionally];
    [imageView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];

    [rightScrollView setDocumentView:imageView];
    [imageView release];

    [rightContainerView addSubview:rightScrollView];
    [rightScrollView release];

    [splitView addSubview:leftScrollView];
    [splitView addSubview:centerScrollView];
    [splitView addSubview:rightContainerView];

    [leftScrollView release];
    [centerScrollView release];
    [rightContainerView release];

    [contentView addSubview:splitView];
    [splitView release];
}

#pragma mark - NSSplitViewの手動レイアウト(TigerにsetPosition:ofDividerAtIndex:が無いため)

- (void)splitView:(NSSplitView *)sender resizeSubviewsWithOldSize:(NSSize)oldSize {
    NSRect bounds = [sender bounds];
    float dividerThickness = [sender dividerThickness];
    float height = bounds.size.height;

    float leftWidth = [leftScrollView frame].size.width;
    float rightWidth = [rightContainerView frame].size.width;

    float centerWidth = bounds.size.width - leftWidth - rightWidth - (dividerThickness * 2.0);
    if (centerWidth < 0.0) {
        centerWidth = 0.0;
    }

    NSRect leftFrame = NSMakeRect(0.0, 0.0, leftWidth, height);
    NSRect centerFrame = NSMakeRect(leftWidth + dividerThickness, 0.0, centerWidth, height);
    NSRect rightFrame = NSMakeRect(NSMaxX(centerFrame) + dividerThickness, 0.0, rightWidth, height);

    [leftScrollView setFrame:leftFrame];
    [centerScrollView setFrame:centerFrame];
    [rightContainerView setFrame:rightFrame];
}

- (BOOL)splitView:(NSSplitView *)sender canCollapseSubview:(NSView *)subview {
    /* YESを返すと、右端までドラッグした時に右ペインが画面外(1e6, 1e6)へ退避され、
     * Tigerにはコードから元に戻す公開APIが無い(画像をクリックしても出てこなくなる)。
     * NOでも幅0まで縮められるので、折りたたみ機能自体を使わない。 */
    return NO;
}

/* 右ペインを指定幅で配置し直す。
 * adjustSubviewsはdelegateを呼ばず、左ペインまで比例配分で縮めてしまうため
 * ここでは使わずframeを直接設定する。 */
- (void)layoutRightPaneWithWidth:(float)width {
    NSRect bounds = [splitView bounds];
    NSRect leftFrame = [leftScrollView frame];
    float maxLeftWidth = bounds.size.width - width - ([splitView dividerThickness] * 2.0);

    /* 左ペインが広げられていて右ペインの入る余地が無い場合だけ、左を縮める */
    if (maxLeftWidth < 0.0) {
        maxLeftWidth = 0.0;
    }
    if (leftFrame.size.width > maxLeftWidth) {
        leftFrame.size.width = maxLeftWidth;
        [leftScrollView setFrame:leftFrame];
    }

    [rightContainerView setFrame:NSMakeRect(bounds.size.width - width, 0.0,
                                            width, bounds.size.height)];
    [self splitView:splitView resizeSubviewsWithOldSize:bounds.size];
    [splitView setNeedsDisplay:YES];
}

- (void)collapseRightPane {
    [self layoutRightPaneWithWidth:0.0];
}

/* 画像が見える幅(rightPaneMinimumWidth)で既に開いていれば、ユーザーが調整した
 * 幅を尊重して何もしない。閉じている・狭すぎる場合は既定幅まで開く。 */
- (void)expandRightPane {
    float minimumCenterWidth = 150.0;

    if ([rightContainerView frame].size.width >= rightPaneMinimumWidth) {
        return;
    }

    /* ウィンドウが狭い時は本文の幅を残すため控えめに開く。ただし最低幅は確保する */
    float width = [splitView bounds].size.width - [leftScrollView frame].size.width
        - ([splitView dividerThickness] * 2.0) - minimumCenterWidth;
    if (width > rightPaneExpandedWidth) {
        width = rightPaneExpandedWidth;
    }
    if (width < rightPaneMinimumWidth) {
        width = rightPaneMinimumWidth;
    }
    [self layoutRightPaneWithWidth:width];
}

- (void)hideImageAction:(id)sender {
    [self collapseRightPane];
}

#pragma mark - URL入力

/* "yahoo.co.jp"のようなドメインらしき文字列だけをURLとみなし、それ以外
 * (スペースを含む・ドットが無い等)は検索ワードとして扱う簡易判定。
 * Wikipedia等の検索フォーム自体はまだ扱えないため、URL欄からの検索で
 * 代用できるようにする対応。 */
- (BOOL)looksLikeURL:(NSString *)text {
    if ([text rangeOfString:@" "].location != NSNotFound) {
        return NO;
    }
    if ([text rangeOfString:@"://"].location != NSNotFound) {
        return YES;
    }
    NSRange dotRange = [text rangeOfString:@"."];
    if (dotRange.location == NSNotFound || dotRange.location == 0 ||
        NSMaxRange(dotRange) >= [text length]) {
        return NO;
    }
    return YES;
}

- (void)openAction:(id)sender {
    NSString *text = [urlField stringValue];
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([text length] == 0) {
        return;
    }

    NSURL *url;
    if ([self looksLikeURL:text]) {
        url = [NSURL URLWithString:text];
        if (!url || ![url scheme]) {
            /* スキームが省略されていたらhttps://を補う */
            url = [NSURL URLWithString:[@"https://" stringByAppendingString:text]];
        }
    } else {
        /* URLらしくない入力は検索へ。Googleは検証の結果、gbv=1(旧来の
         * 簡易HTMLモード)を付けてもJS必須のページに転送されてしまい
         * このアプリでは使えなかった。DuckDuckGoの素のHTML版エンドポイント
         * (html.duckduckgo.com/html/)はscriptタグ無しの静的HTMLで
         * 検索結果を返すため、こちらを使う */
        NSString *encoded = [text stringByAddingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
        url = [NSURL URLWithString:[NSString stringWithFormat:@"https://html.duckduckgo.com/html/?q=%@", encoded]];
    }
    if (!url) {
        return;
    }

    [self navigateToURL:url];
}

/* 現在表示中のページがあれば履歴に積んでから新しいページへ移動する。
 * (URL欄からの入力・見出しリンクのクリック・本文中のリンクのクリック全てから呼ばれる) */
/* 新しいページへの移動(URL欄からの入力・リンククリック・ブックマーク等)。
 * 「進む」で辿れるのは戻った直後だけ、という通常のブラウザの挙動に
 * 合わせ、新規移動では進む履歴を破棄する。 */
- (void)navigateToURL:(NSURL *)url {
    /* 履歴の更新(現在のページをnavigationHistoryへ積む/forwardHistoryを破棄)は
     * ここでは行わず、取得完了後に「実際にHTMLページだった」場合にのみ行う
     * (beginLoad:pushCurrentToHistory:参照)。ダウンロードだった場合に
     * 現在表示中のページの履歴状態を誤って書き換えないようにするため。 */
    [self beginLoad:url pushCurrentToHistory:YES];
}

/* 移動メニューの項目は、その操作ができる時だけ選べるようにする */
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL action = [item action];
    if (action == @selector(backAction:)) {
        return [navigationHistory count] > 0;
    }
    if (action == @selector(forwardAction:)) {
        return [forwardHistory count] > 0;
    }
    if (action == @selector(reloadAction:)) {
        return currentBaseURL != nil;
    }
    if (action == @selector(useBundledCurlAction:)) {
        /* メニューを開くたびに表示を最新にする(選んだcurlが消された場合など) */
        [self updateCurlMenu];
        return YES;
    }
    return YES;
}

/* 今のページを読み込み直す(履歴は変えない) */
- (void)reloadAction:(id)sender {
    if (currentBaseURL) {
        [self loadURL:currentBaseURL];
    }
}

/* URL欄に移って全体を選択し、すぐ新しいURLや検索語を打てるようにする */
- (void)openLocationAction:(id)sender {
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:urlField];
    [urlField selectText:nil];
}

- (void)backAction:(id)sender {
    if ([navigationHistory count] == 0) {
        return;
    }
    if (currentBaseURL) {
        PWRHistoryEntry *fwdEntry = [[PWRHistoryEntry alloc] initWithURL:currentBaseURL
                                                                     title:[currentPage pageTitle]];
        [forwardHistory addObject:fwdEntry];
        [fwdEntry release];
        [forwardButton setEnabled:YES];
    }
    PWRHistoryEntry *previous = [[navigationHistory lastObject] retain];
    [navigationHistory removeLastObject];
    [backButton setEnabled:([navigationHistory count] > 0)];
    [self rebuildHistoryMenu];
    [self loadURL:[previous url]];
    [previous release];
}

- (void)forwardAction:(id)sender {
    if ([forwardHistory count] == 0) {
        return;
    }
    if (currentBaseURL) {
        PWRHistoryEntry *backEntry = [[PWRHistoryEntry alloc] initWithURL:currentBaseURL
                                                                      title:[currentPage pageTitle]];
        [navigationHistory addObject:backEntry];
        [backEntry release];
        [backButton setEnabled:YES];
        [self rebuildHistoryMenu];
    }
    PWRHistoryEntry *next = [[forwardHistory lastObject] retain];
    [forwardHistory removeLastObject];
    [forwardButton setEnabled:([forwardHistory count] > 0)];
    [self loadURL:[next url]];
    [next release];
}

/* 戻るボタンを右クリック(control+クリック)した時に出す履歴一覧から、
 * 指定のページへ直接ジャンプする。それより新しい履歴は通常のブラウザ同様に破棄する。 */
- (void)jumpToHistoryEntry:(id)sender {
    int index = [sender tag];
    if (index < 0 || (unsigned int)index >= [navigationHistory count]) {
        return;
    }
    PWRHistoryEntry *entry = [[navigationHistory objectAtIndex:index] retain];
    [navigationHistory removeObjectsInRange:NSMakeRange(index, [navigationHistory count] - index)];
    [backButton setEnabled:([navigationHistory count] > 0)];
    [forwardHistory removeAllObjects];
    [forwardButton setEnabled:NO];
    [self rebuildHistoryMenu];
    [self loadURL:[entry url]];
    [entry release];
}

/* 戻るボタンの右クリックメニューを、現在の履歴内容に合わせて作り直す。
 * 直近に訪れたページを上に表示する(古いものほど下)。 */
- (void)rebuildHistoryMenu {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];
    int index = [navigationHistory count] - 1;
    NSEnumerator *e = [navigationHistory reverseObjectEnumerator];
    PWRHistoryEntry *entry;
    while ((entry = [e nextObject])) {
        NSString *displayTitle = [entry title];
        if ([displayTitle length] == 0) {
            displayTitle = [[entry url] absoluteString];
        }
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:displayTitle
                                                        action:@selector(jumpToHistoryEntry:)
                                                 keyEquivalent:@""];
        [item setTarget:self];
        [item setTag:index];
        [menu addItem:item];
        [item release];
        index--;
    }
    [backButton setMenu:menu];
    [menu release];
}

#pragma mark - ブックマーク

- (void)loadBookmarks {
    NSArray *saved = [[NSUserDefaults standardUserDefaults] arrayForKey:@"PWRBookmarks"];
    if (saved) {
        bookmarks = [saved mutableCopy];
    } else {
        bookmarks = [[NSMutableArray alloc] init];
    }
}

- (void)saveBookmarks {
    [[NSUserDefaults standardUserDefaults] setObject:bookmarks forKey:@"PWRBookmarks"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (void)addBookmarkAction:(id)sender {
    if (!currentBaseURL) {
        return;
    }
    NSString *urlString = [currentBaseURL absoluteString];

    /* 同じURLが既に登録済みなら追加しない */
    NSEnumerator *e = [bookmarks objectEnumerator];
    NSDictionary *existing;
    while ((existing = [e nextObject])) {
        if ([[existing objectForKey:@"url"] isEqualToString:urlString]) {
            return;
        }
    }

    NSString *title = [currentPage pageTitle];
    if ([title length] == 0) {
        title = urlString;
    }
    NSDictionary *entry = [NSDictionary dictionaryWithObjectsAndKeys:
        title, @"title", urlString, @"url", nil];
    [bookmarks addObject:entry];
    [self saveBookmarks];
    [self rebuildBookmarkBarButtons];
}

- (void)bookmarkClicked:(id)sender {
    int index = [sender tag];
    if (index < 0 || (unsigned int)index >= [bookmarks count]) {
        return;
    }
    NSDictionary *entry = [bookmarks objectAtIndex:index];
    NSURL *url = [NSURL URLWithString:[entry objectForKey:@"url"]];
    if (url) {
        [self navigateToURL:url];
    }
}

/* NSAlertにはaccessoryViewが無い(Leopard以降のAPI)ため、
 * テキスト入力欄付きの小さなモーダルパネルを自前で組む */
- (void)renameBookmarkAction:(id)sender {
    int index = [sender tag];
    if (index < 0 || (unsigned int)index >= [bookmarks count]) {
        return;
    }
    NSDictionary *entry = [bookmarks objectAtIndex:index];
    NSString *currentTitle = [entry objectForKey:@"title"];

    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0.0, 0.0, 320.0, 110.0)
                                                  styleMask:NSTitledWindowMask
                                                    backing:NSBackingStoreBuffered
                                                      defer:NO];
    [panel setTitle:PWRL(@"renameBookmark")];

    NSTextField *label = [[NSTextField alloc] initWithFrame:NSMakeRect(16.0, 78.0, 288.0, 17.0)];
    [label setStringValue:PWRL(@"renameBookmarkPrompt")];
    [label setEditable:NO];
    [label setSelectable:NO];
    [label setBezeled:NO];
    [label setDrawsBackground:NO];
    [[panel contentView] addSubview:label];
    [label release];

    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(16.0, 50.0, 288.0, 22.0)];
    [field setStringValue:(currentTitle ? currentTitle : @"")];
    [[panel contentView] addSubview:field];
    [field release];

    NSButton *cancelButton = [[NSButton alloc] initWithFrame:NSMakeRect(140.0, 12.0, 80.0, 26.0)];
    [cancelButton setBezelStyle:NSRoundedBezelStyle];
    [cancelButton setTitle:PWRL(@"cancel")];
    [cancelButton setTarget:self];
    [cancelButton setAction:@selector(renameCancelAction:)];
    [[panel contentView] addSubview:cancelButton];
    [cancelButton release];

    NSButton *okButton = [[NSButton alloc] initWithFrame:NSMakeRect(224.0, 12.0, 80.0, 26.0)];
    [okButton setBezelStyle:NSRoundedBezelStyle];
    [okButton setTitle:PWRL(@"ok")];
    [okButton setTarget:self];
    [okButton setAction:@selector(renameOKAction:)];
    [[panel contentView] addSubview:okButton];
    [panel setDefaultButtonCell:[okButton cell]];
    [okButton release];

    [panel makeFirstResponder:field];
    [field selectText:nil];

    int result = [NSApp runModalForWindow:panel];
    [panel orderOut:nil];

    if (result == 1) {
        NSString *newTitle = [[field stringValue]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([newTitle length] > 0) {
            NSMutableDictionary *updated = [NSMutableDictionary dictionaryWithDictionary:entry];
            [updated setObject:newTitle forKey:@"title"];
            [bookmarks replaceObjectAtIndex:index withObject:updated];
            [self saveBookmarks];
            [self rebuildBookmarkBarButtons];
        }
    }

    [panel release];
}

- (void)renameOKAction:(id)sender {
    [NSApp stopModalWithCode:1];
}

- (void)renameCancelAction:(id)sender {
    [NSApp stopModalWithCode:0];
}

- (void)deleteBookmarkAction:(id)sender {
    int index = [sender tag];
    if (index < 0 || (unsigned int)index >= [bookmarks count]) {
        return;
    }
    [bookmarks removeObjectAtIndex:index];
    [self saveBookmarks];
    [self rebuildBookmarkBarButtons];
}

/* ブックマークバーの中身をすべて作り直す。ブックマークの追加/削除/
 * 言語切り替えの度に呼ばれる。 */
/* ブックマーク行の中身(チップ)だけを片付ける。
 * 常時表示のbookmarkToggleButtonはここでは触らない。 */
- (void)clearBookmarkChips {
    NSArray *existingSubviews = [[bookmarkBarView subviews] copy];
    NSEnumerator *se = [existingSubviews objectEnumerator];
    NSView *v;
    while ((v = [se nextObject])) {
        if (v != bookmarkToggleButton) {
            [v removeFromSuperview];
        }
    }
    [existingSubviews release];
}

- (void)toggleBookmarkBarAction:(id)sender {
    bookmarkBarExpanded = !bookmarkBarExpanded;
    [self updateBookmarkToggleTitle];
    [self rebuildBookmarkBarButtons];
}

- (void)updateBookmarkToggleTitle {
    NSString *arrow = bookmarkBarExpanded ? PWRJPStr("▲") : PWRJPStr("▼");
    NSString *label = [NSString stringWithFormat:@"%@ %@", arrow, PWRL(@"bookmarksToggle")];

    /* [cell setAlignment:]だけだとattributedTitle使用時に反映されない
     * ことがあるため、段落スタイルとして直接中央揃えを埋め込む */
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    [style setAlignment:NSCenterTextAlignment];

    NSMutableDictionary *attrs = [NSMutableDictionary dictionary];
    [attrs setObject:[NSColor grayColor] forKey:NSForegroundColorAttributeName];
    [attrs setObject:[NSFont systemFontOfSize:9.0] forKey:NSFontAttributeName];
    [attrs setObject:style forKey:NSParagraphStyleAttributeName];
    /* 細い帯の中で文字がやや下に寄って見えるとの指摘を受け、
     * ベースラインを少し持ち上げて視覚的に中央へ近づける */
    [attrs setObject:[NSNumber numberWithFloat:1.5] forKey:NSBaselineOffsetAttributeName];
    [style release];

    NSAttributedString *attrTitle = [[NSAttributedString alloc] initWithString:label attributes:attrs];
    [bookmarkToggleButton setAttributedTitle:attrTitle];
    [attrTitle release];
}

/* ブックマーク行(チップ)を組み立てる。折りたたみ中(bookmarkBarExpanded==NO)
 * は「▼ブックマーク」の帯だけ残してチップは作らない。 */
- (void)rebuildBookmarkBarButtons {
    [self clearBookmarkChips];

    if (!bookmarkBarExpanded) {
        [self relayoutForBookmarkBarVisibility];
        return;
    }

    float x = 6.0;
    float buttonH = 15.0;
    float maxChipW = 140.0;
    float y = (bookmarkBarHeight - buttonH) / 2.0;
    int index = 0;
    NSFont *bookmarkFont = [NSFont systemFontOfSize:10.0];

    NSEnumerator *e = [bookmarks objectEnumerator];
    NSDictionary *entry;
    while ((entry = [e nextObject])) {
        NSString *title = [entry objectForKey:@"title"];

        /* ボタン型ではなく、隣とスペースの空いた文字リンクだけの見た目にする
         * (ブックマークが増えた時に窮屈にならないように、という要望対応) */
        NSButton *b = [[NSButton alloc] initWithFrame:NSMakeRect(x, y, 10.0, buttonH)];
        [b setBordered:NO];
        [b setTarget:self];
        [b setAction:@selector(bookmarkClicked:)];
        [b setTag:index];

        NSMutableDictionary *titleAttrs = [NSMutableDictionary dictionary];
        [titleAttrs setObject:[NSColor blackColor] forKey:NSForegroundColorAttributeName];
        [titleAttrs setObject:bookmarkFont forKey:NSFontAttributeName];
        NSAttributedString *attrTitle = [[NSAttributedString alloc] initWithString:title attributes:titleAttrs];
        [b setAttributedTitle:attrTitle];
        [attrTitle release];

        [b sizeToFit];
        float chipW = [b frame].size.width;
        if (chipW > maxChipW) {
            chipW = maxChipW;
        }
        [b setFrame:NSMakeRect(x, y, chipW, buttonH)];

        /* 右クリック(control+クリック)で名前変更・削除のメニューを出す */
        NSMenu *contextMenu = [[NSMenu alloc] initWithTitle:@""];
        NSMenuItem *renameItem = [[NSMenuItem alloc] initWithTitle:PWRL(@"renameBookmark")
                                                              action:@selector(renameBookmarkAction:)
                                                       keyEquivalent:@""];
        [renameItem setTarget:self];
        [renameItem setTag:index];
        [contextMenu addItem:renameItem];
        [renameItem release];
        NSMenuItem *deleteItem = [[NSMenuItem alloc] initWithTitle:PWRL(@"deleteBookmark")
                                                              action:@selector(deleteBookmarkAction:)
                                                       keyEquivalent:@""];
        [deleteItem setTarget:self];
        [deleteItem setTag:index];
        [contextMenu addItem:deleteItem];
        [deleteItem release];
        [b setMenu:contextMenu];
        [contextMenu release];

        [bookmarkBarView addSubview:b];
        [b release];

        /* 削除は右クリックのメニューで行う。以前はマウスを乗せると×ボタンを
         * 出していたが、反応する位置がずれていて実質押せなかったため廃止した */
        x += chipW + 18.0; /* 次のブックマークとの間に余白 */
        index++;
    }

    [self relayoutForBookmarkBarVisibility];
}

/* 「▼ブックマーク」の帯は常時表示、展開時だけブックマーク行の分の高さを足す。
 * トグルボタン自身の位置も、コンテナの高さが変わるたびに天井(一番上)に
 * 来るよう再計算する。 */
- (void)relayoutForBookmarkBarVisibility {
    NSView *contentView = [window contentView];
    NSRect contentBounds = [contentView bounds];
    float topBarH = 36.0;
    float totalH = bookmarkToggleStripHeight + (bookmarkBarExpanded ? bookmarkBarHeight : 0.0);

    NSRect bmFrame = NSMakeRect(0.0, contentBounds.size.height - topBarH - totalH,
                                 contentBounds.size.width, totalH);
    [bookmarkBarView setFrame:bmFrame];

    NSRect toggleFrame = NSMakeRect(0.0, totalH - bookmarkToggleStripHeight,
                                     contentBounds.size.width, bookmarkToggleStripHeight);
    [bookmarkToggleButton setFrame:toggleFrame];

    NSRect spFrame = NSMakeRect(0.0, 0.0, contentBounds.size.width,
                                 contentBounds.size.height - topBarH - totalH);
    [splitView setFrame:spFrame];
    [splitView adjustSubviews];

    /* setFrame:だけでは古い位置の描画が残る(残像)ことがあったため、
     * コンテンツビュー全体に再描画を明示的に指示する */
    [contentView setNeedsDisplay:YES];
    [bookmarkBarView setNeedsDisplay:YES];
    [splitView setNeedsDisplay:YES];
}

/* 履歴には積まずにページを読み込む(戻る操作専用の下位メソッド) */
- (void)loadURL:(NSURL *)url {
    [self beginLoad:url pushCurrentToHistory:NO];
}

/* URL取得を開始する。取得結果がHTMLページかファイルダウンロードかは
 * 取得が完了するまで分からないため、currentBaseURL/本文表示/履歴の
 * 更新はここでは行わず、取得完了後(didFinishWithData:context:)で
 * HTMLだと確定してから行う。こうすることで、リンク先が実はダウンロード
 * だった場合に現在表示中のページを誤って消してしまうのを防ぐ。 */
- (void)beginLoad:(NSURL *)url pushCurrentToHistory:(BOOL)pushCurrentToHistory {
    [self setStatus:PWRL(@"loading") statusKey:@"loading"];
    [progressIndicator startAnimation:nil];
    /* 前のダウンロードの表示が残っていれば消す(新しい読み込みが優先) */
    [self hideDownloadProgress];

    PWRNavigationRequest *req = [[PWRNavigationRequest alloc] initWithURL:url
                                                        pushCurrentToHistory:pushCurrentToHistory];
    /* 戻る/進むのキーを続けて押した時などに、前に頼んだページの結果が後から
     * 届いて表示を上書きしないよう、最後に頼んだものだけを受け付ける */
    latestPageRequest = req;
    CurlTaskRunner *runner = [[CurlTaskRunner alloc] initWithDelegate:self];
    if (PWRIsGoogleNewsArticleURL(url)) {
        /* Google Newsの記事リンクは中継ページ。まずそれを取得して記事のIDを得る */
        PWRGoogleNewsLookup *lookup = [[PWRGoogleNewsLookup alloc] initWithRequest:req];
        [runner fetchURL:url context:lookup];
        [lookup release];
    } else {
        [runner fetchURL:url context:req];
    }
    [runner release]; /* fetchURL内部で自己retainするのでここで手放してよい */
    [req release];
}

#pragma mark - ファイルダウンロード

/* バイト数を「12.0 MB」「850 KB」のような短い表記にする */
static NSString *PWRFormatBytes(long long bytes) {
    if (bytes >= 1024 * 1024) {
        return [NSString stringWithFormat:@"%.1f MB", (double)bytes / (1024.0 * 1024.0)];
    }
    return [NSString stringWithFormat:@"%d KB", (int)((bytes + 1023) / 1024)];
}

/* CurlTaskRunnerから、ダウンロードと分かったレスポンスについてだけ届く */
- (void)curlTaskRunner:(CurlTaskRunner *)runner receivedBytes:(long long)received
         expectedBytes:(long long)expected context:(id)context {
    if (context != latestPageRequest) {
        return; /* 画像の取得や、もう待っていない古い読み込み */
    }

    NSString *amount;
    if (expected > 0) {
        int percent = (int)(received * 100 / expected);
        if (percent > 100) {
            percent = 100;
        }
        amount = [NSString stringWithFormat:@"%@ / %@", PWRFormatBytes(received), PWRFormatBytes(expected)];
        [self setStatus:[NSString stringWithFormat:PWRL(@"downloadingPercent"), percent] statusKey:nil];
        [downloadBar setMaxValue:(double)expected];
        [downloadBar setDoubleValue:(double)received];
    } else {
        /* 大きさが分からない場合は動くバーは使わず(G3では描画が重い)、量だけ出す */
        amount = PWRFormatBytes(received);
        [self setStatus:PWRL(@"downloading") statusKey:nil];
    }

    [downloadLabel setStringValue:amount];
    [self layoutDownloadProgress]; /* 途中でウィンドウ幅が変わっても追従する */
    if (!downloadProgressShown) {
        downloadProgressShown = YES;
        [downloadLabel setHidden:NO];
    }
    [downloadBar setHidden:(expected <= 0)];
}

/* 「▼ブックマーク」の帯の右側1/3に、「7.3 MB / 12.0 MB」とバーを並べる */
- (void)layoutDownloadProgress {
    NSRect strip = [bookmarkToggleButton bounds];
    float labelW = 110.0;
    float right = strip.size.width - 8.0;
    float left = strip.size.width * 2.0 / 3.0;
    [downloadLabel setFrame:NSMakeRect(left, 0.0, labelW, strip.size.height)];
    [downloadBar setFrame:NSMakeRect(left + labelW + 6.0, 1.0,
                                     right - (left + labelW + 6.0), strip.size.height - 2.0)];
}

- (void)hideDownloadProgress {
    if (!downloadProgressShown) {
        return;
    }
    downloadProgressShown = NO;
    [downloadBar setHidden:YES];
    [downloadLabel setHidden:YES];
    [bookmarkToggleButton setNeedsDisplay:YES];
}

/* 取得済みのバイナリデータを、保存パネルで選んだ場所にそのまま書き出す。 */
- (void)saveDownloadedData:(NSData *)data suggestedFilename:(NSString *)suggestedFilename {
    if ([suggestedFilename length] == 0) {
        suggestedFilename = @"download";
    }

    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setTitle:PWRL(@"saveDownload")];

    int result = [panel runModalForDirectory:NSHomeDirectory() file:suggestedFilename];
    if (result == NSFileHandlingPanelOKButton) {
        if (![data writeToFile:[panel filename] atomically:YES]) {
            NSAlert *alert = [NSAlert alertWithMessageText:PWRL(@"networkError")
                                              defaultButton:PWRL(@"ok")
                                            alternateButton:nil
                                                otherButton:nil
                                 informativeTextWithFormat:@"%@", PWRL(@"downloadWriteFailed")];
            [alert runModal];
        }
    }
}

/* 取得はできたが表示できなかった画像について、理由を知らせる */
- (void)showImageErrorForData:(NSData *)data contentType:(NSString *)contentType {
    const char *bytes = (const char *)[data bytes];
    unsigned length = [data length];
    NSString *type = [contentType lowercaseString];
    NSString *format = nil;
    NSString *message;

    /* Content-Typeは実体と違うことがあるため、先にデータの中身で判定する */
    if (length >= 12 && memcmp(bytes + 4, "ftypavi", 7) == 0) {
        format = @"AVIF";
    } else if (type && [type rangeOfString:@"svg"].location != NSNotFound) {
        format = @"SVG";
    }

    if (format) {
        message = [NSString stringWithFormat:PWRL(@"imageUnsupportedFormat"), format];
    } else if (length == 0 || [type hasPrefix:@"text/"]) {
        message = PWRL(@"imageNotReturned");
    } else {
        message = PWRL(@"imageUnreadable");
    }

    NSAlert *alert = [NSAlert alertWithMessageText:PWRL(@"imageError")
                                      defaultButton:PWRL(@"ok")
                                    alternateButton:nil
                                        otherButton:nil
                         informativeTextWithFormat:@"%@", message];
    [alert runModal];
}

#pragma mark - CurlTaskRunnerDelegate

- (void)curlTaskRunner:(CurlTaskRunner *)runner didFinishWithData:(NSData *)data context:(id)context {
    [progressIndicator stopAnimation:nil];

    if ([context isKindOfClass:[NSURL class]]) {
        /* 画像取得の完了。ページ自体は変わっていないのでウィンドウタイトルには触れない */
        NSImage *image = PWRDataIsWebP(data) ? [PWRImageFromWebPData(data) retain]
                                             : [[NSImage alloc] initWithData:data];
        if (image && [[image representations] count] > 0) {
            [imageView setImage:image];
            [self expandRightPane];
        } else {
            /* 黙って終わると、クリックが効いていないように見えるため理由を出す */
            [self showImageErrorForData:data contentType:[runner responseContentType]];
        }
        [image release];
        return;
    }

    if ([context isKindOfClass:[PWRGoogleNewsLookup class]]) {
        [self continueGoogleNewsLookup:(PWRGoogleNewsLookup *)context data:data];
        return;
    }

    [self handlePageData:data runner:runner request:(PWRNavigationRequest *)context];
}

/* Google Newsの中継ページから、記事の本当のURLを得る2段階の処理。
 * 1. 中継ページ(/read/...)にある記事のID・時刻・署名を読み取る
 * 2. それをGoogleのサーバーに送り、記事のURLを教えてもらう
 * ブラウザではページ内のJavaScriptがこれを行って記事へ移動するが、コダマは
 * JavaScriptを動かさないため同じ問い合わせを自分で行う。途中で失敗した場合は
 * 中継ページをそのまま表示する(以前と同じ動作)。 */
- (void)continueGoogleNewsLookup:(PWRGoogleNewsLookup *)lookup data:(NSData *)data {
    PWRNavigationRequest *req = [lookup request];
    if (req != latestPageRequest) {
        return; /* もっと新しい読み込みが始まっている */
    }

    if (![lookup relayData]) {
        NSString *articleID = PWRFindQuotedAttribute(data, "data-n-a-id");
        NSString *timestamp = PWRFindQuotedAttribute(data, "data-n-a-ts");
        NSString *signature = PWRFindQuotedAttribute(data, "data-n-a-sg");
        if ([articleID length] == 0 || [timestamp length] == 0 || [signature length] == 0) {
            [self handlePageData:data runner:nil request:req];
            return;
        }
        [lookup setRelayData:data];

        NSString *inner = [NSString stringWithFormat:
            @"[\"garturlreq\",[[\"X\",\"X\",[\"X\",\"X\"],null,null,1,1,\"US:en\",null,1,null,null,null,"
            @"null,null,0,1],\"X\",\"X\",1,[1,1,1],1,1,null,0,0,null,0],\"%@\",%@,\"%@\"]",
            articleID, timestamp, signature];
        NSString *payload = [NSString stringWithFormat:@"[[[\"Fbv4je\",\"%@\",null,\"generic\"]]]",
            [[inner componentsSeparatedByString:@"\""] componentsJoinedByString:@"\\\""]];

        [progressIndicator startAnimation:nil];
        CurlTaskRunner *runner = [[CurlTaskRunner alloc] initWithDelegate:self];
        [runner postFormToURL:[NSURL URLWithString:@"https://news.google.com/_/DotsSplashUi/data/batchexecute"]
                         name:@"f.req" value:payload context:lookup];
        [runner release];
        return;
    }

    NSURL *articleURL = PWRArticleURLFromGoogleNewsResponse(data);
    if (articleURL) {
        [self beginLoad:articleURL pushCurrentToHistory:[req pushCurrentToHistory]];
    } else {
        [self handlePageData:[lookup relayData] runner:nil request:req];
    }
}

/* 取得したページ(HTMLページ or ファイルダウンロード)を処理する。
 * runnerがnilの場合はダウンロード判定をせずHTMLページとして扱う */
- (void)handlePageData:(NSData *)data runner:(CurlTaskRunner *)runner request:(PWRNavigationRequest *)req {
    if (req != latestPageRequest) {
        return; /* もっと新しい読み込みが始まっている */
    }
    latestPageRequest = nil;
    [self hideDownloadProgress];
    /* URL取得の完了(HTMLページ or ファイルダウンロード)。
     * URLの拡張子だけでは/download/kodamaのような拡張子なしの
     * ダウンロードルートを判定できないため、実際のレスポンスヘッダ
     * (Content-Disposition/Content-Type)を見て判断する。 */
    if (runner && [runner responseLooksLikeDownloadForData:data]) {
        NSString *suggestedName = [runner responseSuggestedFilename];
        if ([suggestedName length] == 0) {
            suggestedName = [[[req url] path] lastPathComponent];
        }
        /* 現在のページ状態(履歴・URL欄・本文)には一切触れない。
         * loading表示にしていたステータスだけを元に戻す。 */
        /* (読み込み開始時の「読み込み中...」やダウンロード中の表示は残さない) */
        if ([[currentPage pageTitle] length] > 0) {
            [currentStatusKey release];
            currentStatusKey = nil;
            [window setTitle:[NSString stringWithFormat:@"%@ - %@", [currentPage pageTitle], PWRL(@"appName")]];
        } else {
            [self setStatus:PWRL(@"ready") statusKey:@"ready"];
        }
        [self saveDownloadedData:data suggestedFilename:suggestedName];
        return;
    }

    /* HTMLページだと確定したので、ここで初めて実際にページ遷移を行う */
    if ([req pushCurrentToHistory]) {
        if (currentBaseURL) {
            PWRHistoryEntry *entry = [[PWRHistoryEntry alloc] initWithURL:currentBaseURL
                                                                      title:[currentPage pageTitle]];
            [navigationHistory addObject:entry];
            [entry release];
            [backButton setEnabled:YES];
            [self rebuildHistoryMenu];
        }
        [forwardHistory removeAllObjects];
        [forwardButton setEnabled:NO];
    }

    [currentBaseURL release];
    currentBaseURL = [[req url] retain];
    [urlField setStringValue:[[req url] absoluteString]];
    [self collapseRightPane];

    PWRParsedPage *page = [HTMLParserEngine parsePageFromData:data baseURL:currentBaseURL];
    if (!page) {
        [self setStatus:PWRL(@"parseError") statusKey:@"parseError"];
        return;
    }
    [self displayParsedPage:page];
}

- (void)curlTaskRunner:(CurlTaskRunner *)runner didFailWithError:(NSString *)message context:(id)context {
    [progressIndicator stopAnimation:nil];
    if (context == latestPageRequest) {
        [self hideDownloadProgress];
    }
    [self setStatus:message statusKey:nil];

    NSAlert *alert = [NSAlert alertWithMessageText:PWRL(@"networkError")
                                      defaultButton:PWRL(@"ok")
                                    alternateButton:nil
                                        otherButton:nil
                         informativeTextWithFormat:@"%@", message];
    [alert runModal];
}

#pragma mark - ページ表示

- (void)displayParsedPage:(PWRParsedPage *)page {
    /* <meta http-equiv="refresh">を持つ「クッションページ」だった場合は、
     * それ自体を表示せず目的のページへそのまま差し替える。履歴には
     * クッションページの方は積まない(戻った時にまた転送されて実質
     * 戻れなくなるのを防ぐため)。自己参照ループの簡易対策として、
     * 転送先が今読み込んだURLと同じ場合だけは追従しない。 */
    NSURL *refreshURL = [page metaRefreshURL];
    if (refreshURL && ![[refreshURL absoluteString] isEqualToString:[currentBaseURL absoluteString]]) {
        [self loadURL:refreshURL];
        return;
    }

    [currentPage release];
    currentPage = [page retain];

    [self showBodyText];

    /* 見出しテーブルの選択行はreloadData後も行番号ベースで残ってしまう
     * (以前のページで選択していた行が新しいページでもたまたま有効な
     * 行数内だと、そのまま選択状態が残る)。ここで明示的に解除しておかないと、
     * reloadDataで行数が減った際にAppKitが選択行を範囲内へ自動的に
     * 詰め直し、その結果tableViewSelectionDidChange:が呼ばれて新しい
     * ページの無関係な見出し(関連記事など)へ本文が自動スクロールして
     * しまうことがあった。 */
    [headingTableView deselectAll:nil];
    [headingTableView reloadData];

    /* 本文スクロールビューも、選択解除だけでは前のページのスクロール
     * 位置がそのまま残ってしまうため、明示的に先頭へ戻す。 */
    [bodyTextView scrollRangeToVisible:NSMakeRange(0, 0)];

    /* ページに<title>があればウィンドウタイトルに反映する(通常のブラウザと同じ動作) */
    NSString *pageTitle = [page pageTitle];
    if ([pageTitle length] > 0) {
        [currentStatusKey release];
        currentStatusKey = nil;
        [window setTitle:[NSString stringWithFormat:@"%@ - %@", pageTitle, PWRL(@"appName")]];
    } else {
        [self setStatus:PWRL(@"ready") statusKey:@"ready"];
    }
}

#pragma mark - NSTableViewDataSource / NSTableViewDelegate(非公式プロトコル)

- (int)numberOfRowsInTableView:(NSTableView *)tableView {
    return [[currentPage headings] count];
}

- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)column row:(int)row {
    PWRHeading *heading = [[currentPage headings] objectAtIndex:row];
    NSString *indent = @"";
    if ([heading level] == 2) {
        indent = @"  ";
    } else if ([heading level] == 3) {
        indent = @"    ";
    }
    /* 「・」が無いと同レベルの見出しが並んだ時に記事の切れ目が分かりにくい
     * という報告を受け、先頭に付ける */
    return [NSString stringWithFormat:PWRJPStr("・%@%@"), indent, [heading title]];
}

- (void)tableViewSelectionDidChange:(NSNotification *)note {
    int row = [headingTableView selectedRow];
    if (row < 0 || (unsigned int)row >= [[currentPage headings] count]) {
        return;
    }
    PWRHeading *heading = [[currentPage headings] objectAtIndex:row];

    NSURL *link = [heading linkURL];
    if (link) {
        /* ポータルサイト等、見出しが実質「別記事へのリンク」の場合はページ遷移する */
        [self navigateToURL:link];
        return;
    }

    NSRange range = NSMakeRange([heading bodyLocation], 1);
    [bodyTextView scrollRangeToVisible:range];
}

#pragma mark - NSTextViewDelegate(非公式プロトコル): 本文中のリンクのクリック

- (BOOL)textView:(NSTextView *)textView clickedOnLink:(id)link atIndex:(unsigned)charIndex {
    if (![link isKindOfClass:[PWRLinkTarget class]]) {
        return NO;
    }
    PWRLinkTarget *target = (PWRLinkTarget *)link;

    if ([target kind] == PWRLinkKindPage) {
        /* 関連ニュース/アクセスランキング等、本文中の通常のテキストリンクをクリックした場合。
         * 見出しリンクと同じくページ遷移として扱う */
        [self navigateToURL:[target url]];
        return YES;
    }

    NSURL *imageURL = [target url];

    /* 画像取得中はウィンドウタイトル(ページタイトル表示)を変えず、スピナーのみ回す */
    [progressIndicator startAnimation:nil];

    CurlTaskRunner *runner = [[CurlTaskRunner alloc] initWithDelegate:self];
    [runner fetchImageURL:imageURL refererURL:currentBaseURL context:imageURL];
    [runner release];
    return YES;
}

#pragma mark - ステータス表示(ウィンドウタイトル)

- (void)setStatus:(NSString *)text statusKey:(NSString *)key {
    [currentStatusKey release];
    currentStatusKey = [key copy];
    [window setTitle:[NSString stringWithFormat:@"%@ - %@", PWRL(@"appName"), text]];
}

@end
