#import "CoreBridge.h"
#include <stdlib.h>
#include <string.h>
#include "libretro.h"

#define RING_SIZE (1 << 16)
#define RING_MASK (RING_SIZE - 1)

static int16_t sRing[RING_SIZE];
static volatile int sHead = 0;
static volatile int sTail = 0;
static uint16_t sPad = 0;
static uint32_t *sRGBA = NULL;
static int sW = 384;
static int sH = 224;
static int sFmt = RETRO_PIXEL_FORMAT_0RGB1555;
static char sSysDir[1024] = {0};
static char sSaveDir[1024] = {0};
static bool sInited = false;
static bool sLoaded = false;
static double sSampleRate = 44100.0;

static inline uint32_t pack(uint32_t r, uint32_t g, uint32_t b) {
    return 0xFF000000u | ((b & 0xFF) << 16) | ((g & 0xFF) << 8) | (r & 0xFF);
}

static void vid_cb(const void *data, unsigned width, unsigned height, size_t pitch) {
    if (!data || width == 0 || height == 0) return;
    if (!sRGBA || (int)width != sW || (int)height != sH) {
        sW = (int)width;
        sH = (int)height;
        free(sRGBA);
        sRGBA = (uint32_t *)calloc((size_t)sW * (size_t)sH, 4);
        if (!sRGBA) return;
    }
    const uint8_t *src = (const uint8_t *)data;
    for (unsigned y = 0; y < height; y++) {
        const uint8_t *row = src + (size_t)y * pitch;
        uint32_t *dst = sRGBA + (size_t)y * (size_t)sW;
        if (sFmt == RETRO_PIXEL_FORMAT_XRGB8888) {
            const uint32_t *s = (const uint32_t *)row;
            for (unsigned x = 0; x < width; x++) {
                uint32_t v = s[x];
                dst[x] = pack((v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF);
            }
        } else if (sFmt == RETRO_PIXEL_FORMAT_RGB565) {
            const uint16_t *s = (const uint16_t *)row;
            for (unsigned x = 0; x < width; x++) {
                uint32_t v = s[x];
                uint32_t r5 = (v >> 11) & 0x1F, g6 = (v >> 5) & 0x3F, b5 = v & 0x1F;
                dst[x] = pack((r5 << 3) | (r5 >> 2), (g6 << 2) | (g6 >> 4), (b5 << 3) | (b5 >> 2));
            }
        } else {
            const uint16_t *s = (const uint16_t *)row;
            for (unsigned x = 0; x < width; x++) {
                uint32_t v = s[x];
                uint32_t r5 = (v >> 10) & 0x1F, g5 = (v >> 5) & 0x1F, b5 = v & 0x1F;
                dst[x] = pack((r5 << 3) | (r5 >> 2), (g5 << 3) | (g5 >> 2), (b5 << 3) | (b5 >> 2));
            }
        }
    }
}

static void aud_sample(int16_t left, int16_t right) {
    int h = sHead;
    int nh = (h + 1) & RING_MASK;
    if (nh == sTail) return;
    sRing[h] = left;
    sHead = (h + 1) & RING_MASK;
    nh = (sHead + 1) & RING_MASK;
    if (nh == sTail) return;
    sRing[sHead] = right;
    sHead = nh;
}

static size_t aud_batch(const int16_t *data, size_t frames) {
    size_t n = frames * 2;
    for (size_t i = 0; i < n; i++) {
        int h = sHead;
        int nh = (h + 1) & RING_MASK;
        if (nh == sTail) break;
        sRing[h] = data[i];
        sHead = nh;
    }
    return frames;
}

static void in_poll(void) {}

static int16_t in_state(unsigned port, unsigned device, unsigned index, unsigned id) {
    (void)index;
    if (port != 0 || device != RETRO_DEVICE_JOYPAD) return 0;
    if (id == RETRO_DEVICE_ID_JOYPAD_MASK) return (int16_t)sPad;
    if (id > 15) return 0;
    return (sPad >> id) & 1;
}

static bool env_cb(unsigned cmd, void *data) {
    switch (cmd) {
        case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT:
            if (data) sFmt = *(const enum retro_pixel_format *)data;
            return true;
        case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY:
            *(const char **)data = sSysDir;
            return true;
        case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY:
            *(const char **)data = sSaveDir;
            return true;
        case RETRO_ENVIRONMENT_GET_CAN_DUPE:
            *(bool *)data = true;
            return true;
        case RETRO_ENVIRONMENT_SET_VARIABLES:
        case RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS:
        case RETRO_ENVIRONMENT_SET_CONTROLLER_INFO:
        case RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL:
            return true;
        case RETRO_ENVIRONMENT_GET_VARIABLE:
            if (data) ((struct retro_variable *)data)->value = NULL;
            return false;
        case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE:
            *(bool *)data = false;
            return true;
        case RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME:
            *(bool *)data = false;
            return true;
        case RETRO_ENVIRONMENT_GET_LANGUAGE:
            *(unsigned *)data = RETRO_LANGUAGE_CHINESE_SIMPLIFIED;
            return true;
        default:
            return false;
    }
}

@implementation CoreBridge

+ (instancetype)shared {
    static CoreBridge *obj = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ obj = [[CoreBridge alloc] init]; });
    return obj;
}

- (BOOL)startWithRomPath:(NSString *)romPath systemDir:(NSString *)sysDir saveDir:(NSString *)saveDir {
    if (sLoaded) return YES;
    strlcpy(sSysDir, sysDir.UTF8String ?: "/tmp", sizeof(sSysDir));
    strlcpy(sSaveDir, saveDir.UTF8String ?: "/tmp", sizeof(sSaveDir));

    retro_set_environment(env_cb);
    retro_set_video_refresh(vid_cb);
    retro_set_audio_sample(aud_sample);
    retro_set_audio_sample_batch(aud_batch);
    retro_set_input_poll(in_poll);
    retro_set_input_state(in_state);

    if (!sInited) {
        retro_init();
        sInited = true;
    }

    struct retro_game_info info;
    memset(&info, 0, sizeof(info));
    info.path = romPath.UTF8String;
    info.data = NULL;
    info.size = 0;
    info.meta = NULL;

    if (!retro_load_game(&info)) {
        NSLog(@"[SF2CE] retro_load_game failed for %@", romPath);
        return NO;
    }

    struct retro_system_av_info av;
    memset(&av, 0, sizeof(av));
    retro_get_system_av_info(&av);
    if (av.timing.sample_rate > 8000) sSampleRate = av.timing.sample_rate;

    retro_set_controller_port_device(0, RETRO_DEVICE_JOYPAD);
    sLoaded = true;
    NSLog(@"[SF2CE] core loaded, %.2f fps, %.0f Hz", av.timing.fps, sSampleRate);
    return YES;
}

- (void)runFrame {
    if (!sLoaded) return;
    retro_run();
}

- (NSUInteger)readAudio:(int16_t *)buf maxFrames:(NSUInteger)frames {
    NSUInteger got = 0;
    while (got < frames) {
        int t = sTail;
        if (((t + 1) & RING_MASK) == sHead) break;
        buf[got * 2 + 0] = sRing[t];
        buf[got * 2 + 1] = sRing[(t + 1) & RING_MASK];
        sTail = (t + 2) & RING_MASK;
        got++;
    }
    return got;
}

- (void)setPad:(uint16_t)bits { sPad = bits; }
- (int)videoWidth { return sW; }
- (int)videoHeight { return sH; }
- (double)sampleRate { return sSampleRate; }
- (const uint32_t *)rgba { return sRGBA; }

@end
