#import "HTMLParserEngine.h"
#import "PWRCompat.h"
#import "PWRLocalization.h"
#include <libxml/HTMLparser.h>
#include <libxml/tree.h>
#include <libxml/xmlstring.h>
#include <string.h>

#pragma mark - 文字エンコーディング検出

/* HTMLの先頭付近からmeta charsetの宣言を素朴に読み取る。
 * このlibxml2(2.6.16)はエンコーディング自動検出が不安定で、
 * Shift_JIS宣言のページ(ITmedia等)で文字化けすることを実機で
 * 確認したため、検出できた場合は明示的にhtmlReadMemoryへ
 * エンコーディング名を渡すようにする。 */
static NSString *PWRDetectCharset(NSData *htmlData) {
    unsigned int scanLen = [htmlData length] < 4096 ? [htmlData length] : 4096;
    NSMutableData *working = [NSMutableData dataWithBytes:[htmlData bytes] length:scanLen];
    [working appendBytes:"\0" length:1];
    const char *base = (const char *)[working bytes];

    const char *marker = strcasestr(base, "charset=");
    if (!marker) {
        return nil;
    }
    marker += strlen("charset=");

    while (*marker == '"' || *marker == '\'' || *marker == ' ') {
        marker++;
    }

    char buf[64];
    unsigned int i = 0;
    while (i < sizeof(buf) - 1 && marker[i] &&
           marker[i] != '"' && marker[i] != '\'' && marker[i] != ' ' &&
           marker[i] != ';' && marker[i] != '>' && marker[i] != '\n' && marker[i] != '\r') {
        buf[i] = marker[i];
        i++;
    }
    buf[i] = '\0';

    if (i == 0) {
        return nil;
    }
    return [NSString stringWithUTF8String:buf];
}

#pragma mark - script/styleの生テキスト除去(libxml2に渡す前の前処理)

/* このlibxml2(2.6.16)のHTMLパーサーは、<script>の中身をHTML5仕様通りの
 * 「閉じタグが出るまで完全な生テキスト」として扱えないことがある。
 * 実際のニュースサイトで、JSのテンプレートリテラル内に書かれた
 * "<div class=...>" のようなタグっぽい文字列を見て、誤ってscript要素の
 * 外に出たと誤認識し、以降のJSコードがそのまま本文に漏れて表示される
 * 問題を確認した。パーサーに渡す前に、生バイト列の段階で該当タグの
 * 中身を確実に取り除いてこれを回避する。 */
/* script/styleの両方を1回の走査で取り除く。
 * 以前はscript用・style用で別々に(コピー→走査→コピー)を行っており、
 * ページ全体のバイト列を都合4回複製していた。G3のような非力な機体では
 * この前処理だけでも無視できないコストになるため、NUL終端用の複製を
 * 1回だけにし、script/styleどちらが先に出てきても1パスで処理する。 */
static NSData *PWRStripRawTextBlocks(NSData *htmlData) {
    NSMutableData *working = [NSMutableData dataWithData:htmlData]; /* strcasestr/strchr用にNUL終端(1回だけ) */
    [working appendBytes:"\0" length:1];

    const char *base = (const char *)[working bytes];
    long totalLen = (long)[working length] - 1;

    NSMutableData *result = [NSMutableData dataWithCapacity:(unsigned)totalLen];
    long pos = 0;
    while (pos < totalLen) {
        const char *scriptOpen = strcasestr(base + pos, "<script");
        const char *styleOpen = strcasestr(base + pos, "<style");

        const char *foundOpen;
        const char *closeTag;
        if (scriptOpen && (!styleOpen || scriptOpen < styleOpen)) {
            foundOpen = scriptOpen;
            closeTag = "</script";
        } else if (styleOpen) {
            foundOpen = styleOpen;
            closeTag = "</style";
        } else {
            foundOpen = NULL;
            closeTag = NULL;
        }

        if (!foundOpen) {
            [result appendBytes:(base + pos) length:(totalLen - pos)];
            break;
        }
        long openStart = foundOpen - base;
        [result appendBytes:(base + pos) length:(openStart - pos)];

        const char *gt = strchr(foundOpen, '>');
        if (!gt) {
            /* 開始タグ自体が壊れている場合はそれ以降を丸ごと捨てて終了 */
            break;
        }
        long afterOpenTag = (gt - base) + 1;

        const char *foundClose = strcasestr(base + afterOpenTag, closeTag);
        long nextPos;
        if (foundClose) {
            const char *closeGt = strchr(foundClose, '>');
            nextPos = closeGt ? (closeGt - base) + 1 : totalLen;
        } else {
            nextPos = totalLen; /* 閉じタグが無ければ末尾まで捨てる */
        }
        pos = nextPos;
    }

    return result;
}

#pragma mark - PWRLinkTarget

@implementation PWRLinkTarget

- (id)initWithURL:(NSURL *)aURL kind:(PWRLinkKind)aKind {
    self = [super init];
    if (self) {
        url = [aURL retain];
        kind = aKind;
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

- (PWRLinkKind)kind {
    return kind;
}

@end

#pragma mark - PWRHeading

@implementation PWRHeading

- (id)initWithTitle:(NSString *)aTitle
              level:(int)aLevel
       bodyLocation:(unsigned int)aLocation
            linkURL:(NSURL *)aLinkURL {
    self = [super init];
    if (self) {
        title = [aTitle copy];
        level = aLevel;
        bodyLocation = aLocation;
        linkURL = [aLinkURL retain];
    }
    return self;
}

- (void)dealloc {
    [title release];
    [linkURL release];
    [super dealloc];
}

- (NSString *)title {
    return title;
}

- (int)level {
    return level;
}

- (NSURL *)linkURL {
    return linkURL;
}

- (unsigned int)bodyLocation {
    return bodyLocation;
}

@end

#pragma mark - PWRParsedPage

@implementation PWRParsedPage

- (id)initWithHeadings:(NSArray *)aHeadings
               bodyText:(NSAttributedString *)aBodyText
              imageURLs:(NSArray *)anImageURLs
              pageTitle:(NSString *)aPageTitle
         metaRefreshURL:(NSURL *)aMetaRefreshURL {
    self = [super init];
    if (self) {
        headings = [aHeadings copy];
        bodyText = [aBodyText copy];
        imageURLs = [anImageURLs copy];
        pageTitle = [aPageTitle copy];
        metaRefreshURL = [aMetaRefreshURL retain];
    }
    return self;
}

- (void)dealloc {
    [headings release];
    [bodyText release];
    [imageURLs release];
    [pageTitle release];
    [metaRefreshURL release];
    [super dealloc];
}

- (NSString *)pageTitle {
    return pageTitle;
}

- (NSURL *)metaRefreshURL {
    return metaRefreshURL;
}

- (NSArray *)headings {
    return headings;
}

- (NSAttributedString *)bodyText {
    return bodyText;
}

- (NSArray *)imageURLs {
    return imageURLs;
}

@end

#pragma mark - DOM走査用の内部コンテキスト(libxml2のCツリーをたどりながら組み立てる)

typedef struct {
    NSMutableArray *headings;
    NSMutableAttributedString *body;
    NSMutableArray *imageURLs;
    NSURL *baseURL;
} PWRWalkContext;

static NSString *PWRStringFromXmlChar(const xmlChar *s) {
    if (!s) {
        return @"";
    }
    return [NSString stringWithUTF8String:(const char *)s];
}

/* 連続する空白・改行を半角スペース1個に圧縮する。
 * 空白だけのテキストノード(要素と要素の間の区切り)は完全に消さず
 * 半角スペース1個として残すことで、"text<a>link</a>more" のような
 * 単語同士がくっついてしまうのを防ぐ。 */
static NSString *PWRCollapseWhitespace(NSString *s) {
    if ([s length] == 0) {
        return @"";
    }
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *trimmed = [s stringByTrimmingCharactersInSet:ws];
    if ([trimmed length] == 0) {
        return @" ";
    }

    /* Tiger(10.4)のFoundationにはcomponentsSeparatedByCharactersInSet:が
     * 存在しない(Leopard以降のAPI)ため、NSScannerで単語ごとに拾う */
    NSMutableArray *nonEmptyParts = [NSMutableArray array];
    NSScanner *scanner = [NSScanner scannerWithString:trimmed];
    [scanner setCharactersToBeSkipped:nil];
    while (![scanner isAtEnd]) {
        [scanner scanCharactersFromSet:ws intoString:NULL];
        NSString *word = nil;
        if ([scanner scanUpToCharactersFromSet:ws intoString:&word] && [word length] > 0) {
            [nonEmptyParts addObject:word];
        }
    }
    NSString *collapsed = [nonEmptyParts componentsJoinedByString:@" "];

    if ([ws characterIsMember:[s characterAtIndex:0]]) {
        collapsed = [@" " stringByAppendingString:collapsed];
    }
    if ([ws characterIsMember:[s characterAtIndex:([s length] - 1)]]) {
        collapsed = [collapsed stringByAppendingString:@" "];
    }
    return collapsed;
}

static void PWRAppendPlain(NSString *text, PWRWalkContext *ctx) {
    if ([text length] == 0) {
        return;
    }
    NSAttributedString *chunk = [[NSAttributedString alloc] initWithString:text];
    [ctx->body appendAttributedString:chunk];
    [chunk release];
}

/* 直前の要素が改行なしで終わっている場合に改行を1つ補う。
 * ブロック要素の"後ろ"にしか区切りを入れていないと、直前の要素との
 * 間に何も無かった場合(例: <nav>ホーム</nav><h1>...</h1>)にテキストが
 * くっついてしまうため、ブロック要素の"前"にも保険として呼ぶ。 */
static void PWREnsureSeparation(PWRWalkContext *ctx) {
    unsigned int len = [ctx->body length];
    if (len == 0) {
        return;
    }
    if ([[ctx->body string] characterAtIndex:(len - 1)] != '\n') {
        PWRAppendPlain(@"\n", ctx);
    }
}

/* PWREnsureSeparationと同じ判定を、bodyの末尾ではなく指定位置(pos)の
 * 直前に対して行い、必要なら改行をその位置へ挿入する。ブロック要素の
 * 中身を後から追加してみて実際に何か残った場合にだけ区切りを入れたい
 * ケース(PWRAppendNodeのisBlock処理)で使う。 */
static void PWRInsertSeparationAt(PWRWalkContext *ctx, unsigned int pos) {
    if (pos == 0) {
        return;
    }
    if ([[ctx->body string] characterAtIndex:(pos - 1)] != '\n') {
        NSAttributedString *nl = [[NSAttributedString alloc] initWithString:@"\n"];
        [ctx->body insertAttributedString:nl atIndex:pos];
        [nl release];
    }
}

/* class/id名にナビゲーション由来と分かる特徴的な語を含む要素を除外する。
 * <nav>タグを使わずdivでメニューを組んでいるサイト(FNN等)向けの対策。
 * "nav"や"header"のような一般的すぎる語は記事本文側のクラス名(例:
 * article-header)を誤って除外してしまう恐れがあるため避け、
 * 実サイトで確認できた"gnav"のような誤検知の少ない語に絞っている。
 * BrandText/OwnedAd/SuperBanner/SideLink/in-feed-Nativeは、ITmedia等が
 * 使っているGoogle Ad Manager系の広告枠class/idで実サイトで確認した。
 * "accr"はYahoo!ニュース記事ページの本文コンテナ内に同居している
 * 「アクセスランキング」サイドバー(id="accr"/"zcaccr")のdiv idで、
 * 実記事HTMLで確認した。本文コンテナ検出だけでは記事本文と同じ
 * コンテナの中にあるこの手のウィジェットを除外できないため必要。
 * "colBoxFeedback"等/"endlink"/"RcolFeatures"もITmediaの実記事HTMLで
 * 確認したサイドバー/関連記事系の語。ITmediaは本文自体がHTMLコメント
 * (<!-- cmsBodyMainStart/End -->)で区切られているだけでタグに
 * 包まれていないため本文コンテナ検出が使えず、代わりにノイズ側を
 * 個別に除外する必要がある。endlinkは末尾の「関連記事」欄
 * (id="endlinkConnection")、RcolFeaturesは「あなたにおすすめの記事PR」欄。
 * colBoxFeedback/colBoxMailmag/colBoxRanking/colBoxRecruitはFeedBack/
 * お知らせ/ランキング等の右カラムウィジェットの完全なclass名。
 * 親の"colBox"はITmediaのトップページで417回出現するページ全体の
 * レイアウト基盤classだと実HTMLで判明し、それだけで本文がほぼ全滅
 * したため使えない。"nav"を避けたのと同じ理由で、必ず個別の
 * ウィジェット名まで絞ってから追加すること。 */
/* Yahoo!トップページの冒頭を占める企業/広告系モジュールのid。
 * class名はデザインシステム由来のハッシュ値(例: "_1nJ39BFpWaPCIWutB-olO8")
 * で使い物にならず、id自体も"biz"/"csr"/"info"のような短い一般語なので、
 * 他サイトでの誤検知を避けるためclass/idの部分一致ではなくid完全一致
 * でのみ判定する。実際のYahoo!トップページで確認済み:
 * id="biz"(「ビジネスで活用するなら」PayPay加盟店登録等)、
 * id="csr"(「社会的な取り組み」ネット募金/LINEヤフー基金等)、
 * id="info"(「LINEヤフーのお知らせ」中途採用告知)。 */
static BOOL PWRHasExactNoiseId(xmlNode *node) {
    static const char *exactIds[] = { "biz", "csr", "info" };
    static const int exactIdCount = 3;
    xmlChar *idVal = xmlGetProp(node, (const xmlChar *)"id");
    if (!idVal) {
        return NO;
    }
    BOOL matched = NO;
    int i;
    for (i = 0; i < exactIdCount; i++) {
        if (xmlStrcasecmp(idVal, (const xmlChar *)exactIds[i]) == 0) {
            matched = YES;
            break;
        }
    }
    xmlFree(idVal);
    return matched;
}

static BOOL PWRHasNavigationLikeClass(xmlNode *node) {
    if (PWRHasExactNoiseId(node)) {
        return YES;
    }

    /* aria-hidden="true"は「支援技術には見せない=装飾/非本質的な要素」という
     * ページ制作者自身の申告なので、サイト固有のclass名より汎用的で安全な
     * 判定材料になる。Yahoo!ニュースのコメント欄読み込み中プレースホルダー
     * (中身が「＊」だけを大量に並べたテキストで、実際に読み込まれるまでの
     * スケルトン表示)がこの属性を持っていることを実記事HTMLで確認した。 */
    xmlChar *ariaHidden = xmlGetProp(node, (const xmlChar *)"aria-hidden");
    if (ariaHidden) {
        BOOL isHidden = xmlStrcasecmp(ariaHidden, (const xmlChar *)"true") == 0;
        xmlFree(ariaHidden);
        if (isHidden) {
            return YES;
        }
    }

    static const char *keywords[] = {
        "gnav", "navi", "globalnav", "global-nav", "breadcrumb", "pankuzu", "drawer", "hamburger",
        "related", "sns-share", "pagetop",
        "BrandText", "OwnedAd", "SuperBanner", "SideLink", "in-feed-Native",
        "ranking-link", "related-article", "relation-link", "recommend-media",
        "mailmagazine", "comment-input", "CommentWidget", "p-header",
        "accr", "endlink", "RcolFeatures",
        "colBoxFeedback", "colBoxMailmag", "colBoxRanking", "colBoxRecruit"
    };
    static const int keywordCount = 31;
    static const char *attrNames[] = {"class", "id"};
    static const int attrCount = 2;
    int a, k;

    for (a = 0; a < attrCount; a++) {
        xmlChar *val = xmlGetProp(node, (const xmlChar *)attrNames[a]);
        if (!val) {
            continue;
        }
        for (k = 0; k < keywordCount; k++) {
            if (strcasestr((const char *)val, keywords[k])) {
                xmlFree(val);
                return YES;
            }
        }
        xmlFree(val);
    }

    /* Yahoo! JAPAN独自のクリック計測属性(実サイトのHTMLで確認:
     * _cl_vmodule:header/gnavi/fnavi/snavi/toplink/tool/related/pagetop/
 * rel_link等)。rel_linkは記事本文の途中に挟まる「ココがポイント」欄
 * (本文とは別の過去記事/他社サイトへのカード型リンクが2〜3件)で、
 * 大事な段落の間に何行分も割り込んで読みにくいとの指摘があり追加した。
     * Yahoo!のclass名はビルドのたびに変わるハッシュ値(styled-components製)
     * で全く当てにならない一方、この属性の値は意味のある固定語で、かつ
     * 記事本文側では別の語彙(detail/accr/sf等)が使われることを確認済み
     * なので、"header"のようなclass/idでは避けている単体では汎用的すぎる
     * 語もここでは"vmodule:"付きで安全に使える。他サイトにはまず
     * 存在しない属性なので、ここでの判定が他サイトへ影響することもない。 */
    xmlChar *clParams = xmlGetProp(node, (const xmlChar *)"data-cl-params");
    if (clParams) {
        static const char *clKeywords[] = {
            "vmodule:header", "vmodule:gnavi", "vmodule:fnavi", "vmodule:snavi",
            "vmodule:toplink", "vmodule:tool", "vmodule:related", "vmodule:pagetop",
            "vmodule:search", "vmodule:message", "vmodule:rel_link"
        };
        static const int clKeywordCount = 11;
        for (k = 0; k < clKeywordCount; k++) {
            if (strcasestr((const char *)clParams, clKeywords[k])) {
                xmlFree(clParams);
                return YES;
            }
        }
        xmlFree(clParams);
    }

    return NO;
}

#pragma mark - 本文コンテナの検出(関連記事/広告と実際の記事本文を分離する)

/* 要素が「記事本文を包むコンテナ」らしいと分かる目印を持っているか判定する。
 * <article>/<main>/role="main"/itemprop="articleBody"はHTML5/schema.orgの
 * 仕様上の意味が明確なのでそのまま使う。class/id名による推測は行わない
 * ("entry-content"のような一見もっともらしい語をITmediaの実記事で試したところ、
 * 本文とは無関係な広告枠<div id="ArticleText">に誤ヒットした。この広告枠は
 * 名前とは裏腹に中身が空で、実際の本文はどの要素にも包まれずHTMLコメント
 * <!-- cmsBodyMainStart/End -->だけで区切られている構造だった。実サイトで
 * 確認できていない語をここに追加するのは危険なので避ける)。 */
static BOOL PWRIsMainContentCandidate(xmlNode *node) {
    if (xmlStrcasecmp(node->name, (const xmlChar *)"article") == 0 ||
        xmlStrcasecmp(node->name, (const xmlChar *)"main") == 0) {
        return YES;
    }

    xmlChar *role = xmlGetProp(node, (const xmlChar *)"role");
    if (role) {
        BOOL isMain = xmlStrcasecmp(role, (const xmlChar *)"main") == 0;
        xmlFree(role);
        if (isMain) {
            return YES;
        }
    }

    xmlChar *itemprop = xmlGetProp(node, (const xmlChar *)"itemprop");
    if (itemprop) {
        BOOL isArticleBody = strcasestr((const char *)itemprop, "articleBody") != NULL;
        xmlFree(itemprop);
        if (isArticleBody) {
            return YES;
        }
    }

    return NO;
}

typedef struct {
    xmlNode *bestNode;
    long bestScore;
} PWRMainContentScan;

static long PWRScanNodeForMainContent(xmlNode *node, PWRMainContentScan *scan);

static long PWRScanChildrenForMainContent(xmlNode *node, PWRMainContentScan *scan) {
    long total = 0;
    xmlNode *child;
    for (child = node->children; child; child = child->next) {
        total += PWRScanNodeForMainContent(child, scan);
    }
    return total;
}

/* ノード配下の「本文になりうるテキスト量」を数えつつ、その途中で
 * 本文コンテナ候補が見つかればスコア(配下のテキスト量)を記録する。
 * 本文抽出(PWRAppendNode)と同じくnav/広告/関連記事系のクラスは
 * ここでも素通りせず0点として除外するので、「関連記事」ウィジェットが
 * <article>タグで囲まれていてもスコアに乗らない。1回の走査で完結する
 * ため、候補ごとに歩き直すよりG3のような非力な機体でも軽い。 */
static long PWRScanNodeForMainContent(xmlNode *node, PWRMainContentScan *scan) {
    if (node->type == XML_TEXT_NODE || node->type == XML_CDATA_SECTION_NODE) {
        return node->content ? (long)strlen((const char *)node->content) : 0;
    }
    if (node->type != XML_ELEMENT_NODE) {
        return 0;
    }

    const xmlChar *name = node->name;
    if (xmlStrcasecmp(name, (const xmlChar *)"script") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"style") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"head") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"noscript") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"nav") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"footer") == 0) {
        return 0;
    }
    if (PWRHasNavigationLikeClass(node)) {
        return 0;
    }

    long subtotal = PWRScanChildrenForMainContent(node, scan);
    if (PWRIsMainContentCandidate(node) && subtotal > scan->bestScore) {
        scan->bestScore = subtotal;
        scan->bestNode = node;
    }
    return subtotal;
}

/* <article>等の本文コンテナのうち最もテキスト量が多いものを1つ選んで返す。
 * ポータルサイトのトップページのように本文コンテナが存在しない
 * (=各記事への見出しリンクの一覧そのものがページの主目的の)ページでは
 * 何も見つからないか閾値未満になるためNULLを返し、呼び出し側は従来通り
 * ページ全体を歩く(一覧の見出しリンクを拾う挙動を維持する)。
 * 閾値200(バイト)は「本文と呼べる分量」の最低ラインとして経験的に置いた
 * 値で、今後実サイトで調整する前提のもの。 */
static xmlNode *PWRFindMainContentNode(xmlNode *bodyNode) {
    PWRMainContentScan scan;
    scan.bestNode = NULL;
    scan.bestScore = 0;
    PWRScanChildrenForMainContent(bodyNode, &scan);
    if (scan.bestNode && scan.bestScore >= 200) {
        return scan.bestNode;
    }
    return NULL;
}

static xmlNode *PWRFindNodeByName(xmlNode *node, const char *name) {
    xmlNode *cur;
    for (cur = node; cur; cur = cur->next) {
        if (cur->type == XML_ELEMENT_NODE &&
            xmlStrcasecmp(cur->name, (const xmlChar *)name) == 0) {
            return cur;
        }
        if (cur->children) {
            xmlNode *found = PWRFindNodeByName(cur->children, name);
            if (found) {
                return found;
            }
        }
    }
    return NULL;
}

/* <meta http-equiv="refresh" content="0;URL=...">での自動転送先を探す。
 * DuckDuckGoの検索結果リンク等、HTTPリダイレクトではなくこの仕組みで
 * 転送する「クッションページ」が実サイトに多いことを実機で確認したため、
 * これが無いとクリックしても何も表示されない(空白のまま)問題があった。 */
static NSURL *PWRFindMetaRefreshURL(xmlNode *node, NSURL *baseURL) {
    xmlNode *cur;
    for (cur = node; cur; cur = cur->next) {
        if (cur->type == XML_ELEMENT_NODE && xmlStrcasecmp(cur->name, (const xmlChar *)"meta") == 0) {
            xmlChar *httpEquiv = xmlGetProp(cur, (const xmlChar *)"http-equiv");
            BOOL isRefresh = (httpEquiv && xmlStrcasecmp(httpEquiv, (const xmlChar *)"refresh") == 0);
            if (httpEquiv) {
                xmlFree(httpEquiv);
            }
            if (isRefresh) {
                xmlChar *content = xmlGetProp(cur, (const xmlChar *)"content");
                if (content) {
                    NSString *contentStr = PWRStringFromXmlChar(content);
                    xmlFree(content);
                    NSRange urlRange = [contentStr rangeOfString:@"url=" options:NSCaseInsensitiveSearch];
                    if (urlRange.location != NSNotFound) {
                        NSString *urlPart = [contentStr substringFromIndex:NSMaxRange(urlRange)];
                        urlPart = [urlPart stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                        if ([urlPart length] >= 2) {
                            unichar first = [urlPart characterAtIndex:0];
                            unichar last = [urlPart characterAtIndex:([urlPart length] - 1)];
                            if ((first == '"' && last == '"') || (first == '\'' && last == '\'')) {
                                urlPart = [urlPart substringWithRange:NSMakeRange(1, [urlPart length] - 2)];
                            }
                        }
                        NSURL *resolved = [[NSURL URLWithString:urlPart relativeToURL:baseURL] absoluteURL];
                        if (resolved) {
                            return resolved;
                        }
                    }
                }
            }
        }
        if (cur->children) {
            NSURL *found = PWRFindMetaRefreshURL(cur->children, baseURL);
            if (found) {
                return found;
            }
        }
    }
    return NULL;
}

/* 見出し内に最初に見つかった<a href>のリンク先を探す(見出し=リンクの判定用)。
 * ポータルサイトのように見出しが実質「別記事へのリンク」であるケースに対応する。 */
static NSURL *PWRFindHrefInSubtree(xmlNode *node, NSURL *baseURL) {
    xmlNode *cur;
    for (cur = node; cur; cur = cur->next) {
        if (cur->type == XML_ELEMENT_NODE) {
            if (xmlStrcasecmp(cur->name, (const xmlChar *)"a") == 0) {
                xmlChar *href = xmlGetProp(cur, (const xmlChar *)"href");
                if (href) {
                    NSString *hrefStr = PWRStringFromXmlChar(href);
                    xmlFree(href);
                    NSURL *resolved = [[NSURL URLWithString:hrefStr relativeToURL:baseURL] absoluteURL];
                    if (resolved) {
                        return resolved;
                    }
                }
            }
            if (cur->children) {
                NSURL *found = PWRFindHrefInSubtree(cur->children, baseURL);
                if (found) {
                    return found;
                }
            }
        }
    }
    return NULL;
}

/* 見出しの外側(祖先)に<a href>が無いか探す。
 * <a href="..."><h3>見出し</h3></a> のように、見出しの方がリンクに
 * 包まれているカード型マークアップ(ニュース一覧などで多い)に対応する。 */
static NSURL *PWRFindHrefInAncestors(xmlNode *node, NSURL *baseURL) {
    xmlNode *cur = node->parent;
    while (cur && cur->type == XML_ELEMENT_NODE) {
        if (xmlStrcasecmp(cur->name, (const xmlChar *)"a") == 0) {
            xmlChar *href = xmlGetProp(cur, (const xmlChar *)"href");
            if (href) {
                NSString *hrefStr = PWRStringFromXmlChar(href);
                xmlFree(href);
                NSURL *resolved = [[NSURL URLWithString:hrefStr relativeToURL:baseURL] absoluteURL];
                if (resolved) {
                    return resolved;
                }
            }
        }
        cur = cur->parent;
    }
    return NULL;
}

static void PWRAppendNode(xmlNode *node, PWRWalkContext *ctx);

static void PWRAppendChildren(xmlNode *node, PWRWalkContext *ctx) {
    xmlNode *child;
    for (child = node->children; child; child = child->next) {
        PWRAppendNode(child, ctx);
    }
}

/* 画像のURL文字列を絶対URLにする。実際に取得できるhttp/https以外
 * (data:の仮画像等)はnilを返す。 */
static NSURL *PWRResolveImageURL(NSString *string, NSURL *baseURL) {
    string = [string stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([string length] == 0) {
        return nil;
    }
    NSURL *resolved = [[NSURL URLWithString:string relativeToURL:baseURL] absoluteURL];
    if (!resolved) {
        /* 日本語や空白がそのまま書かれているURL */
        NSString *escaped = [string stringByAddingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
        if (escaped) {
            resolved = [[NSURL URLWithString:escaped relativeToURL:baseURL] absoluteURL];
        }
    }
    NSString *scheme = [[resolved scheme] lowercaseString];
    if ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) {
        return resolved;
    }
    return nil;
}

/* 属性値を前後の空白を除いた文字列で返す。属性が無ければ空文字列 */
static NSString *PWRAttributeString(xmlNode *node, const char *name) {
    xmlChar *attr = xmlGetProp(node, (const xmlChar *)name);
    if (!attr) {
        return @"";
    }
    NSString *value = PWRCollapseWhitespace(PWRStringFromXmlChar(attr));
    xmlFree(attr);
    return [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

/* 見る内容の無い画像(余白用の透明画像・計測用の1x1・説明の無い小さなアイコン)か。
 * 「画像Nを表示」と出てもクリックする意味が無いため、一覧から外す。
 * 大きさが書かれていない画像は、内容がある可能性を優先して残す。 */
static BOOL PWRIsDecorativeImage(xmlNode *node) {
    int width = [PWRAttributeString(node, "width") intValue];
    int height = [PWRAttributeString(node, "height") intValue];

    if ((width > 0 && width <= 2) || (height > 0 && height <= 2)) {
        return YES;
    }
    if (width > 0 && width <= 32 && height > 0 && height <= 32 &&
        [PWRAttributeString(node, "alt") length] == 0) {
        return YES;
    }

    /* 遅延読み込みで本物のURLが別にある場合は、srcが透明画像でも残す */
    if ([PWRAttributeString(node, "data-src") length] == 0) {
        NSString *file = [[[[PWRAttributeString(node, "src") componentsSeparatedByString:@"?"]
            objectAtIndex:0] lastPathComponent] lowercaseString];
        if ([file isEqualToString:@"clear.gif"] || [file isEqualToString:@"spacer.gif"] ||
            [file isEqualToString:@"blank.gif"] || [file isEqualToString:@"transparent.gif"] ||
            [file isEqualToString:@"1x1.gif"]) {
            return YES;
        }
    }
    return NO;
}

/* 子要素を持たない枠のdata-srcが画像ファイルを指していれば、そのURLを返す */
static NSURL *PWRImageURLForEmptyFrame(xmlNode *node, NSURL *baseURL) {
    xmlNode *child;
    for (child = node->children; child; child = child->next) {
        if (child->type == XML_ELEMENT_NODE) {
            return nil;
        }
    }
    NSURL *resolved = PWRResolveImageURL(PWRAttributeString(node, "data-src"), baseURL);
    NSString *extension = [[[resolved path] pathExtension] lowercaseString];
    if ([extension isEqualToString:@"jpg"] || [extension isEqualToString:@"jpeg"] ||
        [extension isEqualToString:@"png"] || [extension isEqualToString:@"gif"] ||
        [extension isEqualToString:@"webp"]) {
        return resolved;
    }
    return nil;
}

/* 本文に「[ 画像N を表示 ]」のリンクを追加する */
static void PWRAppendImageLink(NSURL *url, NSString *alt, PWRWalkContext *ctx) {
    [ctx->imageURLs addObject:url];
    unsigned long index = [ctx->imageURLs count];

    /* Tiger(2005年)にはApple Color Emojiフォントが存在しないため、
     * 仕様書にある絵文字プレースホルダーは使わずASCII安全な表記にする。
     * alt属性があればラベルに含める。天気図・避難所情報等の画像はaltが
     * 付いていることが多く、番号だけより目的の画像を見分けやすくなる。 */
    NSString *placeholder;
    if ([alt length] > 30) {
        alt = [[alt substringToIndex:30] stringByAppendingString:PWRJPStr("…")];
    }
    if ([alt length] > 0) {
        placeholder = [NSString stringWithFormat:PWRL(@"showImageWithAlt"), index, alt];
    } else {
        placeholder = [NSString stringWithFormat:PWRL(@"showImage"), index];
    }

    PWRLinkTarget *target = [[PWRLinkTarget alloc] initWithURL:url kind:PWRLinkKindImage];
    NSMutableDictionary *attrs = [NSMutableDictionary dictionary];
    [attrs setObject:target forKey:NSLinkAttributeName];
    [attrs setObject:[NSColor blueColor] forKey:NSForegroundColorAttributeName];
    NSAttributedString *link = [[NSAttributedString alloc] initWithString:placeholder attributes:attrs];
    [ctx->body appendAttributedString:link];
    [link release];
    [target release];
}

/* <img>から本物の画像URLを選ぶ。
 * 遅延読み込みのサイト(MacRumors/FNN等)では、srcは透明な1x1画像や
 * data:の仮画像で、本物のURLはJavaScriptが後から差し込むdata-src等に
 * 書かれている。そのためsrcより先にそちらを見る。 */
static NSURL *PWRImageURLForNode(xmlNodePtr node, NSURL *baseURL) {
    static const char *names[] = {
        "data-src", "data-original", "data-lazy-src", "data-lazy", "src", "data-srcset", "srcset"
    };
    unsigned int i;

    /* JavaScriptが動かない環境では隠す前提の仮画像(BBC等)。直後に本物がある */
    xmlChar *classAttr = xmlGetProp(node, (const xmlChar *)"class");
    if (classAttr) {
        BOOL isPlaceholder = (xmlStrstr(classAttr, (const xmlChar *)"hide-when-no-script") != NULL);
        xmlFree(classAttr);
        if (isPlaceholder) {
            return nil;
        }
    }

    for (i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
        xmlChar *attr = xmlGetProp(node, (const xmlChar *)names[i]);
        if (!attr) {
            continue;
        }
        NSString *value = PWRStringFromXmlChar(attr);
        xmlFree(attr);
        if (strstr(names[i], "srcset")) {
            /* "URL 400w, URL 800w, ..." の先頭のURLだけを使う */
            value = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            NSRange space = [value rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (space.location != NSNotFound) {
                value = [value substringToIndex:space.location];
            }
        }
        NSURL *resolved = PWRResolveImageURL(value, baseURL);
        if (resolved) {
            return resolved;
        }
    }
    return nil;
}

static void PWRAppendNode(xmlNode *node, PWRWalkContext *ctx) {
    if (node->type == XML_TEXT_NODE || node->type == XML_CDATA_SECTION_NODE) {
        NSString *collapsed = PWRCollapseWhitespace(PWRStringFromXmlChar(node->content));
        if ([collapsed isEqualToString:@" "]) {
            /* 空白のみのテキストノード。改行の直後(=タグ間インデント由来)なら
             * 単語区切りとしての意味を持たないので無視する */
            unsigned int len = [ctx->body length];
            if (len == 0 || [[ctx->body string] characterAtIndex:(len - 1)] == '\n') {
                return;
            }
        }
        PWRAppendPlain(collapsed, ctx);
        return;
    }
    if (node->type != XML_ELEMENT_NODE) {
        return;
    }

    const xmlChar *name = node->name;

    /* 中身ごと無視するタグ。
     * <header>は記事タイトルを内包しているサイトもあるため対象外にしている。
     * (ナビゲーションが多いポータルサイト等ではまだノイズが残りうる)
     * svg/video/audio/object/embed/canvas/mapはテキストを持たず、特に
     * アイコンスプライト用のsvgは内部に数百のpath/g要素を抱えることが
     * あるため、丸ごと読み飛ばして無駄な走査を避ける。 */
    if (xmlStrcasecmp(name, (const xmlChar *)"script") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"style") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"head") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"noscript") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"iframe") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"nav") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"footer") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"svg") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"video") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"audio") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"object") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"embed") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"canvas") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"map") == 0) {
        return;
    }
    if (PWRHasNavigationLikeClass(node)) {
        return;
    }

    if (xmlStrcasecmp(name, (const xmlChar *)"br") == 0) {
        PWRAppendPlain(@"\n", ctx);
        return;
    }

    if (xmlStrcasecmp(name, (const xmlChar *)"img") == 0) {
        if (!PWRIsDecorativeImage(node)) {
            NSURL *resolved = PWRImageURLForNode(node, ctx->baseURL);
            if (resolved) {
                PWRAppendImageLink(resolved, PWRAttributeString(node, "alt"), ctx);
            }
        }
        return;
    }

    /* 画像をJavaScriptが後から差し込む空の枠(ITmediaの画像拡大ページ等)。
     * <img>が無く、枠のdata-srcに画像のURL、data-altに説明が書かれている */
    if (xmlStrcasecmp(name, (const xmlChar *)"div") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"span") == 0 ||
        xmlStrcasecmp(name, (const xmlChar *)"figure") == 0) {
        NSURL *resolved = PWRImageURLForEmptyFrame(node, ctx->baseURL);
        if (resolved) {
            PWRAppendImageLink(resolved, PWRAttributeString(node, "data-alt"), ctx);
            return;
        }
    }

    if (xmlStrcasecmp(name, (const xmlChar *)"a") == 0) {
        xmlChar *hrefAttr = xmlGetProp(node, (const xmlChar *)"href");
        NSURL *resolved = nil;
        if (hrefAttr) {
            NSString *hrefStr = PWRStringFromXmlChar(hrefAttr);
            xmlFree(hrefAttr);
            resolved = [[NSURL URLWithString:hrefStr relativeToURL:ctx->baseURL] absoluteURL];
        }

        unsigned int before = [ctx->body length];
        PWRAppendChildren(node, ctx);
        unsigned int after = [ctx->body length];

        /* リンク先が取れた場合だけ、実際に流し込まれたテキスト範囲に
         * クリック可能なページ遷移リンクとしての属性を後付けする。
         * (関連ニュース/アクセスランキング等、見出しタグを使わない
         * 一覧リンクを辿れるようにするための対応) */
        if (resolved && after > before) {
            PWRLinkTarget *target = [[PWRLinkTarget alloc] initWithURL:resolved kind:PWRLinkKindPage];
            /* リンクの中に画像がある場合、画像の「表示」リンクまで上書きすると
             * 画像をクリックしても表示されず記事へ移動してしまう。既にリンクが
             * 付いている部分は残し、それ以外の文字だけをページへのリンクにする */
            unsigned int location = before;
            while (location < after) {
                NSRange range;
                id existing = [ctx->body attribute:NSLinkAttributeName atIndex:location
                             longestEffectiveRange:&range inRange:NSMakeRange(location, after - location)];
                if (!existing) {
                    [ctx->body addAttribute:NSLinkAttributeName value:target range:range];
                    [ctx->body addAttribute:NSForegroundColorAttributeName value:[NSColor blueColor] range:range];
                }
                location = NSMaxRange(range);
            }
            [target release];
        }
        return;
    }

    {
        int headingLevel = 0;
        if (xmlStrcasecmp(name, (const xmlChar *)"h1") == 0) {
            headingLevel = 1;
        } else if (xmlStrcasecmp(name, (const xmlChar *)"h2") == 0) {
            headingLevel = 2;
        } else if (xmlStrcasecmp(name, (const xmlChar *)"h3") == 0) {
            headingLevel = 3;
        }

        if (headingLevel > 0) {
            PWREnsureSeparation(ctx);
            unsigned int before = [ctx->body length];

            PWRAppendChildren(node, ctx);

            unsigned int after = [ctx->body length];
            if (after > before) {
                [ctx->body addAttribute:NSFontAttributeName
                                   value:[NSFont boldSystemFontOfSize:13.0]
                                   range:NSMakeRange(before, after - before)];
            }

            NSString *titleText = [[ctx->body string] substringWithRange:NSMakeRange(before, after - before)];
            /* サイトによっては見出しタグの中に本文の抜粋(<p>等)がネストして
             * いることがあり、そのままだと見出しリストに長大な文章が
             * 表示されてしまう。見出しは本来1行のはずなので、最初の
             * 改行で打ち切って左ペインの表示用テキストとする */
            NSRange firstNewline = [titleText rangeOfString:@"\n"];
            if (firstNewline.location != NSNotFound) {
                titleText = [titleText substringToIndex:firstNewline.location];
                titleText = [titleText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            }
            NSURL *headingLinkURL = PWRFindHrefInSubtree(node->children, ctx->baseURL);
            if (!headingLinkURL) {
                headingLinkURL = PWRFindHrefInAncestors(node, ctx->baseURL);
            }
            PWRHeading *heading = [[PWRHeading alloc] initWithTitle:titleText
                                                                level:headingLevel
                                                         bodyLocation:before
                                                              linkURL:headingLinkURL];
            [ctx->headings addObject:heading];
            [heading release];

            PWRAppendPlain(@"\n\n", ctx);
            return;
        }
    }

    {
        /* リスト項目は段落と違い前後に空白行を入れず、行頭に「・」を付けて
         * 詰めて並べる(ランキング/関連記事一覧が間延びして見えるのを防ぐ) */
        BOOL isListItem = xmlStrcasecmp(name, (const xmlChar *)"li") == 0;
        BOOL isBlock = isListItem ||
                       xmlStrcasecmp(name, (const xmlChar *)"p") == 0 ||
                       xmlStrcasecmp(name, (const xmlChar *)"blockquote") == 0 ||
                       xmlStrcasecmp(name, (const xmlChar *)"h4") == 0 ||
                       xmlStrcasecmp(name, (const xmlChar *)"h5") == 0 ||
                       xmlStrcasecmp(name, (const xmlChar *)"h6") == 0;

        /* div/article/section/ul/a/span/strongなどはここに落ちてきて、
         * 透過的なコンテナとして子要素をそのまま辿るだけになる */
        unsigned int before = [ctx->body length];
        PWRAppendChildren(node, ctx);
        unsigned int after = [ctx->body length];

        /* 中身がナビ/広告判定で丸ごと除去され実質空になった場合、「・」や
         * 段落の区切りだけが残ってしまう(例: Yahoo!のヘッダーメニューの
         * ようにテキストにだけ計測用属性が付いているケース)。実際に
         * 何か追加された時だけ、前後の区切りを後から挿入する。 */
        if (after == before) {
            return;
        }

        if (isListItem) {
            NSAttributedString *bullet = [[NSAttributedString alloc] initWithString:PWRJPStr("・ ")];
            [ctx->body insertAttributedString:bullet atIndex:before];
            [bullet release];
            PWRAppendPlain(@"\n", ctx);
        } else if (isBlock) {
            PWRInsertSeparationAt(ctx, before);
            PWRAppendPlain(@"\n\n", ctx);
        }
    }
}

#pragma mark - HTMLParserEngine

@implementation HTMLParserEngine

+ (PWRParsedPage *)parsePageFromData:(NSData *)htmlData baseURL:(NSURL *)baseURL {
    if ([htmlData length] == 0) {
        return nil;
    }

    NSData *cleanedData = PWRStripRawTextBlocks(htmlData);
    NSString *charset = PWRDetectCharset(htmlData);
    const char *encodingCString = charset ? [charset UTF8String] : NULL;

    const char *urlCString = baseURL ? [[baseURL absoluteString] UTF8String] : NULL;
    /* このlibxml2(2.6.16, Tiger標準)にはHTML_PARSE_RECOVERが存在しない。
     * HTMLパーサーはデフォルトで壊れたHTMLを寛容に読むため無くても問題ない */
    htmlDocPtr doc = htmlReadMemory([cleanedData bytes], [cleanedData length], urlCString, encodingCString,
                                     HTML_PARSE_NOERROR | HTML_PARSE_NOWARNING | HTML_PARSE_NONET);
    if (!doc) {
        return nil;
    }

    xmlNode *root = xmlDocGetRootElement(doc);
    xmlNode *bodyNode = root ? PWRFindNodeByName(root, "body") : NULL;

    PWRWalkContext ctx;
    ctx.headings = [NSMutableArray array];
    ctx.body = [[NSMutableAttributedString alloc] init];
    ctx.imageURLs = [NSMutableArray array];
    ctx.baseURL = baseURL;

    xmlNode *walkRoot = bodyNode ? bodyNode : root;
    if (walkRoot) {
        /* <article>等の本文コンテナが見つかった場合はその中だけを歩き、
         * 関連記事/広告/コメント欄といった記事本文の外側にあるノイズを
         * まるごと除外する。見つからなければ従来通りページ全体を歩く
         * (ポータルサイトのトップページ等、一覧そのものが目的のページ)。 */
        xmlNode *mainContent = PWRFindMainContentNode(walkRoot);
        PWRAppendChildren(mainContent ? mainContent : walkRoot, &ctx);
    }

    /* ウィンドウタイトル表示用に<title>タグの中身も拾っておく */
    NSString *pageTitle = nil;
    xmlNode *titleNode = root ? PWRFindNodeByName(root, "title") : NULL;
    if (titleNode) {
        xmlChar *content = xmlNodeGetContent(titleNode);
        if (content) {
            pageTitle = PWRCollapseWhitespace(PWRStringFromXmlChar(content));
            xmlFree(content);
        }
    }

    NSURL *metaRefreshURL = root ? PWRFindMetaRefreshURL(root, baseURL) : nil;

    xmlFreeDoc(doc);

    PWRParsedPage *page = [[[PWRParsedPage alloc] initWithHeadings:ctx.headings
                                                            bodyText:ctx.body
                                                           imageURLs:ctx.imageURLs
                                                           pageTitle:pageTitle
                                                      metaRefreshURL:metaRefreshURL] autorelease];
    [ctx.body release];
    return page;
}

@end
