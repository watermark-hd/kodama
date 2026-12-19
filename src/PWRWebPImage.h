#import <Cocoa/Cocoa.h>

/* データの先頭がWebP画像かどうか */
BOOL PWRDataIsWebP(NSData *data);

/* WebPデータを展開してNSImageにする。TigerのNSImageはWebPを読めないため、
 * 同梱のlibwebpを使う。アニメーションは最初の1コマだけを返す。
 * 壊れている・大きすぎる等で展開できない場合はnil。 */
NSImage *PWRImageFromWebPData(NSData *data);
