#import "PWRWebPImage.h"
#include <string.h>
#include "webp/decode.h"
#include "webp/demux.h"

/* 表示用に展開する長辺の上限。画像ペインより十分大きく、かつメモリの
 * 少ない機種(G3等)でも巨大な写真を無理なく開ける大きさにする。 */
#define PWR_WEBP_MAX_SIDE 1600

/* アニメーションは縮小しながら展開できないため、これより大きいものは諦める */
#define PWR_WEBP_MAX_ANIMATION_PIXELS (2048 * 2048)

BOOL PWRDataIsWebP(NSData *data) {
    const char *bytes = (const char *)[data bytes];
    return [data length] >= 12 && memcmp(bytes, "RIFF", 4) == 0 && memcmp(bytes + 8, "WEBP", 4) == 0;
}

/* 展開先のビットマップを作る。透明部分がある場合はRGBA(乗算済み)、無ければRGB */
static NSBitmapImageRep *PWRCreateBitmap(int width, int height, BOOL hasAlpha) {
    return [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                    pixelsWide:width
                                                    pixelsHigh:height
                                                 bitsPerSample:8
                                               samplesPerPixel:(hasAlpha ? 4 : 3)
                                                      hasAlpha:hasAlpha
                                                      isPlanar:NO
                                                colorSpaceName:NSDeviceRGBColorSpace
                                                   bytesPerRow:0
                                                  bitsPerPixel:0];
}

/* 通常の(動かない)WebPを、必要なら縮小しながら展開する */
static NSBitmapImageRep *PWRDecodeStill(NSData *data, WebPBitstreamFeatures *features) {
    int width = features->width;
    int height = features->height;
    int longSide = (width > height) ? width : height;
    WebPDecoderConfig config;

    if (!WebPInitDecoderConfig(&config)) {
        return nil;
    }
    if (longSide > PWR_WEBP_MAX_SIDE) {
        width = (int)((double)width * PWR_WEBP_MAX_SIDE / longSide + 0.5);
        height = (int)((double)height * PWR_WEBP_MAX_SIDE / longSide + 0.5);
        if (width < 1) width = 1;
        if (height < 1) height = 1;
        config.options.use_scaling = 1;
        config.options.scaled_width = width;
        config.options.scaled_height = height;
    }

    NSBitmapImageRep *bitmap = PWRCreateBitmap(width, height, features->has_alpha != 0);
    if (!bitmap) {
        return nil;
    }
    config.output.colorspace = features->has_alpha ? MODE_rgbA : MODE_RGB;
    config.output.is_external_memory = 1;
    config.output.u.RGBA.rgba = [bitmap bitmapData];
    config.output.u.RGBA.stride = [bitmap bytesPerRow];
    config.output.u.RGBA.size = (size_t)[bitmap bytesPerRow] * height;

    VP8StatusCode status = WebPDecode([data bytes], [data length], &config);
    WebPFreeDecBuffer(&config.output);
    if (status != VP8_STATUS_OK) {
        [bitmap release];
        return nil;
    }
    return bitmap;
}

/* アニメーションWebPの最初の1コマを展開する */
static NSBitmapImageRep *PWRDecodeFirstFrame(NSData *data) {
    NSBitmapImageRep *bitmap = nil;
    WebPData webpData;
    WebPAnimDecoderOptions options;
    WebPAnimInfo info;
    uint8_t *pixels = NULL;
    int timestamp = 0;

    webpData.bytes = [data bytes];
    webpData.size = [data length];
    if (!WebPAnimDecoderOptionsInit(&options)) {
        return nil;
    }
    options.color_mode = MODE_rgbA;
    options.use_threads = 0;

    WebPAnimDecoder *decoder = WebPAnimDecoderNew(&webpData, &options);
    if (!decoder) {
        return nil;
    }
    if (WebPAnimDecoderGetInfo(decoder, &info) &&
        WebPAnimDecoderGetNext(decoder, &pixels, &timestamp)) {
        bitmap = PWRCreateBitmap(info.canvas_width, info.canvas_height, YES);
        if (bitmap) {
            unsigned char *destination = [bitmap bitmapData];
            int rowBytes = [bitmap bytesPerRow];
            unsigned int y;
            for (y = 0; y < info.canvas_height; y++) {
                memcpy(destination + y * rowBytes, pixels + y * info.canvas_width * 4, info.canvas_width * 4);
            }
        }
    }
    WebPAnimDecoderDelete(decoder);
    return bitmap;
}

NSImage *PWRImageFromWebPData(NSData *data) {
    WebPBitstreamFeatures features;
    NSBitmapImageRep *bitmap;

    if (WebPGetFeatures([data bytes], [data length], &features) != VP8_STATUS_OK ||
        features.width <= 0 || features.height <= 0) {
        return nil;
    }
    if (features.has_animation) {
        if ((double)features.width * features.height > PWR_WEBP_MAX_ANIMATION_PIXELS) {
            return nil;
        }
        bitmap = PWRDecodeFirstFrame(data);
    } else {
        bitmap = PWRDecodeStill(data, &features);
    }
    if (!bitmap) {
        return nil;
    }

    NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize([bitmap pixelsWide], [bitmap pixelsHigh])];
    [image addRepresentation:bitmap];
    [bitmap release];
    return [image autorelease];
}
