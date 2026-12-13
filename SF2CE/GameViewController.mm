#import "GameViewController.h"
#import <Metal/Metal.h>
#import <MetalKit/MetalKit.h>
#import <AudioToolbox/AudioToolbox.h>
#import <QuartzCore/QuartzCore.h>
#include <string.h>
#import "CoreBridge.h"

enum { JB = 0, JY = 1, JSEL = 2, JST = 3, JUP = 4, JDN = 5, JLT = 6, JRT = 7, JA = 8, JX = 9, JL = 10, JR = 11 };
static inline uint16_t BB(int i) { return (uint16_t)(1u << i); }

#define B_LP BB(JB)
#define B_MP BB(JY)
#define B_HP BB(JX)
#define B_LK BB(JA)
#define B_MK BB(JL)
#define B_HK BB(JR)
#define B_UP BB(JUP)
#define B_DN BB(JDN)
#define B_LT BB(JLT)
#define B_RT BB(JRT)
#define B_ST BB(JST)
#define B_CO BB(JSEL)

static const char *kShader =
    "#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "struct VOut { float4 pos [[position]]; float2 uv; };\n"
    "vertex VOut v_main(uint vid [[vertex_id]]) {\n"
    "  float2 p[4] = { float2(-1.0,-1.0), float2(1.0,-1.0), float2(-1.0,1.0), float2(1.0,1.0) };\n"
    "  float2 t[4] = { float2(0.0,1.0), float2(1.0,1.0), float2(0.0,0.0), float2(1.0,0.0) };\n"
    "  VOut o; o.pos = float4(p[vid], 0.0, 1.0); o.uv = t[vid]; return o;\n"
    "}\n"
    "fragment float4 f_main(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {\n"
    "  constexpr sampler s(filter::nearest, address::clamp_to_edge);\n"
    "  return tex.sample(s, in.uv);\n"
    "}\n";

static void AQCallback(void *ud, AudioQueueRef q, AudioQueueBufferRef buf) {
    int16_t *out = (int16_t *)buf->mAudioData;
    NSUInteger cap = buf->mAudioDataBytesCapacity / 4;
    NSUInteger got = [[CoreBridge shared] readAudio:out maxFrames:cap];
    if (got < cap) memset(out + got * 2, 0, (cap - got) * 4);
    buf->mAudioDataByteSize = (UInt32)(cap * 4);
    AudioQueueEnqueueBuffer(q, buf, 0, NULL);
}

@interface GButton : UIButton
@property (nonatomic, copy) void (^onDown)(void);
@property (nonatomic, copy) void (^onUp)(void);
@property (nonatomic, assign) BOOL down;
@end

@implementation GButton
- (void)setDown:(BOOL)down {
    _down = down;
    self.alpha = down ? 1.0 : 0.5;
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    self.down = YES;
    if (self.onDown) self.onDown();
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self finish]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self finish]; }
- (void)finish {
    if (self.down) {
        self.down = NO;
        if (self.onUp) self.onUp();
    }
}
@end

@interface GameViewController () <MTKViewDelegate>
@property (nonatomic, strong) MTKView *view3d;
@end

@implementation GameViewController {
    id<MTLDevice> _device;
    id<MTLCommandQueue> _queue;
    id<MTLRenderPipelineState> _pipe;
    id<MTLTexture> _tex;
    uint16_t _pad;
    BOOL _ready;
    int _ovFrames;
    uint16_t _ovDir;
    uint16_t _ovBtn;
    AudioQueueRef _aq;
    AudioQueueBufferRef _bufs[3];
    BOOL _flip;
    NSMutableArray<GButton *> *_dirBtns;
    UILabel *_sideLabel;
    UILabel *_titleLabel;
}

- (BOOL)prefersStatusBarHidden { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];
    self.view.multipleTouchEnabled = YES;

    _device = MTLCreateSystemDefaultDevice();
    _queue = [_device newCommandQueue];

    MTKView *mv = [[MTKView alloc] initWithFrame:self.view.bounds device:_device];
    mv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    mv.colorPixelFormat = MTLPixelFormatBGRA8Unorm;
    mv.preferredFramesPerSecond = 60;
    mv.enableSetNeedsDisplay = NO;
    mv.paused = NO;
    mv.delegate = self;
    mv.clearColor = MTLClearColorMake(0.02, 0.02, 0.03, 1.0);
    [self.view addSubview:mv];
    self.view3d = mv;

    NSError *err = nil;
    id<MTLLibrary> lib = [_device newLibraryWithSource:[NSString stringWithUTF8String:kShader] options:nil error:&err];
    if (!lib) NSLog(@"[SF2CE] shader error: %@", err);
    MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
    pd.vertexFunction = [lib newFunctionWithName:@"v_main"];
    pd.fragmentFunction = [lib newFunctionWithName:@"f_main"];
    pd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    _pipe = [_device newRenderPipelineStateWithDescriptor:pd error:&err];
    if (!_pipe) NSLog(@"[SF2CE] pipeline error: %@", err);

    [self buildControls];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (_ready) return;
    NSString *rom = [[NSBundle mainBundle] pathForResource:@"sf2ce" ofType:@"zip"];
    if (!rom) rom = [[NSBundle mainBundle] pathForResource:@"sf2ce" ofType:@"zip" inDirectory:@"Resources"];
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (!rom) {
        NSLog(@"[SF2CE] rom not found in bundle");
        [self showError:@"ROM 未打包进 App"];
        return;
    }
    if (![[CoreBridge shared] startWithRomPath:rom systemDir:docs saveDir:docs]) {
        [self showError:@"ROM 加载失败"];
        return;
    }
    [self startAudio];
    _ready = YES;
}

- (void)showError:(NSString *)msg {
    UILabel *l = [[UILabel alloc] initWithFrame:self.view.bounds];
    l.text = msg;
    l.textColor = [UIColor orangeColor];
    l.textAlignment = NSTextAlignmentCenter;
    l.numberOfLines = 0;
    [self.view addSubview:l];
}

- (void)startAudio {
    double sr = [CoreBridge shared].sampleRate;
    if (sr < 8000) sr = 44100;
    AudioStreamBasicDescription f;
    memset(&f, 0, sizeof(f));
    f.mSampleRate = sr;
    f.mFormatID = kAudioFormatLinearPCM;
    f.mFormatFlags = kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked;
    f.mFramesPerPacket = 1;
    f.mChannelsPerFrame = 2;
    f.mBitsPerChannel = 16;
    f.mBytesPerFrame = 4;
    f.mBytesPerPacket = 4;
    if (AudioQueueNewOutput(&f, AQCallback, NULL, NULL, NULL, 0, &_aq) != noErr) return;
    for (int i = 0; i < 3; i++) {
        AudioQueueAllocateBuffer(_aq, 4096, &_bufs[i]);
        memset(_bufs[i]->mAudioData, 0, _bufs[i]->mAudioDataBytesCapacity);
        _bufs[i]->mAudioDataByteSize = _bufs[i]->mAudioDataBytesCapacity;
        AudioQueueEnqueueBuffer(_aq, _bufs[i], 0, NULL);
    }
    AudioQueueStart(_aq, NULL);
}

- (GButton *)circle:(NSString *)title color:(UIColor *)color size:(CGFloat)s {
    GButton *b = [GButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(0, 0, s, s);
    b.layer.cornerRadius = s / 2;
    b.layer.borderWidth = 1.5;
    b.layer.borderColor = color.CGColor;
    b.backgroundColor = [color colorWithAlphaComponent:0.22];
    b.titleLabel.font = [UIFont systemFontOfSize:s * 0.34 weight:UIFontWeightHeavy];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.alpha = 0.5;
    return b;
}

- (void)buildControls {
    UIColor *punch = [UIColor colorWithRed:1.0 green:0.33 blue:0.33 alpha:1];
    UIColor *kick = [UIColor colorWithRed:0.30 green:0.72 blue:1.0 alpha:1];
    UIColor *spec = [UIColor colorWithRed:1.0 green:0.80 blue:0.20 alpha:1];
    UIColor *dir = [UIColor colorWithRed:0.85 green:0.88 blue:0.95 alpha:1];

    __weak typeof(self) ws = self;
    NSArray *names = @[@[@"拳L", @(B_LP)], @[@"拳M", @(B_MP)], @[@"拳H", @(B_HP)],
                       @[@"脚L", @(B_LK)], @[@"脚M", @(B_MK)], @[@"脚H", @(B_HK)]];
    _dirBtns = [NSMutableArray array];
    for (NSUInteger i = 0; i < names.count; i++) {
        uint16_t bit = (uint16_t)[names[i][1] intValue];
        GButton *b = [self circle:names[i][0] color:(i < 3 ? punch : kick) size:60];
        b.onDown = ^{ ws->_pad |= bit; };
        b.onUp = ^{ ws->_pad &= (uint16_t)~bit; };
        [self.view addSubview:b];
        [_dirBtns addObject:b];
    }

    NSArray *sn = @[@"必杀L", @"必杀M", @"必杀H"];
    for (int i = 0; i < 3; i++) {
        GButton *b = [self circle:sn[i] color:spec size:52];
        b.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightHeavy];
        int lvl = i;
        b.onDown = ^{ [ws special:lvl]; };
        [self.view addSubview:b];
        [_dirBtns addObject:b];
    }

    NSArray *dn = @[@"上", @"下", @"左", @"右"];
    NSArray *db = @[@(B_UP), @(B_DN), @(B_LT), @(B_RT)];
    for (int i = 0; i < 4; i++) {
        uint16_t bit = (uint16_t)[db[i] intValue];
        GButton *b = [self circle:dn[i] color:dir size:64];
        b.onDown = ^{ ws->_pad |= bit; };
        b.onUp = ^{ ws->_pad &= (uint16_t)~bit; };
        [self.view addSubview:b];
        [_dirBtns addObject:b];
    }

    GButton *st = [self circle:@"START" color:[UIColor whiteColor] size:46];
    st.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightBold];
    st.onDown = ^{ ws->_pad |= B_ST; };
    st.onUp = ^{ ws->_pad &= (uint16_t)~B_ST; };
    [self.view addSubview:st];
    [_dirBtns addObject:st];

    GButton *co = [self circle:@"投币" color:[UIColor whiteColor] size:46];
    co.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightBold];
    co.onDown = ^{ ws->_pad |= B_CO; };
    co.onUp = ^{ ws->_pad &= (uint16_t)~B_CO; };
    [self.view addSubview:co];
    [_dirBtns addObject:co];

    GButton *flip = [self circle:@"换边" color:[UIColor colorWithRed:0.5 green:1.0 blue:0.6 alpha:1] size:46];
    flip.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightBold];
    flip.onDown = ^{
        __strong typeof(ws) ss = ws;
        if (!ss) return;
        ss->_flip = !ss->_flip;
        ss->_sideLabel.text = ss->_flip ? @"站位：右（后=→）" : @"站位：左（后=←）";
    };
    [self.view addSubview:flip];
    [_dirBtns addObject:flip];

    _sideLabel = [[UILabel alloc] init];
    _sideLabel.text = @"站位：左（后=←）";
    _sideLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.55];
    _sideLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    [self.view addSubview:_sideLabel];

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.text = @"STREET FIGHTER II' CE";
    _titleLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.35];
    _titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightHeavy];
    [self.view addSubview:_titleLabel];
}

- (void)layoutControls {
    CGFloat W = self.view.bounds.size.width;
    CGFloat H = self.view.bounds.size.height;
    if (W < H) { CGFloat t = W; W = H; H = t; }

    CGFloat s = 60, gap = 10;
    CGFloat gridW = s * 3 + gap * 2;
    CGFloat gridH = s * 2 + gap;
    CGFloat ax = W - 22 - gridW;
    CGFloat ay = H - 22 - gridH;

    for (int i = 0; i < 6; i++) {
        GButton *b = _dirBtns[i];
        int row = i / 3, col = i % 3;
        b.frame = CGRectMake(ax + col * (s + gap), ay + row * (s + gap), s, s);
        b.layer.cornerRadius = s / 2;
    }

    CGFloat ss = 52;
    CGFloat sx = ax - 14 - ss;
    CGFloat sy = ay + (gridH - (3 * ss + 2 * 8)) / 2;
    for (int i = 0; i < 3; i++) {
        GButton *b = _dirBtns[6 + i];
        b.frame = CGRectMake(sx, sy + i * (ss + 8), ss, ss);
        b.layer.cornerRadius = ss / 2;
    }

    CGFloat cx = 118, cy = H * 0.56;
    CGFloat d = 64, o = 68;
    NSArray *frames = @[[NSValue valueWithCGRect:CGRectMake(cx - d/2, cy - o - d/2, d, d)],
                        [NSValue valueWithCGRect:CGRectMake(cx - d/2, cy + o - d/2, d, d)],
                        [NSValue valueWithCGRect:CGRectMake(cx - o - d/2, cy - d/2, d, d)],
                        [NSValue valueWithCGRect:CGRectMake(cx + o - d/2, cy - d/2, d, d)]];
    for (int i = 0; i < 4; i++) {
        GButton *b = _dirBtns[9 + i];
        b.frame = [frames[i] CGRectValue];
        b.layer.cornerRadius = d / 2;
    }

    GButton *st = _dirBtns[13];
    st.frame = CGRectMake(22, 18, 92, 40);
    st.layer.cornerRadius = 20;
    GButton *co = _dirBtns[14];
    co.frame = CGRectMake(22 + 100, 18, 92, 40);
    co.layer.cornerRadius = 20;

    GButton *flipB = _dirBtns[15];
    flipB.frame = CGRectMake(W - 22 - 78, 16, 78, 38);
    flipB.layer.cornerRadius = 19;

    _sideLabel.frame = CGRectMake(W - 22 - 220, 60, 220, 16);
    _sideLabel.textAlignment = NSTextAlignmentRight;
    _titleLabel.frame = CGRectMake(22, H - 26, 300, 16);
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutControls];
}

- (void)special:(int)level {
    uint16_t punch = level == 0 ? B_LP : (level == 1 ? B_MP : B_HP);
    uint16_t kick = level == 0 ? B_LK : (level == 1 ? B_MK : B_HK);
    uint16_t fwd = _flip ? B_LT : B_RT;
    uint16_t back = _flip ? B_RT : B_LT;
    uint16_t bits;
    if (_pad & fwd) {
        bits = B_DN | punch;
    } else if (_pad & back) {
        bits = B_DN | kick;
    } else {
        bits = fwd | punch;
    }
    _ovDir = (bits & (B_LT | B_RT | B_UP | B_DN));
    _ovBtn = (bits & ~(B_LT | B_RT | B_UP | B_DN));
    _ovFrames = 1;
}

- (void)drawInMTKView:(MTKView *)view {
    if (!_ready) return;
    uint16_t bits = _pad;
    if (_ovFrames > 0) {
        _ovFrames++;
        if (_ovFrames <= 3) bits |= _ovDir;
        else if (_ovFrames <= 16) bits |= (uint16_t)(_ovDir | _ovBtn);
        else _ovFrames = 0;
    }
    [[CoreBridge shared] setPad:bits];
    [[CoreBridge shared] runFrame];
    [self uploadFrame];
    [self renderFrame:view];
}

- (void)mtkView:(MTKView *)view drawableSizeWillChange:(CGSize)size {}

- (void)uploadFrame {
    CoreBridge *c = [CoreBridge shared];
    const uint32_t *px = c.rgba;
    int w = c.videoWidth, h = c.videoHeight;
    if (!px || w <= 0 || h <= 0) return;
    if (!_tex || (int)_tex.width != w || (int)_tex.height != h) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:w height:h mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead;
        _tex = [_device newTextureWithDescriptor:d];
    }
    [_tex replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:px bytesPerRow:(NSUInteger)w * 4];
}

- (void)renderFrame:(MTKView *)view {
    if (!_tex || !_pipe) return;
    MTLRenderPassDescriptor *rp = view.currentRenderPassDescriptor;
    id<CAMetalDrawable> dr = view.currentDrawable;
    if (!rp || !dr) return;
    id<MTLCommandBuffer> cb = [_queue commandBuffer];
    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];

    double dw = view.drawableSize.width, dh = view.drawableSize.height;
    double ga = (double)_tex.width / (double)_tex.height;
    double va = dw / dh;
    MTLViewport vp;
    if (va > ga) {
        double w2 = dh * ga;
        vp = (MTLViewport){ (dw - w2) / 2.0, 0, w2, dh, 0.0, 1.0 };
    } else {
        double h2 = dw / ga;
        vp = (MTLViewport){ 0, (dh - h2) / 2.0, dw, h2, 0.0, 1.0 };
    }
    [enc setViewport:vp];
    [enc setRenderPipelineState:_pipe];
    [enc setFragmentTexture:_tex atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [enc endEncoding];
    [cb presentDrawable:dr];
    [cb commit];
}

- (void)dealloc {
    if (_aq) { AudioQueueStop(_aq, true); AudioQueueDispose(_aq, true); }
}

@end
