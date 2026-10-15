// AutoClickerPro v2 — плавающая панель слева + мульти-цели + батч-клики
// Работает в играх/сайтах внутри WKWebView (JS-инъекция событий).
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>

#pragma mark - JS (один раз определяется на странице, дальше вызывается коротко)

static NSString *const kACFunc =
@"function(P,B,T,J){var n=0;for(var b=0;b<B;b++){for(var i=0;i<P.length;i++){"
@"var x=P[i][0],y=P[i][1];if(J){x+=(Math.random()*2-1)*J;y+=(Math.random()*2-1)*J;}"
@"var e=document.elementFromPoint(x,y);if(!e)continue;"
@"var o={bubbles:true,cancelable:true,composed:true,clientX:x,clientY:y,screenX:x,screenY:y,view:window,button:0,buttons:1,pointerId:1,pointerType:'touch',isPrimary:true};"
@"if(T&&window.Touch){try{var t=new Touch({identifier:b*100+i,target:e,clientX:x,clientY:y,pageX:x,pageY:y});"
@"e.dispatchEvent(new TouchEvent('touchstart',{touches:[t],targetTouches:[t],changedTouches:[t],bubbles:true,cancelable:true}));"
@"e.dispatchEvent(new TouchEvent('touchend',{touches:[],targetTouches:[],changedTouches:[t],bubbles:true,cancelable:true}));}catch(_){}}"
@"var s=['pointerdown','mousedown','pointerup','mouseup','click'];"
@"for(var k=0;k<s.length;k++){var C=(s[k].indexOf('pointer')==0&&window.PointerEvent)?PointerEvent:MouseEvent;e.dispatchEvent(new C(s[k],o));}"
@"n++;}}return n;}";

#pragma mark - Окно, пропускающее касания мимо панели

@interface ACWindow : UIWindow
@end
@implementation ACWindow
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e {
    UIView *v = [super hitTest:p withEvent:e];
    return (v == self || v == self.rootViewController.view) ? nil : v;
}
@end

#pragma mark - Цель (кружок с номером)

@interface ACTarget : UIView
@property (nonatomic, strong) UILabel *label;
@property (nonatomic, copy) void (^onMoved)(void);
@end
@implementation ACTarget
- (instancetype)init {
    if ((self = [super initWithFrame:CGRectMake(0, 0, 56, 56)])) {
        self.layer.cornerRadius = 28;
        self.layer.borderWidth = 3;
        self.layer.borderColor = UIColor.systemBlueColor.CGColor;
        self.backgroundColor = [UIColor.systemBlueColor colorWithAlphaComponent:0.25];
        _label = [[UILabel alloc] initWithFrame:self.bounds];
        _label.textAlignment = NSTextAlignmentCenter;
        _label.font = [UIFont boldSystemFontOfSize:22];
        _label.textColor = UIColor.whiteColor;
        [self addSubview:_label];
        [self addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pan:)]];
    }
    return self;
}
- (void)pan:(UIPanGestureRecognizer *)g {
    CGPoint d = [g translationInView:self.superview];
    CGRect b = self.superview.bounds;
    self.center = CGPointMake(MIN(MAX(self.center.x + d.x, 0), b.size.width),
                              MIN(MAX(self.center.y + d.y, 0), b.size.height));
    [g setTranslation:CGPointZero inView:self.superview];
    if (g.state == UIGestureRecognizerStateEnded && self.onMoved) self.onMoved();
}
@end

#pragma mark - Менеджер

@interface ACPro : NSObject
@property (nonatomic, strong) ACWindow *window;
@property (nonatomic, strong) UIView *root, *panel, *card;
@property (nonatomic, strong) UIButton *playBtn;
@property (nonatomic, strong) UILabel *lblInterval, *lblBurst, *lblStats;
@property (nonatomic, strong) NSMutableArray<ACTarget *> *targets;
@property (nonatomic, weak) WKWebView *webView;
@property (nonatomic, strong) dispatch_source_t timer;
@property (nonatomic) BOOL running;
@property (nonatomic) NSInteger inflight, clicksWin;
@property (nonatomic) CFTimeInterval winStart;
@property (nonatomic) double interval;   // мс
@property (nonatomic) NSInteger burst;   // кликов за тик на каждую цель
@property (nonatomic) BOOL touchEv, jitter;
+ (instancetype)shared;
- (void)setup;
@end

static void ACCollect(UIView *v, NSMutableArray *out) {
    if ([v isKindOfClass:WKWebView.class]) { [out addObject:v]; return; }
    for (UIView *s in v.subviews) ACCollect(s, out);
}

@implementation ACPro

+ (instancetype)shared {
    static ACPro *i; static dispatch_once_t t;
    dispatch_once(&t, ^{ i = [ACPro new]; });
    return i;
}

#pragma mark Setup / UI

- (void)setup {
    if (self.window) return;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d registerDefaults:@{@"ACPro.interval": @20, @"ACPro.burst": @3, @"ACPro.touch": @NO, @"ACPro.jitter": @YES}];
    _interval = [d doubleForKey:@"ACPro.interval"];
    _burst = [d integerForKey:@"ACPro.burst"];
    _touchEv = [d boolForKey:@"ACPro.touch"];
    _jitter = [d boolForKey:@"ACPro.jitter"];
    _targets = [NSMutableArray array];

    UIWindowScene *scene = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes)
        if ([s isKindOfClass:UIWindowScene.class] && s.activationState == UISceneActivationStateForegroundActive) { scene = (UIWindowScene *)s; break; }
    _window = scene ? [[ACWindow alloc] initWithWindowScene:scene] : [[ACWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    _window.frame = UIScreen.mainScreen.bounds;
    _window.windowLevel = UIWindowLevelAlert + 100;
    _window.backgroundColor = UIColor.clearColor;
    UIViewController *vc = [UIViewController new];
    vc.view.backgroundColor = UIColor.clearColor;
    _window.rootViewController = vc;
    _window.hidden = NO;
    _root = vc.view;

    // цели
    NSArray *saved = [d arrayForKey:@"ACPro.targets"];
    CGSize sz = _root.bounds.size;
    if (saved.count) for (NSString *s in saved) [self addTargetAt:CGPointFromString(s)];
    else [self addTargetAt:CGPointMake(sz.width / 2, sz.height / 2)];

    [self buildPanel];
    [self buildCard];
}

- (void)buildPanel {
    CGFloat H = UIScreen.mainScreen.bounds.size.height;
    _panel = [[UIView alloc] initWithFrame:CGRectMake(0, (H - 262) / 2, 54, 262)];
    _panel.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.92];
    _panel.layer.cornerRadius = 14;
    NSArray *titles = @[@"▶", @"＋", @"－", @"⚙"];
    SEL acts[] = {@selector(toggle), @selector(addTarget), @selector(removeTarget), @selector(toggleCard)};
    UIColor *cols[] = {UIColor.systemBlueColor, UIColor.systemGreenColor, UIColor.systemRedColor, UIColor.systemGrayColor};
    for (int i = 0; i < 4; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(4, 6 + i * 50, 46, 46);
        b.titleLabel.font = [UIFont systemFontOfSize:26 weight:UIFontWeightBold];
        [b setTitle:titles[i] forState:UIControlStateNormal];
        [b setTitleColor:cols[i] forState:UIControlStateNormal];
        [b addTarget:self action:acts[i] forControlEvents:UIControlEventTouchUpInside];
        [_panel addSubview:b];
        if (i == 0) _playBtn = b;
    }
    UILabel *h = [[UILabel alloc] initWithFrame:CGRectMake(4, 6 + 4 * 50, 46, 46)];
    h.text = @"✥"; h.textAlignment = NSTextAlignmentCenter;
    h.font = [UIFont systemFontOfSize:28]; h.textColor = UIColor.lightGrayColor;
    h.userInteractionEnabled = YES;
    [h addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(panPanel:)]];
    [_panel addSubview:h];
    [_root addSubview:_panel];
}

- (UILabel *)lbl:(NSString *)t y:(CGFloat)y {
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(12, y, 216, 20)];
    l.text = t; l.textColor = UIColor.whiteColor; l.font = [UIFont systemFontOfSize:14];
    [_card addSubview:l];
    return l;
}

- (void)buildCard {
    _card = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 240, 216)];
    _card.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.94];
    _card.layer.cornerRadius = 14;
    _card.hidden = YES;

    _lblInterval = [self lbl:@"" y:10];
    UISlider *s = [[UISlider alloc] initWithFrame:CGRectMake(12, 32, 216, 30)];
    s.minimumValue = 5; s.maximumValue = 500; s.value = _interval;
    [s addTarget:self action:@selector(sliderChanged:) forControlEvents:UIControlEventValueChanged];
    [_card addSubview:s];

    _lblBurst = [self lbl:@"" y:76];
    UIStepper *st = [[UIStepper alloc] initWithFrame:CGRectMake(130, 72, 94, 30)];
    st.minimumValue = 1; st.maximumValue = 20; st.value = _burst;
    [st addTarget:self action:@selector(stepChanged:) forControlEvents:UIControlEventValueChanged];
    [_card addSubview:st];

    [self lbl:@"Touch-события" y:116];
    UISwitch *a = [[UISwitch alloc] initWithFrame:CGRectMake(172, 110, 0, 0)];
    a.on = _touchEv; a.tag = 1;
    [a addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    [_card addSubview:a];

    [self lbl:@"Разброс ±3 px" y:150];
    UISwitch *b = [[UISwitch alloc] initWithFrame:CGRectMake(172, 144, 0, 0)];
    b.on = _jitter; b.tag = 2;
    [b addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    [_card addSubview:b];

    _lblStats = [self lbl:@"CPS: 0" y:186];
    _lblStats.textColor = UIColor.systemGreenColor;
    [self refreshLabels];
    [_root addSubview:_card];
}

- (void)refreshLabels {
    _lblInterval.text = [NSString stringWithFormat:@"Интервал: %.0f мс", _interval];
    _lblBurst.text = [NSString stringWithFormat:@"Кликов за тик: %ld", (long)_burst];
}

- (void)layoutCard {
    CGRect pf = _panel.frame; CGSize sc = UIScreen.mainScreen.bounds.size;
    CGFloat x = (CGRectGetMaxX(pf) + 6 + 240 <= sc.width) ? CGRectGetMaxX(pf) + 6 : pf.origin.x - 6 - 240;
    CGFloat y = MIN(MAX(pf.origin.y, 10), sc.height - 226);
    _card.frame = CGRectMake(x, y, 240, 216);
}

#pragma mark Actions

- (void)panPanel:(UIPanGestureRecognizer *)g {
    CGPoint d = [g translationInView:_root];
    CGSize sc = UIScreen.mainScreen.bounds.size;
    CGRect f = _panel.frame;
    f.origin.x = MIN(MAX(f.origin.x + d.x, 0), sc.width - f.size.width);
    f.origin.y = MIN(MAX(f.origin.y + d.y, 0), sc.height - f.size.height);
    _panel.frame = f;
    [g setTranslation:CGPointZero inView:_root];
    [self layoutCard];
}

- (void)toggleCard { [self layoutCard]; _card.hidden = !_card.hidden; }

- (void)sliderChanged:(UISlider *)s {
    _interval = round(s.value);
    [NSUserDefaults.standardUserDefaults setDouble:_interval forKey:@"ACPro.interval"];
    [self refreshLabels];
    if (_running) [self startTimer];
}
- (void)stepChanged:(UIStepper *)s {
    _burst = (NSInteger)s.value;
    [NSUserDefaults.standardUserDefaults setInteger:_burst forKey:@"ACPro.burst"];
    [self refreshLabels];
}
- (void)switchChanged:(UISwitch *)s {
    if (s.tag == 1) { _touchEv = s.on; [NSUserDefaults.standardUserDefaults setBool:s.on forKey:@"ACPro.touch"]; }
    else { _jitter = s.on; [NSUserDefaults.standardUserDefaults setBool:s.on forKey:@"ACPro.jitter"]; }
}

- (void)addTarget {
    CGSize sz = _root.bounds.size;
    CGFloat o = _targets.count * 30;
    [self addTargetAt:CGPointMake(sz.width / 2 + o, sz.height / 2 + o)];
    [self saveTargets];
}
- (void)removeTarget {
    if (_targets.count <= 1) return;
    [_targets.lastObject removeFromSuperview];
    [_targets removeLastObject];
    [self saveTargets];
}
- (void)addTargetAt:(CGPoint)c {
    if (_targets.count >= 10) return;
    ACTarget *t = [ACTarget new];
    t.center = c;
    __weak typeof(self) ws = self;
    t.onMoved = ^{ [ws saveTargets]; };
    t.label.text = [NSString stringWithFormat:@"%lu", (unsigned long)_targets.count + 1];
    t.alpha = _running ? 0.35 : 1; t.userInteractionEnabled = !_running;
    [_root addSubview:t];
    [_targets addObject:t];
    if (_panel) { [_root bringSubviewToFront:_panel]; [_root bringSubviewToFront:_card]; }
}
- (void)saveTargets {
    NSMutableArray *a = [NSMutableArray array];
    for (ACTarget *t in _targets) [a addObject:NSStringFromCGPoint(t.center)];
    [NSUserDefaults.standardUserDefaults setObject:a forKey:@"ACPro.targets"];
}

#pragma mark Запуск / остановка

- (void)toggle {
    _running = !_running;
    [_playBtn setTitle:_running ? @"⏸" : @"▶" forState:UIControlStateNormal];
    for (ACTarget *t in _targets) { t.alpha = _running ? 0.35 : 1; t.userInteractionEnabled = !_running; }
    if (_running) {
        _inflight = 0; _clicksWin = 0; _winStart = CACurrentMediaTime();
        [self startTimer];
    } else {
        [self stopTimer];
        _lblStats.text = @"CPS: 0";
    }
}

- (void)startTimer {
    [self stopTimer];
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    uint64_t ns = (uint64_t)(_interval * NSEC_PER_MSEC);
    dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, 0), ns, 0);
    __weak typeof(self) ws = self;
    dispatch_source_set_event_handler(_timer, ^{ [ws tick]; });
    dispatch_resume(_timer);
}
- (void)stopTimer {
    if (_timer) { dispatch_source_cancel(_timer); _timer = nil; }
}

#pragma mark Клик

- (WKWebView *)findWebView {
    if (_webView && _webView.window) return _webView;
    NSMutableArray *all = [NSMutableArray array];
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes)
        if ([sc isKindOfClass:UIWindowScene.class])
            for (UIWindow *w in ((UIWindowScene *)sc).windows)
                if (w != _window) ACCollect(w, all);
    WKWebView *best = nil; CGFloat area = 0;
    for (WKWebView *w in all) {
        CGFloat a = w.bounds.size.width * w.bounds.size.height;
        if (a > area) { area = a; best = w; }
    }
    _webView = best;
    return best;
}

- (void)tick {
    if (_inflight >= 2) return;                 // защита от зависаний: не больше 2 пачек в полёте
    WKWebView *wv = [self findWebView];
    if (!wv) return;
    NSMutableString *pts = [NSMutableString stringWithString:@"["];
    for (ACTarget *t in _targets) {
        CGPoint p = [wv convertPoint:t.center fromView:_root];
        [pts appendFormat:@"[%.1f,%.1f],", p.x, p.y];
    }
    [pts appendString:@"]"];
    NSString *js = [NSString stringWithFormat:@"(window.__acp||(window.__acp=%@))(%@,%ld,%d,%d)",
                    kACFunc, pts, (long)_burst, _touchEv ? 1 : 0, _jitter ? 3 : 0];
    _inflight++;
    __weak typeof(self) ws = self;
    [wv evaluateJavaScript:js completionHandler:^(id r, NSError *e) {
        ACPro *s = ws; if (!s) return;
        s.inflight--;
        if ([r isKindOfClass:NSNumber.class]) s.clicksWin += [r integerValue];
        CFTimeInterval now = CACurrentMediaTime();
        if (now - s.winStart >= 1.0) {
            s.lblStats.text = [NSString stringWithFormat:@"CPS: %.0f", s.clicksWin / (now - s.winStart)];
            s.clicksWin = 0; s.winStart = now;
        }
    }];
}

@end

#pragma mark - Точка входа

__attribute__((constructor)) static void ACPro_ctor(void) {
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                    object:nil queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *n) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[ACPro shared] setup];
            });
        });
    }];
}
