#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <CommonCrypto/CommonDigest.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <os/log.h>

static Class gCell, gScene, gGradient, gRow;
static ptrdiff_t gMaxOffset;
static const void *kState = &kState, *kTone = &kTone, *kGrad = &kGrad, *kApple = &kApple;

static void AHLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void AHLog(NSString *fmt, ...) {
	va_list args;
	va_start(args, fmt);
	NSString *line = [[NSString alloc] initWithFormat:fmt arguments:args];
	va_end(args);
	os_log(OS_LOG_DEFAULT, "[TidalDesign] %{public}@", line);
}

static NSString *AHL(NSString *en) {
	static NSString *(*core)(NSString *);
	if (!core) core = (NSString *(*)(NSString *))dlsym(RTLD_DEFAULT, "TTLang");
	return core ? core(en) : en;
}

static void AHHook(Class c, SEL sel, IMP imp, IMP *orig) {
	Method m = class_getInstanceMethod(c, sel);
	if (!m) { AHLog(@"missing %@ %@", c, NSStringFromSelector(sel)); return; }
	if (class_addMethod(c, sel, imp, method_getTypeEncoding(m))) *orig = method_getImplementation(m);
	else *orig = method_setImplementation(m, imp);
}

static id AHGet(id o, NSString *key) {
	if (!o) return nil;
	@try {
		return [o valueForKey:key];
	} @catch (NSException *e) {
		return nil;
	}
}

static UIViewController *AHScene(UIView *v) {
	for (UIResponder *r = v; r; r = r.nextResponder)
		if ([r isKindOfClass:gScene]) return (UIViewController *)r;
	return nil;
}


static double AHLinear(double c) { return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4); }
static double AHGamma(double c) { return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055; }

static void AHToLab(double r, double g, double b, double *o) {
	r = AHLinear(r), g = AHLinear(g), b = AHLinear(b);
	double l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
	double m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
	double s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
	o[0] = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s;
	o[1] = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s;
	o[2] = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s;
}

static int AHFromLab(const double *p, double *rgb) {
	double l = p[0] + 0.3963377774 * p[1] + 0.2158037573 * p[2];
	double m = p[0] - 0.1055613458 * p[1] - 0.0638541728 * p[2];
	double s = p[0] - 0.0894841775 * p[1] - 1.2914855480 * p[2];
	l = l * l * l, m = m * m * m, s = s * s * s;
	double c[3] = { 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s, -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
		-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s };
	int ok = 1;
	for (int k = 0; k < 3; k++) {
		if (c[k] < -0.0001 || c[k] > 1.0001) ok = 0;
		rgb[k] = AHGamma(fmin(1, fmax(0, c[k])));
	}
	return ok;
}

static void AHFinish(double *lab, double lmin, double lmax, double *rgb) {
	double chroma = sqrt(lab[1] * lab[1] + lab[2] * lab[2]), cap = 0.14;
	if (chroma > cap) lab[1] *= cap / chroma, lab[2] *= cap / chroma;
	lab[0] = fmin(lmax, fmax(lmin, lab[0]));
	for (int i = 0; i < 20 && !AHFromLab(lab, rgb); i++) lab[1] *= 0.9, lab[2] *= 0.9;
}

static int AHPickTone(const uint8_t *base, size_t w, size_t h, size_t row, int bgra, double *rgb) {
	static double sum[4 * 64][3];
	static double cnt[4 * 64];
	for (int i = 0; i < 4 * 64; i++) sum[i][0] = sum[i][1] = sum[i][2] = cnt[i] = 0;
	size_t step = w / 48 ? w / 48 : 1;
	for (size_t y = h * 4 / 5; y < h; y += step)
		for (size_t x = 0; x < w; x += step) {
			const uint8_t *p = base + y * row + x * 4;
			double lab[3];
			AHToLab(p[bgra ? 2 : 0] / 255.0, p[1] / 255.0, p[bgra ? 0 : 2] / 255.0, lab);
			int li = (int)fmin(3, lab[0] * 4), ai = (int)fmin(7, fmax(0, (lab[1] + 0.24) / 0.06)), bi = (int)fmin(7, fmax(0, (lab[2] + 0.24) / 0.06));
			int k = li * 64 + ai * 8 + bi;
			for (int c = 0; c < 3; c++) sum[k][c] += lab[c];
			cnt[k]++;
		}
	int best = -1;
	double bestScore = 0;
	for (int k = 0; k < 4 * 64; k++) {
		if (!cnt[k]) continue;
		double a = sum[k][1] / cnt[k], b = sum[k][2] / cnt[k], score = cnt[k] * (1 + 2 * sqrt(a * a + b * b));
		if (score > bestScore) bestScore = score, best = k;
	}
	if (best < 0) return 0;
	double lab[3] = { sum[best][0] / cnt[best] * 0.9, sum[best][1] / cnt[best], sum[best][2] / cnt[best] };
	AHFinish(lab, 0.22, 0.45, rgb);
	return 1;
}

static UIColor *AHHexTone(NSString *hex) {
	unsigned long long v = 0;
	if (hex.length != 6 || ![[NSScanner scannerWithString:hex] scanHexLongLong:&v]) return nil;
	double lab[3], rgb[3];
	AHToLab((v >> 16 & 255) / 255.0, (v >> 8 & 255) / 255.0, (v & 255) / 255.0, lab);
	AHFinish(lab, 0, 0.45, rgb);
	return [UIColor colorWithRed:rgb[0] green:rgb[1] blue:rgb[2] alpha:1];
}

static UIColor *AHToneOf(UIImage *img) {
	CGImageRef cg = img.CGImage;
	if (!cg) return nil;
	uint8_t px[48 * 48 * 4] = { 0 };
	CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
	CGContextRef ctx = CGBitmapContextCreate(px, 48, 48, 8, 48 * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
	CGColorSpaceRelease(cs);
	if (!ctx) return nil;
	CGContextDrawImage(ctx, CGRectMake(0, 0, 48, 48), cg);
	CGContextRelease(ctx);
	double rgb[3];
	return AHPickTone(px, 48, 48, 48 * 4, 0, rgb) ? [UIColor colorWithRed:rgb[0] green:rgb[1] blue:rgb[2] alpha:1] : nil;
}

static UIColor *AHLight(UIColor *c) {
	CGFloat r, g, b, a;
	if (![c getRed:&r green:&g blue:&b alpha:&a]) return UIColor.whiteColor;
	return [UIColor colorWithRed:r + (1 - r) * 0.62 green:g + (1 - g) * 0.62 blue:b + (1 - b) * 0.62 alpha:1];
}

static void AHClearDark(UIView *v, int depth) {
	if (!v || depth < 0 || [v isKindOfClass:UIImageView.class] || [v isKindOfClass:UIControl.class] || [v isKindOfClass:UILabel.class]) return;
	UIColor *c = [v.backgroundColor resolvedColorWithTraitCollection:v.traitCollection];
	CGFloat r, g, b, a;
	if (c && [c getRed:&r green:&g blue:&b alpha:&a] && a > 0.5 && MAX(r, MAX(g, b)) < 0.16) v.backgroundColor = UIColor.clearColor;
	if ([v isKindOfClass:UICollectionViewCell.class]) AHClearDark(((UICollectionViewCell *)v).backgroundView, 0);
	for (UIView *s in v.subviews) AHClearDark(s, depth - 1);
}

static BOOL AHFavOn(UIButton *b) {
	Ivar iv = b ? class_getInstanceVariable(object_getClass(b), "actionState") : NULL;
	return iv && *((uint8_t *)(__bridge void *)b + ivar_getOffset(iv)) == 0;
}

static NSString *AHTitle(UIButton *b) {
	NSString *t = [b titleForState:UIControlStateNormal] ?: [b attributedTitleForState:UIControlStateNormal].string ?: b.configuration.title ?: b.titleLabel.text;
	return t.length ? t : b.accessibilityLabel;
}

@interface AHState : NSObject
@property (nonatomic, strong) UIView *row;
@property (nonatomic, strong) UIButton *shuffle, *play, *fav;
@property (nonatomic, strong) CAGradientLayer *fade, *animFade;
@property (nonatomic, strong) UIColor *tone;
@property (nonatomic, copy) NSString *favSym;
@property (nonatomic, weak) UIImage *toneOf;
@property (nonatomic) BOOL polling, polled;
@property (nonatomic) int toneLevel;
@property (nonatomic, strong) NSString *albumId;
@property (nonatomic, strong) NSString *appleHex;
@property (nonatomic) BOOL fixed;
@property (nonatomic) BOOL logged;
@property (nonatomic) CGFloat lastHeight;
@property (nonatomic) CGFloat pull;
@property (nonatomic) CGFloat want;
@property (nonatomic, copy) NSString *playTitle;
@property (nonatomic) CGFloat asked;
@property (nonatomic, copy) NSString *logoKey;
@property (nonatomic, strong) UIImageView *logo;
@property (nonatomic, strong) NSLayoutConstraint *logoW;
@property (nonatomic) CGFloat logoAspect;
@end
@implementation AHState
@end

static void AHFix(UICollectionViewCell *cell) {
	UIView *cv = cell.contentView, *cover = AHGet(cell, @"coverImageView"), *opts = AHGet(cell, @"optionsBarView");
	UIStackView *text = AHGet(cell, @"textStackView");
	for (NSLayoutConstraint *c in cv.constraints) {
		if (c.firstItem == cover && c.firstAttribute == NSLayoutAttributeLeading && c.relation == NSLayoutRelationGreaterThanOrEqual) c.active = NO;
		else if (c.firstItem == text && c.secondItem == cover && c.firstAttribute == NSLayoutAttributeTop) c.constant = -20;
	}
	for (NSLayoutConstraint *c in opts.constraints)
		if (c.firstItem == opts && !c.secondItem && c.firstAttribute == NSLayoutAttributeHeight) c.constant = 0;
	opts.clipsToBounds = YES;
	text.alignment = UIStackViewAlignmentCenter;
	NSLayoutConstraint *h = AHGet(cell, @"coverImageHeightConstraint");
	if (h.priority < UILayoutPriorityRequired) h.priority = UILayoutPriorityDefaultLow;
	for (NSString *k in @[ @"titleLabel", @"subtitleLabel", @"subtitleStackView", @"contributionsStackView", @"yearAndMetadataTagStackView", @"yearLabel" ])
		[(UIView *)AHGet(cell, k) setContentHuggingPriority:999 forAxis:UILayoutConstraintAxisVertical];
	for (NSString *k in @[ @"coverImageView", @"animatedCoverView", @"backgroundImageView", @"animatedBackgroundCoverView" ]) {
		UIView *v = AHGet(cell, k);
		for (NSNumber *axis in @[ @(UILayoutConstraintAxisHorizontal), @(UILayoutConstraintAxisVertical) ]) {
			[v setContentCompressionResistancePriority:1 forAxis:axis.integerValue];
			[v setContentHuggingPriority:1 forAxis:axis.integerValue];
		}
	}
}

static void AHHide(UICollectionViewCell *cell) {
	for (NSString *k in @[ @"backgroundImageView", @"animatedBackgroundCoverView", @"gradientContainerView" ]) ((UIView *)AHGet(cell, k)).hidden = YES;
	for (UIView *v in cell.contentView.subviews)
		if (v.class == UIView.class && !v.subviews.count) v.hidden = YES;
	cell.backgroundColor = cell.contentView.backgroundColor = UIColor.clearColor;
	((UIView *)AHGet(cell, @"optionsBarView")).alpha = 0;
}

static void AHMasks(UICollectionViewCell *cell) {
	UIView *cover = AHGet(cell, @"coverImageView"), *anim = AHGet(cell, @"animatedCoverView");
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	for (UIView *v in @[ cover ?: NSNull.null, anim ?: NSNull.null ])
		if ([v isKindOfClass:UIView.class] && !CGRectEqualToRect(v.layer.mask.frame, v.bounds)) v.layer.mask.frame = v.bounds;
	[CATransaction commit];
}

static const void *kHD = &kHD;

static AVPlayerLayer *AHVideoLayer(CALayer *l) {
	if ([l isKindOfClass:AVPlayerLayer.class] && ((AVPlayerLayer *)l).player.currentItem) return (AVPlayerLayer *)l;
	for (CALayer *s in l.sublayers) {
		AVPlayerLayer *p = AHVideoLayer(s);
		if (p) return p;
	}
	return nil;
}

static NSURL *AHVideoURL(AVPlayerLayer *l) {
	AVURLAsset *a = (AVURLAsset *)l.player.currentItem.asset;
	return [a isKindOfClass:AVURLAsset.class] ? a.URL : nil;
}

static void AHVideoHD(UIView *v) {
	AVPlayerLayer *pl = v ? AHVideoLayer(v.layer) : nil;
	NSURL *url = AHVideoURL(pl);
	if (!url || [objc_getAssociatedObject(v, kHD) isEqual:url]) return;
	objc_setAssociatedObject(v, kHD, url, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	NSString *name = url.lastPathComponent;
	if (![url.host isEqualToString:@"resources.tidal.com"] || ![name hasSuffix:@".mp4"] || name.integerValue >= 1280) return;
	NSURL *hd = [url.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"1280x1280.mp4"];
	NSMutableURLRequest *head = [NSMutableURLRequest requestWithURL:hd];
	head.HTTPMethod = @"HEAD";
	__weak UIView *wv = v;
	[[NSURLSession.sharedSession dataTaskWithRequest:head completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
		NSInteger st = [r isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)r).statusCode : 0;
		dispatch_async(dispatch_get_main_queue(), ^{
			UIView *v = wv;
			AHLog(@"TIDAL video cover %@, 1280: HTTP %ld", name, (long)st);
			AVPlayerLayer *now = v ? AHVideoLayer(v.layer) : nil;
			if (st != 200 || now != pl || ![AHVideoURL(now) isEqual:url]) return;
			AVPlayer *tidal = now.player;
			AVQueuePlayer *p = [AVQueuePlayer new];
			p.muted = YES;
			p.allowsExternalPlayback = NO;
			p.preventsDisplaySleepDuringVideoPlayback = NO;
			p.audiovisualBackgroundPlaybackPolicy = AVPlayerAudiovisualBackgroundPlaybackPolicyPauses;
			AVPlayerLooper *loop = [AVPlayerLooper playerLooperWithPlayer:p templateItem:[AVPlayerItem playerItemWithURL:hd]];
			objc_setAssociatedObject(now, kHD, @[ loop, tidal ], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
			objc_setAssociatedObject(v, kHD, hd, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
			[tidal pause];
			now.player = p;
			[p play];
		});
	}] resume];
}

static void AHTone(UICollectionViewCell *cell, AHState *st);

static void (*orig_coverLayout)(UIView *, SEL);
static void hook_coverLayout(UIView *self, SEL _cmd) {
	orig_coverLayout(self, _cmd);
	for (UIView *v = self.superview; v; v = v.superview)
		if ([v isKindOfClass:gCell]) {
			AHState *st = objc_getAssociatedObject(v, kState);
			if (!st.fixed) return;
			st.polled = NO;
			AHTone((UICollectionViewCell *)v, st);
			return;
		}
}

static void (*orig_coverActive)(UIView *, SEL, id);
static void hook_coverActive(UIView *self, SEL _cmd, id note) {
	orig_coverActive(self, _cmd, note);
	AVPlayerLayer *pl = AHVideoLayer(self.layer);
	NSArray *ours = pl ? objc_getAssociatedObject(pl, kHD) : nil;
	if (ours.count != 2) return;
	[(AVPlayer *)ours[1] pause];
	[pl.player play];
}

static void AHStyleCover(UICollectionViewCell *cell, AHState *st) {
	UIView *cover = AHGet(cell, @"coverImageView"), *anim = AHGet(cell, @"animatedCoverView");
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	for (UIView *v in @[ cover ?: NSNull.null, anim ?: NSNull.null ]) {
		if (![v isKindOfClass:UIView.class]) continue;
		v.layer.cornerRadius = 0;
		v.layer.shadowOpacity = 0;
		v.layer.borderWidth = 0;
		for (UIView *s in v.subviews) s.layer.cornerRadius = 0;
		CAGradientLayer *m = v == cover ? st.fade : st.animFade;
		if (!m) {
			m = [CAGradientLayer layer];
			m.colors = @[ (id)UIColor.blackColor.CGColor, (id)UIColor.blackColor.CGColor, (id)UIColor.clearColor.CGColor ];
			m.locations = @[ @0, @0.7, @1 ];
			if (v == cover) st.fade = m;
			else st.animFade = m;
		}
		if (v.layer.mask != m) v.layer.mask = m;
		m.frame = v.bounds;
	}
	[CATransaction commit];
	AHVideoHD(anim);
	AHVideoHD(AHGet(cell, @"animatedBackgroundCoverView"));
}

static void AHFavIcon(UICollectionViewCell *cell) {
	AHState *st = objc_getAssociatedObject(cell, kState);
	UIButton *tf = AHGet(AHGet(cell, @"optionsBarView"), @"addToFavoriteButton");
	if (!st.fav) return;
	st.fav.hidden = !tf || tf.hidden;
	NSString *sym = AHFavOn(tf) ? @"checkmark" : @"plus";
	if (![st.favSym isEqualToString:sym]) {
		st.favSym = sym;
		UIButtonConfiguration *c = st.fav.configuration;
		c.image = [UIImage systemImageNamed:sym];
		st.fav.configuration = c;
	}
	st.fav.accessibilityLabel = tf.accessibilityLabel ?: AHTitle(tf);
}

static UIButton *AHCircle(NSString *sym, void (^tap)(void)) {
	UIButtonConfiguration *c = [UIButtonConfiguration glassButtonConfiguration];
	c.image = [UIImage systemImageNamed:sym];
	c.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold];
	c.baseForegroundColor = UIColor.whiteColor;
	c.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
	c.contentInsets = NSDirectionalEdgeInsetsZero;
	return [UIButton buttonWithConfiguration:c primaryAction:[UIAction actionWithHandler:^(UIAction *a) { tap(); }]];
}

static void AHVisibleButtons(UIView *v, NSMutableArray<UIButton *> *out) {
	for (UIView *s in v.subviews) {
		if (s.hidden) continue;
		if ([s isKindOfClass:UIButton.class]) [out addObject:(UIButton *)s];
		else AHVisibleButtons(s, out);
	}
}

static NSArray<UIMenuElement *> *AHOptions(UICollectionViewCell *cell) {
	UIView *opts = AHGet(cell, @"optionsBarView");
	UIButton *fav = AHGet(opts, @"addToFavoriteButton");
	NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
	AHVisibleButtons(opts, buttons);
	NSMutableArray *items = [NSMutableArray array];
	for (UIButton *b in buttons) {
		if (b == fav) continue;
		NSString *t = AHTitle(b);
		if (!t.length) continue;
		UIImage *img = [b imageForState:UIControlStateNormal] ?: b.configuration.image;
		__weak UIButton *wb = b;
		[items addObject:[UIAction actionWithTitle:t image:[img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] identifier:nil handler:^(UIAction *a) {
			[wb sendActionsForControlEvents:UIControlEventTouchUpInside];
		}]];
	}
	return items;
}

static UIImage *AHPlayImage(NSString *title, UIColor *fg) {
	UIImage *icon = [[UIImage systemImageNamed:@"play.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightBold]] imageWithTintColor:fg
	                                                                                                                                              renderingMode:UIImageRenderingModeAlwaysOriginal];
	NSAttributedString *t = [[NSAttributedString alloc] initWithString:title attributes:@{NSFontAttributeName : [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold], NSForegroundColorAttributeName : fg}];
	CGSize is = icon.size, ts = t.size;
	CGFloat gap = title.length ? 6 : 0, h = ceil(MAX(is.height, ts.height));
	UIImage *img = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(ceil(is.width + gap + ts.width), h)] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
		[icon drawInRect:CGRectMake(0, (h - is.height) / 2, is.width, is.height)];
		[t drawAtPoint:CGPointMake(is.width + gap, (h - ts.height) / 2)];
	}];
	return [img imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

static void AHButtons(UICollectionViewCell *cell, AHState *st) {
	UIView *bar = AHGet(cell, @"mediaBarView"), *box = bar.superview;
	UIButton *tp = AHGet(bar, @"playButton"), *ts = AHGet(bar, @"shuffleButton");
	if (!box) return;
	if (!st.row) {
		__weak UICollectionViewCell *wc = cell;
		st.row = [UIView new];
		st.shuffle = AHCircle(@"shuffle", ^{
			[(UIButton *)AHGet(AHGet(wc, @"mediaBarView"), @"shuffleButton") sendActionsForControlEvents:UIControlEventTouchUpInside];
		});
		st.fav = AHCircle(@"plus", ^{
			[(UIButton *)AHGet(AHGet(wc, @"optionsBarView"), @"addToFavoriteButton") sendActionsForControlEvents:UIControlEventTouchUpInside];
			for (NSNumber *t in @[ @0.3, @1, @2.5 ])
				dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(t.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ if (wc) AHFavIcon(wc); });
		});
		st.fav.menu = [UIMenu menuWithChildren:@[ [UIDeferredMenuElement elementWithUncachedProvider:^(void (^done)(NSArray<UIMenuElement *> *)) {
			done(wc ? AHOptions(wc) : @[]);
		}] ]];
		UIButtonConfiguration *c = [UIButtonConfiguration prominentGlassButtonConfiguration];
		c.image = [UIImage systemImageNamed:@"play.fill"];
		c.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightBold];
		c.imagePadding = 6;
		c.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
		c.baseBackgroundColor = [UIColor colorWithWhite:1 alpha:0.9];
		st.play = [UIButton buttonWithConfiguration:c primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
			[(UIButton *)AHGet(AHGet(wc, @"mediaBarView"), @"playButton") sendActionsForControlEvents:UIControlEventTouchUpInside];
		}]];
		st.play.tintColor = UIColor.whiteColor;
		__weak AHState *ws = st;
		st.play.configurationUpdateHandler = ^(UIButton *b) {
			UIColor *fg = ws.tone ?: UIColor.blackColor;
			UIButtonConfiguration *u = b.configuration;
			u.baseForegroundColor = fg;
			u.title = nil;
			u.image = AHPlayImage(ws.playTitle ?: @"", fg);
			b.configuration = u;
		};
		for (UIButton *b in @[ st.shuffle, st.play, st.fav ]) [st.row addSubview:b];
	}
	if (st.row.superview != box) [box addSubview:st.row];
	else [box bringSubviewToFront:st.row];
	BOOL own = tp && !tp.hidden;
	st.row.hidden = !own;
	bar.alpha = own ? 0 : 1;
	CGFloat side = 48, pill = 132, gap = 14, w = side * 2 + pill + gap * 2;
	st.row.frame = CGRectMake(round((box.bounds.size.width - w) / 2), round(CGRectGetMidY(bar.frame) - side / 2), w, side);
	st.shuffle.frame = CGRectMake(0, 0, side, side);
	st.play.frame = CGRectMake(side + gap, 0, pill, side);
	st.fav.frame = CGRectMake(w - side, 0, side, side);
	st.shuffle.hidden = !ts || ts.hidden;
	st.shuffle.accessibilityLabel = AHTitle(ts);
	NSString *title = AHTitle(tp) ?: AHL(@"Play");
	if (![st.playTitle isEqualToString:title] || (st.tone && ![st.play.configuration.baseForegroundColor isEqual:st.tone])) {
		st.playTitle = title;
		st.play.accessibilityLabel = title;
		[st.play setNeedsUpdateConfiguration];
	}
	AHFavIcon(cell);
}

static void AHFonts(UICollectionViewCell *cell) {
	UILabel *title = AHGet(cell, @"titleLabel"), *sub = AHGet(cell, @"subtitleLabel");
	UIFont *tf = [UIFont systemFontOfSize:22 weight:UIFontWeightBold], *sf = [UIFont systemFontOfSize:20 weight:UIFontWeightRegular];
	if (![title.font isEqual:tf]) title.font = tf;
	if (![sub.font isEqual:sf]) sub.font = sf;
}

static NSCache *gLogos;

static NSString *AHNorm(NSString *s) {
	NSString *f = [s.lowercaseString stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:nil];
	NSMutableString *o = [NSMutableString string];
	for (NSUInteger i = 0; i < f.length; i++) {
		unichar c = [f characterAtIndex:i];
		if ([NSCharacterSet.alphanumericCharacterSet characterIsMember:c]) [o appendFormat:@"%C", c];
	}
	return o;
}

static NSString *AHCut(NSString *s, NSString *pattern) {
	NSString *r = [s stringByReplacingOccurrencesOfString:pattern withString:@"" options:NSRegularExpressionSearch range:NSMakeRange(0, s.length)];
	r = [r stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
	return AHNorm(r).length >= 2 ? r : s;
}

static UIImage *AHLogoReady(NSData *d) {
	UIImage *img = d ? [UIImage imageWithData:d] : nil;
	CGImageRef cg = img.CGImage;
	if (!cg || img.size.width < 40) return nil;
	static const int S = 64;
	uint8_t *px = calloc(S * S, 4);
	CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
	CGContextRef ctx = CGBitmapContextCreate(px, S, S, 8, S * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
	CGColorSpaceRelease(cs);
	if (!ctx) return free(px), nil;
	CGContextDrawImage(ctx, CGRectMake(0, 0, S, S), cg);
	CGContextRelease(ctx);
	int corners = 0;
	for (int c = 0; c < 4; c++)
		if (px[((c / 2) * (S - 1) * S + (c % 2) * (S - 1)) * 4 + 3] > 128) corners++;
	double lum = 0, n = 0;
	for (int i = 0; i < S * S; i++) {
		uint8_t *p = px + i * 4;
		if (p[3] < 64) continue;
		lum += (0.2126 * p[0] + 0.7152 * p[1] + 0.0722 * p[2]) / p[3];
		n++;
	}
	free(px);
	if (corners == 4 || !n) return nil;
	return lum / n < 0.3 ? [img imageWithTintColor:UIColor.whiteColor renderingMode:UIImageRenderingModeAlwaysOriginal] : img;
}

static NSURL *AHLogoFile(NSString *key) {
	static NSURL *dir;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
		[NSFileManager.defaultManager removeItemAtURL:[caches URLByAppendingPathComponent:@"AlbumLogos"] error:NULL];
		dir = [caches URLByAppendingPathComponent:@"AlbumLogos2"];
		[NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:NULL];
	});
	NSData *k = [key dataUsingEncoding:NSUTF8StringEncoding];
	uint8_t h[CC_SHA256_DIGEST_LENGTH];
	CC_SHA256(k.bytes, (CC_LONG)k.length, h);
	NSMutableString *name = [NSMutableString string];
	for (int i = 0; i < 16; i++) [name appendFormat:@"%02x", h[i]];
	return [dir URLByAppendingPathComponent:name];
}

static void AHLogoSave(NSString *key, UIImage *img, NSData *d) {
	[gLogos setObject:img ?: NSNull.null forKey:key];
	[(img ? d : NSData.data) writeToURL:AHLogoFile(key) atomically:YES];
}

static void AHLogoAsk(NSString *album, NSString *artist, NSString *key, void (^done)(UIImage *), int tries);

static void AHLogoFetch(NSString *album, NSString *artist, NSString *key, void (^done)(UIImage *)) {
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
		NSURL *f = AHLogoFile(key);
		NSData *d = [NSData dataWithContentsOfURL:f];
		NSDate *at = [f resourceValuesForKeys:@[ NSURLContentModificationDateKey ] error:NULL][NSURLContentModificationDateKey];
		UIImage *img = d.length ? AHLogoReady(d) : nil;
		if (img || (d && !d.length && at && -at.timeIntervalSinceNow < 7 * 86400)) {
			[gLogos setObject:img ?: NSNull.null forKey:key];
			return done(img);
		}
		AHLogoAsk(album, artist, key, done, 0);
	});
}

static void AHCommons(NSArray<NSURLQueryItem *> *gen, void (^got)(NSDictionary *pages, NSString *err)) {
	NSURLComponents *u = [NSURLComponents componentsWithString:@"https://commons.wikimedia.org/w/api.php"];
	u.queryItems = [@[
		[NSURLQueryItem queryItemWithName:@"action" value:@"query"], [NSURLQueryItem queryItemWithName:@"format" value:@"json"],
		[NSURLQueryItem queryItemWithName:@"prop" value:@"imageinfo"], [NSURLQueryItem queryItemWithName:@"iiprop" value:@"url|mime|size"],
		[NSURLQueryItem queryItemWithName:@"iiurlwidth" value:@"1000"]
	] arrayByAddingObjectsFromArray:gen];
	u.percentEncodedQuery = [u.percentEncodedQuery stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
	[[NSURLSession.sharedSession dataTaskWithURL:u.URL completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
		NSInteger code = [r isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)r).statusCode : 0;
		NSDictionary *j = code == 200 && d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL] : nil;
		if (![j isKindOfClass:NSDictionary.class]) return got(nil, [NSString stringWithFormat:@"HTTP %ld", (long)code]);
		if (j[@"error"]) return got(nil, [j[@"error"] isKindOfClass:NSDictionary.class] ? [j[@"error"][@"code"] description] : @"error");
		NSDictionary *query = [j[@"query"] isKindOfClass:NSDictionary.class] ? j[@"query"] : nil;
		got([query[@"pages"] isKindOfClass:NSDictionary.class] ? query[@"pages"] : @{}, nil);
	}] resume];
}

static NSDictionary *AHLogoPick(NSDictionary *pages, NSString *want, NSString **file) {
	NSDictionary *best = nil;
	NSInteger bestRank = NSIntegerMax;
	for (NSDictionary *p in pages.allValues) {
		NSArray *infos = [p isKindOfClass:NSDictionary.class] ? p[@"imageinfo"] : nil;
		NSDictionary *ii = [infos isKindOfClass:NSArray.class] ? infos.firstObject : nil;
		NSString *title = p[@"title"], *mime = ii[@"mime"];
		if (![ii isKindOfClass:NSDictionary.class] || ![title isKindOfClass:NSString.class] || ![mime isKindOfClass:NSString.class]) continue;
		if (![@[ @"image/png", @"image/svg+xml", @"image/gif", @"image/webp" ] containsObject:mime]) continue;
		NSString *name = [title hasPrefix:@"File:"] ? [title substringFromIndex:5].stringByDeletingPathExtension : title, *low = name.lowercaseString;
		if (![AHNorm(name) containsString:want]) continue;
		if (![low containsString:@"logo"] && ![low containsString:@"title"] && ![low containsString:@"wordmark"] && ![low containsString:@"text"] && ![low containsString:@"lettering"])
			continue;
		BOOL sharp = [mime isEqualToString:@"image/svg+xml"] || [ii[@"width"] integerValue] >= 600;
		NSInteger rank = [p[@"index"] integerValue] + (sharp ? 0 : 1000);
		if (rank < bestRank) bestRank = rank, best = ii, *file = name;
	}
	NSString *src = [best[@"thumburl"] isKindOfClass:NSString.class] ? best[@"thumburl"] : best[@"url"];
	return [src isKindOfClass:NSString.class] && [NSURL URLWithString:src] ? best : nil;
}

static void AHLogoLoad(NSString *album, NSString *key, NSDictionary *best, NSString *file, void (^done)(UIImage *)) {
	NSString *src = [best[@"thumburl"] isKindOfClass:NSString.class] ? best[@"thumburl"] : best[@"url"];
	[[NSURLSession.sharedSession dataTaskWithURL:[NSURL URLWithString:src] completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
		UIImage *img = AHLogoReady(d);
		AHLog(@"logo for %@: %@ %@", album, file, img ? NSStringFromCGSize(img.size) : @"unusable");
		if (img || d) AHLogoSave(key, img, d);
		done(img);
	}] resume];
}

static void AHLogoAsk(NSString *album, NSString *artist, NSString *key, void (^done)(UIImage *), int tries) {
	NSString *q = [NSString stringWithFormat:@"%@ %@ logo", album, artist], *want = AHNorm(album);
	q = [[q stringByReplacingOccurrencesOfString:@"\"" withString:@" "] stringByReplacingOccurrencesOfString:@" -" withString:@" "];
	AHCommons(@[
		[NSURLQueryItem queryItemWithName:@"generator" value:@"search"], [NSURLQueryItem queryItemWithName:@"gsrnamespace" value:@"6"],
		[NSURLQueryItem queryItemWithName:@"gsrlimit" value:@"10"], [NSURLQueryItem queryItemWithName:@"gsrsearch" value:q]
	], ^(NSDictionary *pages, NSString *err) {
		NSString *file;
		NSDictionary *best = AHLogoPick(pages, want, &file);
		if (best) return AHLogoLoad(album, key, best, file, done);
		if (!err) {
			AHLog(@"logo for %@: none", album);
			AHLogoSave(key, nil, nil);
			return done(nil);
		}
		AHLog(@"logo for %@: %@, try %d", album, err, tries + 1);
		void (^later)(void) = ^{
			if (tries >= 4) return done(nil);
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((2 << tries) * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
				AHLogoAsk(album, artist, key, done, tries + 1);
			});
		};
		if (tries || artist.length < 2) return later();
		AHCommons(@[
			[NSURLQueryItem queryItemWithName:@"generator" value:@"prefixsearch"], [NSURLQueryItem queryItemWithName:@"gpsnamespace" value:@"6"],
			[NSURLQueryItem queryItemWithName:@"gpslimit" value:@"50"], [NSURLQueryItem queryItemWithName:@"gpssearch" value:artist]
		], ^(NSDictionary *pages, NSString *err) {
			NSString *file;
			NSDictionary *best = AHLogoPick(pages, want, &file);
			if (!best) return later();
			AHLog(@"logo for %@: by artist name", album);
			AHLogoLoad(album, key, best, file, done);
		});
	});
}

static void AHLogoShow(UICollectionViewCell *cell, AHState *st, UIImage *img) {
	UILabel *title = AHGet(cell, @"titleLabel");
	if (!title || img.size.height < 1) return;
	UIImageView *v = [[UIImageView alloc] initWithImage:img];
	v.contentMode = UIViewContentModeScaleAspectFit;
	v.translatesAutoresizingMaskIntoConstraints = NO;
	v.isAccessibilityElement = YES;
	v.accessibilityLabel = title.text;
	v.accessibilityTraits = UIAccessibilityTraitHeader;
	v.layer.shadowColor = UIColor.blackColor.CGColor;
	v.layer.shadowOpacity = 0.25;
	v.layer.shadowRadius = 8;
	v.layer.shadowOffset = CGSizeZero;
	[cell.contentView addSubview:v];
	st.logoAspect = img.size.width / img.size.height;
	st.logoW = [v.widthAnchor constraintEqualToConstant:0];
	[NSLayoutConstraint activateConstraints:@[
		st.logoW, [v.heightAnchor constraintEqualToAnchor:v.widthAnchor multiplier:1 / st.logoAspect], [v.centerXAnchor constraintEqualToAnchor:cell.contentView.centerXAnchor],
		[v.bottomAnchor constraintEqualToAnchor:title.bottomAnchor]
	]];
	st.logo = v;
	v.alpha = 0;
	[cell setNeedsLayout];
	[UIView animateWithDuration:0.3 animations:^{
		v.alpha = 1;
		title.alpha = 0;
	}];
}

static void AHLogo(UICollectionViewCell *cell, AHState *st, CGFloat W) {
	UILabel *title = AHGet(cell, @"titleLabel");
	id on = [NSUserDefaults.standardUserDefaults objectForKey:@"ah.logo"];
	NSString *album = title.text, *artist = ((UILabel *)AHGet(cell, @"subtitleLabel")).text ?: @"";
	NSString *key = (on && ![on boolValue]) || !album.length ? nil : [NSString stringWithFormat:@"%@\n%@", album, artist];
	if (st.logoKey != key && ![st.logoKey isEqualToString:key]) {
		st.logoKey = key;
		[st.logo removeFromSuperview];
		st.logo = nil;
		title.alpha = 1;
		album = AHCut(AHCut(album ?: @"", @"(\\s*[\\(\\[][^\\(\\)\\[\\]]*[\\)\\]])+\\s*$"), @"\\s+-\\s+.*$");
		artist = AHCut(artist, @"(,|&| feat\\.? | x |/).*$");
		id hit = key ? [gLogos objectForKey:key] : nil;
		if ([hit isKindOfClass:UIImage.class]) AHLogoShow(cell, st, hit);
		else if (key && !hit && AHNorm(album).length >= 2) {
			__weak UICollectionViewCell *wc = cell;
			AHLogoFetch(album, artist, key, ^(UIImage *img) {
				dispatch_async(dispatch_get_main_queue(), ^{
					AHState *s = wc ? objc_getAssociatedObject(wc, kState) : nil;
					if (img && [s.logoKey isEqualToString:key] && !s.logo) AHLogoShow(wc, s, img);
				});
			});
		}
	}
	if (!st.logo) return;
	CGFloat w = round(MIN(W * 0.8, W * 0.22 * st.logoAspect));
	if (st.logoW.constant != w) st.logoW.constant = w;
	if (title.alpha > 0) title.alpha = 0;
	if (cell.contentView.subviews.lastObject != st.logo) [cell.contentView bringSubviewToFront:st.logo];
}

static void AHPaint(UICollectionViewCell *cell, AHState *st) {
	UICollectionView *col = (UICollectionView *)cell.superview;
	if (!st.tone || ![col isKindOfClass:UICollectionView.class]) return;
	UIColor *light = AHLight(st.tone);
	UILabel *sub = AHGet(cell, @"subtitleLabel");
	sub.textColor = light;
	((UIView *)AHGet(cell, @"forwardArrowImageView")).tintColor = light;
	if (![col.backgroundColor isEqual:st.tone]) {
		col.backgroundColor = st.tone;
		col.backgroundView.hidden = YES;
		AHScene(cell).view.backgroundColor = st.tone;
		objc_setAssociatedObject(col, kTone, st.tone, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		for (UIView *v in col.subviews)
			if (v != cell && [v isKindOfClass:UICollectionReusableView.class]) AHClearDark(v, 3);
	}
}

static const void *kFrame = &kFrame;

static UIColor *AHFrameColor(AVPlayerItem *item) {
	AVPlayerItemVideoOutput *out = objc_getAssociatedObject(item, kFrame);
	if (!out) {
		out = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:@{ (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA) }];
		[item addOutput:out];
		objc_setAssociatedObject(item, kFrame, out, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	}
	CVPixelBufferRef buf = [out copyPixelBufferForItemTime:item.currentTime itemTimeForDisplay:NULL];
	if (!buf) return nil;
	CVPixelBufferLockBaseAddress(buf, kCVPixelBufferLock_ReadOnly);
	size_t w = CVPixelBufferGetWidth(buf), h = CVPixelBufferGetHeight(buf), row = CVPixelBufferGetBytesPerRow(buf);
	const uint8_t *base = CVPixelBufferGetBaseAddress(buf);
	double rgb[3];
	BOOL ok = base && AHPickTone(base, w, h, row, 1, rgb);
	CVPixelBufferUnlockBaseAddress(buf, kCVPixelBufferLock_ReadOnly);
	CVPixelBufferRelease(buf);
	[item removeOutput:out];
	objc_setAssociatedObject(item, kFrame, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	return ok ? [UIColor colorWithRed:rgb[0] green:rgb[1] blue:rgb[2] alpha:1] : nil;
}

static NSString *AHToneFile(void) {
	return [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"PerigeeAlbumTones.plist"];
}

static NSMutableDictionary *AHToneStore(void) {
	static NSMutableDictionary *store;
	if (!store) store = [NSMutableDictionary dictionaryWithContentsOfFile:AHToneFile()] ?: [NSMutableDictionary dictionary];
	return store;
}

static NSString *AHAlbumId(UIView *cell) {
	for (UIResponder *r = cell; r; r = r.nextResponder)
		if ([r isKindOfClass:gScene]) {
			id aid = [r respondsToSelector:@selector(albumId)] ? [r valueForKey:@"albumId"] : nil;
			return [aid isKindOfClass:NSNumber.class] ? [aid stringValue] : nil;
		}
	return nil;
}

static void AHSetTone(UICollectionViewCell *cell, AHState *st, UIColor *tone, int level) {
	CGFloat r, g, b, a;
	if (!tone || level < st.toneLevel || ![tone getRed:&r green:&g blue:&b alpha:&a]) return;
	st.toneLevel = level;
	st.tone = tone;
	AHButtons(cell, st);
	if (!st.albumId) return;
	NSMutableDictionary *store = AHToneStore();
	NSArray *e = @[ [NSString stringWithFormat:@"%02x%02x%02x", (int)lround(r * 255), (int)lround(g * 255), (int)lround(b * 255)], @(level) ];
	if ([store[st.albumId] isEqual:e]) return;
	if (store.count > 3000) [store removeAllObjects];
	store[st.albumId] = e;
	NSDictionary *copy = [store copy];
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [copy writeToFile:AHToneFile() atomically:YES]; });
}

static UIColor *AHHexColor(NSString *hex) {
	unsigned long long v = 0;
	if (![hex isKindOfClass:NSString.class] || hex.length != 6 || ![[NSScanner scannerWithString:hex] scanHexLongLong:&v]) return nil;
	return [UIColor colorWithRed:(v >> 16 & 255) / 255.0 green:(v >> 8 & 255) / 255.0 blue:(v & 255) / 255.0 alpha:1];
}

static void AHPollTone(UICollectionViewCell *cell, int tries) {
	AHState *st = objc_getAssociatedObject(cell, kState);
	if (!st || st.toneLevel >= 2 || !cell.window) { st.polling = NO; return; }
	UIColor *tone = nil;
	for (NSString *k in @[ @"animatedCoverView", @"coverImageView" ]) {
		UIView *host = AHGet(cell, k);
		AVPlayerLayer *pl = host && !host.hidden ? AHVideoLayer(host.layer) : nil;
		if (pl && (tone = AHFrameColor(pl.player.currentItem))) break;
	}
	if (!tone) {
		if (tries >= 40) { st.polling = NO, st.polled = YES; return; }
		__weak UICollectionViewCell *wc = cell;
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
			if (wc) AHPollTone(wc, tries + 1);
		});
		return;
	}
	static int n;
	if (n++ < 6) AHLog(@"tone from video frame after %.2f s", tries * 0.25);
	st.polling = NO;
	AHSetTone(cell, st, tone, 2);
	[cell setNeedsLayout];
}

static void AHTone(UICollectionViewCell *cell, AHState *st) {
	if (!st.albumId && (st.albumId = AHAlbumId(cell))) {
		NSArray *saved = AHToneStore()[st.albumId];
		UIColor *c = [saved isKindOfClass:NSArray.class] && saved.count == 2 ? AHHexColor(saved[0]) : nil;
		if (c) AHSetTone(cell, st, c, [saved[1] intValue]);
	}
	NSString *hex = objc_getAssociatedObject(cell, kApple);
	if (hex && ![st.appleHex isEqual:hex]) {
		st.appleHex = hex;
		AHSetTone(cell, st, AHHexTone(hex), 3);
	}
	if (st.toneLevel >= 2) return;
	if (!st.polling && !st.polled) {
		st.polling = YES;
		AHPollTone(cell, 0);
	}
	UIImage *img = ((UIImageView *)AHGet(cell, @"coverImageView")).image;
	if (!img || img == st.toneOf) return;
	st.toneOf = img;
	AHSetTone(cell, st, AHToneOf(img), 1);
}

static void AHDiag(UICollectionViewCell *cell, UICollectionView *col, NSString *when) {
	NSLayoutConstraint *h = AHGet(cell, @"coverImageHeightConstraint"), *top = AHGet(cell, @"coverImageViewTopConstraint"), *ch = AHGet(cell, @"cellHeightConstraint");
	UIView *cover = AHGet(cell, @"coverImageView"), *bar = AHGet(cell, @"mediaBarView");
	NSMutableArray *rows = [NSMutableArray array];
	for (UIView *v in ((UIStackView *)AHGet(cell, @"textStackView")).arrangedSubviews)
		[rows addObject:[NSString stringWithFormat:@"%@%@", NSStringFromClass(v.class), v.hidden ? @" hidden" : NSStringFromCGRect(v.frame)]];
	AHLog(@"%@: cell %@, cover %@ (h %.0f top %.0f), cellHeight %.0f@%.0f, bar %@, inset %@ adjusted %@ behavior %ld, layout %@, text %@",
	      when, NSStringFromCGRect(cell.frame), NSStringFromCGRect(cover.frame), h.constant, top.constant, ch.constant, ch.priority,
	      NSStringFromCGRect(bar.frame), NSStringFromUIEdgeInsets(col.contentInset), NSStringFromUIEdgeInsets(col.adjustedContentInset),
	      (long)col.contentInsetAdjustmentBehavior, NSStringFromClass(col.collectionViewLayout.class), [rows componentsJoinedByString:@" | "]);
}

static BOOL AHFreeHeight(UICollectionViewCell *cell) {
	NSLayoutConstraint *h = AHGet(cell, @"cellHeightConstraint");
	if (!h.active) return NO;
	static int n;
	if (n++ < 4) AHLog(@"cellHeight %.0f on, turning off", h.constant);
	h.active = NO;
	return YES;
}

static void AHFindGradients(UIView *v, int depth, NSHashTable *out) {
	for (UIView *s in v.subviews) {
		if ([s isKindOfClass:gGradient]) [out addObject:s];
		else if (depth > 0 && ![s isKindOfClass:UICollectionViewCell.class]) AHFindGradients(s, depth - 1, out);
	}
}

static void AHTopViews(UIView *v, UIWindow *w, int depth, NSMutableArray *out) {
	for (UIView *s in v.subviews) {
		if (s.hidden || s.alpha < 0.01 || [s isKindOfClass:UICollectionViewCell.class] || out.count >= 20) continue;
		CGRect r = [s convertRect:s.bounds toView:w];
		if (r.origin.y <= 1 && r.size.height >= 40 && r.size.height <= 200 && r.size.width >= 300)
			[out addObject:[NSString stringWithFormat:@"%@ %@ in %@", s.class, NSStringFromCGRect(r), v.class]];
		if (depth > 0) AHTopViews(s, w, depth - 1, out);
	}
}

static NSHashTable *AHGradients(UIViewController *scene, UICollectionView *col) {
	NSHashTable *t = objc_getAssociatedObject(scene, kGrad);
	if (t.count || !col.window) return t;
	t = [NSHashTable weakObjectsHashTable];
	AHFindGradients(col, 0, t);
	AHFindGradients(scene.view, 2, t);
	AHFindGradients(scene.view.superview, 0, t);
	objc_setAssociatedObject(scene, kGrad, t, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	static int logs;
	if (logs++ < 3) {
		NSMutableArray *found = [NSMutableArray array], *top = [NSMutableArray array];
		for (UIView *g in t) [found addObject:[NSString stringWithFormat:@"%@ in %@", NSStringFromCGRect(g.frame), g.superview.class]];
		AHTopViews(col.window, col.window, 10, top);
		AHLog(@"gradients: %@; view %@ col %@; top: %@", found.count ? [found componentsJoinedByString:@", "] : @"none", scene.view.class, col == scene.view ? @"is view" : @"inside",
		      [top componentsJoinedByString:@" | "]);
	}
	return t;
}

static void AHVeil(UIView *v, CGFloat p) {
	if (!v) return;
	CALayer *m = v.layer.mask;
	if (!m || m.name.length == 0) {
		m = [CALayer layer];
		m.name = @"ah";
		m.backgroundColor = UIColor.blackColor.CGColor;
		m.frame = CGRectMake(-2000, -2000, 4000, 4000);
		v.layer.mask = m;
	}
	if (fabs(m.opacity - p) < 0.005) return;
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	m.opacity = p;
	[CATransaction commit];
}

static void AHChrome(UIViewController *scene, UICollectionView *col) {
	if (!scene || !col) return;
	CGFloat scrolled = col.contentOffset.y + col.adjustedContentInset.top, nav = scene.view.safeAreaInsets.top ?: 100;
	CGFloat p = MIN(1, MAX(0, (scrolled - (col.bounds.size.width - nav - 140)) / 100));
	if (!col.topEdgeEffect.hidden) col.topEdgeEffect.hidden = YES;
	for (UIView *v in AHGradients(scene, col)) AHVeil(v, p);
	UIView *tv = scene.navigationItem.titleView;
	static int titles;
	if (titles < 2 && tv.window) titles++, AHLog(@"title view %@ alpha %.2f", tv.class, tv.alpha);
	AHVeil(tv, p);
}

static CGFloat AHFit(UICollectionViewCell *cell, CGFloat W) {
	NSLayoutConstraint *h = AHGet(cell, @"coverImageHeightConstraint"), *top = AHGet(cell, @"coverImageViewTopConstraint");
	CGFloat kh = h.constant, kt = top.constant;
	h.constant = W;
	top.constant = 0;
	CGFloat r = [cell systemLayoutSizeFittingSize:CGSizeMake(W, UILayoutFittingCompressedSize.height) withHorizontalFittingPriority:UILayoutPriorityRequired verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height;
	h.constant = kh;
	top.constant = kt;
	return r;
}

static void AHAsk(UICollectionViewCell *cell) {
	AHState *st = objc_getAssociatedObject(cell, kState);
	UICollectionView *col = (UICollectionView *)cell.superview;
	NSIndexPath *ip = [col isKindOfClass:UICollectionView.class] ? [col indexPathForCell:cell] : nil;
	UICollectionViewLayout *lay = col.collectionViewLayout;
	UICollectionViewLayoutAttributes *o = ip ? [lay layoutAttributesForItemAtIndexPath:ip] : nil;
	if (!o || st.want < 100 || fabs(o.size.height - st.want) <= 1) return;
	UICollectionViewLayoutAttributes *p = [o copy];
	p.size = CGSizeMake(o.size.width, st.want);
	BOOL takes = [lay shouldInvalidateLayoutForPreferredLayoutAttributes:p withOriginalAttributes:o];
	static int asks;
	if (asks++ < 40) AHLog(@"slot %.1f, want %.1f, layout %@", o.size.height, st.want, takes ? @"takes it" : @"refuses");
	if (takes) [lay invalidateLayoutWithContext:[lay invalidationContextForPreferredLayoutAttributes:p withOriginalAttributes:o]];
}

static void AHLayout(UICollectionViewCell *cell) {
	UICollectionView *col = (UICollectionView *)cell.superview;
	CGFloat W = cell.contentView.bounds.size.width;
	if (![col isKindOfClass:UICollectionView.class] || W < 200) return;
	AHState *st = objc_getAssociatedObject(cell, kState);
	if (!st) {
		st = [AHState new];
		objc_setAssociatedObject(cell, kState, st, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		AHDiag(cell, col, @"before");
	}
	BOOL moved = NO;
	if (!st.fixed) {
		AHFix(cell);
		st.fixed = moved = YES;
	}
	NSLayoutConstraint *h = AHGet(cell, @"coverImageHeightConstraint"), *top = AHGet(cell, @"coverImageViewTopConstraint");
	CGFloat wantTop = MIN(0, -col.adjustedContentInset.top - CGRectGetMinY(cell.frame));
	BOOL shifted = NO;
	st.pull = MAX(0, -col.contentOffset.y);
	if (h && fabs(h.constant - W - st.pull) > 0.5) h.constant = W + st.pull, shifted = YES;
	if (top && fabs(top.constant - wantTop) > 0.5) top.constant = wantTop, shifted = YES;
	if (AHFreeHeight(cell)) moved = YES;
	AHFonts(cell);
	AHLogo(cell, st, W);
	if (moved) [cell invalidateIntrinsicContentSize];
	if (st.pull < 1) {
		CGFloat H = cell.bounds.size.height;
		if (!moved && fabs(H - st.want) > 1 && fabs(H - st.asked) > 1) st.want = AHFit(cell, W);
		if (st.want > 100 && fabs(H - st.want) > 1 && fabs(H - st.asked) > 1) {
			st.asked = H;
			__weak UICollectionViewCell *wc = cell;
			dispatch_async(dispatch_get_main_queue(), ^{
				if (wc) AHAsk(wc);
			});
		} else if (fabs(H - st.want) <= 1) st.asked = 0;
	}
	[cell.contentView layoutIfNeeded];
	if (!moved && !shifted && !st.logged) {
		st.logged = YES;
		AHDiag(cell, col, @"after");
	}
	static int heights;
	if (fabs(cell.bounds.size.height - st.lastHeight) > 1 && heights++ < 8) {
		st.lastHeight = cell.bounds.size.height;
		AHLog(@"height %.1f at offset %.1f, cover %@, text %@, bar %@", st.lastHeight, col.contentOffset.y, NSStringFromCGRect(((UIView *)AHGet(cell, @"coverImageView")).frame),
		      NSStringFromCGRect(((UIView *)AHGet(cell, @"textStackView")).frame), NSStringFromCGRect(((UIView *)AHGet(cell, @"mediaBarView")).superview.frame));
	}
	AHHide(cell);
	AHStyleCover(cell, st);
	AHTone(cell, st);
	AHButtons(cell, st);
	AHPaint(cell, st);
	AHChrome(AHScene(cell), col);
}

static void AHScrolled(UICollectionViewCell *cell, UIScrollView *sv) {
	NSLayoutConstraint *h = AHGet(cell, @"coverImageHeightConstraint");
	CGFloat W = cell.bounds.size.width, pull = MAX(0, -sv.contentOffset.y);
	if (h && W > 200 && fabs(h.constant - W - pull) > 0.5) h.constant = W + pull;
	AHHide(cell);
	AHMasks(cell);
}

static void (*orig_cellLayout)(UICollectionViewCell *, SEL);
static void hook_cellLayout(UICollectionViewCell *self, SEL _cmd) {
	orig_cellLayout(self, _cmd);
	AHLayout(self);
}

static void (*orig_scroll)(id, SEL, UIScrollView *);
static void hook_scroll(UIViewController *self, SEL _cmd, UIScrollView *sv) {
	BOOL ours = [sv isKindOfClass:UICollectionView.class] && objc_getAssociatedObject(sv, kTone);
	if (ours && gMaxOffset > 0) *(double *)((char *)(__bridge void *)self + gMaxOffset) = 0;
	orig_scroll(self, _cmd, sv);
	if (!ours) return;
	AHChrome(self, (UICollectionView *)sv);
	for (UICollectionViewCell *c in ((UICollectionView *)sv).visibleCells)
		if ([c isKindOfClass:gCell] && objc_getAssociatedObject(c, kState)) {
			if (AHFreeHeight(c)) [c invalidateIntrinsicContentSize];
			return AHScrolled(c, sv);
		}
}

static UICollectionViewLayoutAttributes *(*orig_pref)(UICollectionViewCell *, SEL, UICollectionViewLayoutAttributes *);
static UICollectionViewLayoutAttributes *hook_pref(UICollectionViewCell *self, SEL _cmd, UICollectionViewLayoutAttributes *a) {
	UICollectionViewLayoutAttributes *r = orig_pref(self, _cmd, a);
	AHState *st = objc_getAssociatedObject(self, kState);
	CGFloat W = a.size.width;
	if (!st.fixed || W < 200) return r;
	CGFloat was = r.size.height;
	st.want = AHFit(self, W);
	r.size = CGSizeMake(r.size.width, st.want);
	static int fits;
	if (fits++ < 40) AHLog(@"asked: slot %.1f, TIDAL fit %.1f, ours %.1f", a.size.height, was, st.want);
	return r;
}

static void (*orig_stretch)(UICollectionViewCell *, SEL, CGRect, CGFloat);
static void hook_stretch(UICollectionViewCell *self, SEL _cmd, CGRect frame, CGFloat y) {
	orig_stretch(self, _cmd, frame, y);
	AHState *st = objc_getAssociatedObject(self, kState);
	NSLayoutConstraint *h = st ? AHGet(self, @"coverImageHeightConstraint") : nil;
	CGFloat W = self.bounds.size.width;
	st.pull = MAX(0, -y);
	if (h && W > 0 && fabs(h.constant - W - st.pull) > 0.5) h.constant = W + st.pull;
}

static const void *kLine = &kLine;

static void AHPlaceLine(UICollectionViewCell *cell) {
	UIView *line = objc_getAssociatedObject(cell, kLine);
	if (!line || line.hidden) return;
	CGFloat x = CGFLOAT_MAX;
	NSCharacterSet *notDigit = NSCharacterSet.decimalDigitCharacterSet.invertedSet;
	NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:cell.contentView];
	while (q.count) {
		UIView *v = q.lastObject;
		[q removeLastObject];
		if (v.hidden) continue;
		if (![v isKindOfClass:UILabel.class]) { [q addObjectsFromArray:v.subviews]; continue; }
		NSString *t = ((UILabel *)v).text;
		if (t.length && [t rangeOfCharacterFromSet:notDigit].location != NSNotFound) x = MIN(x, [v convertRect:v.bounds toView:cell].origin.x);
	}
	CGFloat W = cell.bounds.size.width, h = 1 / MAX(cell.traitCollection.displayScale, 1);
	if (x == CGFLOAT_MAX || x > W / 2) x = 16;
	line.frame = CGRectMake(x, cell.bounds.size.height - h, W - x - 20, h);
	[cell bringSubviewToFront:line];
}

static void (*orig_rowLayout)(UICollectionViewCell *, SEL);
static void hook_rowLayout(UICollectionViewCell *self, SEL _cmd) {
	orig_rowLayout(self, _cmd);
	AHPlaceLine(self);
}

static void (*orig_willDisplay)(id, SEL, UICollectionView *, UICollectionViewCell *, NSIndexPath *);
static void hook_willDisplay(id self, SEL _cmd, UICollectionView *cv, UICollectionViewCell *cell, NSIndexPath *ip) {
	orig_willDisplay(self, _cmd, cv, cell, ip);
	if (objc_getAssociatedObject(cv, kTone) && ![cell isKindOfClass:gCell]) {
		AHClearDark(cell, 3);
		cell.selectedBackgroundView = nil;
		if (!cell.highlighted) cell.backgroundColor = UIColor.clearColor;
		if (gRow && [cell isKindOfClass:gRow]) {
			UIView *line = objc_getAssociatedObject(cell, kLine);
			if (!line) {
				line = [UIView new];
				line.userInteractionEnabled = NO;
				line.backgroundColor = [UIColor colorWithWhite:1 alpha:0.16];
				[cell addSubview:line];
				objc_setAssociatedObject(cell, kLine, line, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
			}
			line.hidden = ip.item + 1 >= [cv numberOfItemsInSection:ip.section];
			AHPlaceLine(cell);
		} else {
			static NSMutableSet *seen;
			if (!seen) seen = [NSMutableSet new];
			NSString *cn = NSStringFromClass(cell.class);
			if (![seen containsObject:cn] && seen.count < 12) {
				[seen addObject:cn];
				AHLog(@"row without line: %@", cn);
			}
		}
	}
}

static void (*orig_unhighlight)(id, SEL, UICollectionView *, NSIndexPath *);
static void AHPress(UICollectionView *cv, NSIndexPath *ip, BOOL on) {
	UICollectionViewCell *cell = [cv cellForItemAtIndexPath:ip];
	if (!cell || !objc_getAssociatedObject(cv, kTone) || [cell isKindOfClass:gCell]) return;
	AHClearDark(cell, 3);
	UIColor *c = on ? [UIColor colorWithWhite:1 alpha:0.08] : UIColor.clearColor;
	if (on) cell.backgroundColor = c;
	else [UIView animateWithDuration:0.25 animations:^{ cell.backgroundColor = c; }];
}

static void hook_unhighlight(id self, SEL _cmd, UICollectionView *cv, NSIndexPath *ip) {
	orig_unhighlight(self, _cmd, cv, ip);
	AHPress(cv, ip, NO);
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		UICollectionViewCell *cell = [cv cellForItemAtIndexPath:ip];
		if (cell && !cell.highlighted) AHPress(cv, ip, NO);
	});
}

static void (*orig_highlight)(id, SEL, UICollectionView *, NSIndexPath *);
static void hook_highlight(id self, SEL _cmd, UICollectionView *cv, NSIndexPath *ip) {
	orig_highlight(self, _cmd, cv, ip);
	AHPress(cv, ip, YES);
}

static UICollectionReusableView *(*orig_supplementary)(id, SEL, UICollectionView *, NSString *, NSIndexPath *);
static UICollectionReusableView *hook_supplementary(id self, SEL _cmd, UICollectionView *cv, NSString *kind, NSIndexPath *ip) {
	UICollectionReusableView *v = orig_supplementary(self, _cmd, cv, kind, ip);
	if (objc_getAssociatedObject(cv, kTone)) AHClearDark(v, 3);
	return v;
}

static void (*orig_setImage)(UIImageView *, SEL, UIImage *);
static void hook_setImage(UIImageView *self, SEL _cmd, UIImage *img) {
	orig_setImage(self, _cmd, img);
	UIView *v = self.superview;
	for (int i = 0; v && i < 3; i++, v = v.superview)
		if ([v isKindOfClass:gCell]) {
			AHState *st = objc_getAssociatedObject(v, kState);
			if (st) {
				AHTone((UICollectionViewCell *)v, st);
				AHPaint((UICollectionViewCell *)v, st);
			}
			return;
		}
}

#ifndef TT_BUILD
#define TT_BUILD @"dev"
#endif

static const void *kSnow = &kSnow;

static BOOL AHXmasDay(void) {
	NSDateComponents *d = [NSCalendar.currentCalendar components:NSCalendarUnitMonth | NSCalendarUnitDay fromDate:NSDate.date];
	return d.month == 12 && (d.day == 24 || d.day == 25);
}

static BOOL AHXmasShown(void) { return AHXmasDay() || [TT_BUILD hasPrefix:@"dev"]; }

static BOOL AHXmasOn(void) {
	id on = [NSUserDefaults.standardUserDefaults objectForKey:@"ah.xmas"];
	return AHXmasShown() && (on ? [on boolValue] : AHXmasDay());
}

static CGImageRef AHFlake(BOOL soft) {
	static UIImage *imgs[2];
	if (!imgs[soft]) {
		UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat preferredFormat];
		f.scale = 1;
		imgs[soft] = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(32, 32) format:f] imageWithActions:^(UIGraphicsImageRendererContext *c) {
			CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
			CGFloat comps[] = { 1, 1, 1, soft ? 0.9 : 1, 1, 1, 1, soft ? 0.55 : 0.9, 1, 1, 1, 0 };
			CGFloat locs[] = { 0, soft ? 0.45 : 0.55, 1 };
			CGGradientRef g = CGGradientCreateWithColorComponents(cs, comps, locs, 3);
			CGContextDrawRadialGradient(c.CGContext, g, CGPointMake(16, 16), 0, CGPointMake(16, 16), 16, 0);
			CGGradientRelease(g);
			CGColorSpaceRelease(cs);
		}];
	}
	return imgs[soft].CGImage;
}

static const float kSpeed[] = { 13, 25, 44 };

static CAEmitterLayer *AHFall(int d, CGSize s) {
	static const float scale[] = { 0.07, 0.14, 0.32 }, rate[] = { 0.0035, 0.0028, 0.0006 }, sway[] = { 10, 18, 28 }, period[] = { 11, 8, 6 };
	static const float tint[][4] = { { 0.81, 0.88, 0.95, 0.5 }, { 0.92, 0.95, 0.98, 0.78 }, { 1, 1, 1, 0.42 } };
	CAEmitterCell *c = [CAEmitterCell emitterCell];
	c.contents = (__bridge id)AHFlake(d == 2);
	c.birthRate = rate[d] * s.width;
	c.velocity = kSpeed[d];
	c.velocityRange = kSpeed[d] * 0.25;
	c.lifetime = (s.height + 80) / (kSpeed[d] * 0.7);
	c.emissionLongitude = M_PI;
	c.emissionRange = 0.2;
	c.scale = scale[d];
	c.scaleRange = scale[d] * 0.4;
	c.color = [UIColor colorWithRed:tint[d][0] green:tint[d][1] blue:tint[d][2] alpha:tint[d][3]].CGColor;
	c.alphaRange = 0.15;
	CAEmitterLayer *e = [CAEmitterLayer layer];
	e.frame = CGRectMake(-sway[d] * 2, 0, s.width + sway[d] * 4, s.height);
	e.emitterShape = kCAEmitterLayerLine;
	e.emitterPosition = CGPointMake(e.bounds.size.width / 2, -20);
	e.emitterSize = CGSizeMake(e.bounds.size.width, 1);
	e.seed = arc4random();
	e.beginTime = CACurrentMediaTime();
	e.emitterCells = @[ c ];
	CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"transform.translation.x"];
	a.fromValue = @(-sway[d]);
	a.toValue = @(sway[d]);
	a.duration = period[d];
	a.autoreverses = YES;
	a.repeatCount = HUGE_VALF;
	a.timeOffset = drand48() * period[d];
	a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
	a.removedOnCompletion = NO;
	[e addAnimation:a forKey:@"sway"];
	return e;
}

static CGPathRef AHDriftPath(const double *ys, int n, CGFloat w, CGFloat h, double g) {
	UIBezierPath *p = [UIBezierPath bezierPath];
	[p moveToPoint:CGPointMake(0, h)];
	for (int i = 0; i < n; i++) [p addLineToPoint:CGPointMake(i * 4, h * (1 - fmax(0, ys[i] - (1 - g) * 0.75)))];
	[p addLineToPoint:CGPointMake((n - 1) * 4, h)];
	[p closePath];
	return p.CGPath;
}

static CALayer *AHDrift(CGSize s, CGFloat bottom, BOOL still) {
	CGFloat h = bottom > 0 ? 30 : 12, w = s.width;
	double ph[3] = { drand48() * 2 * M_PI, drand48() * 2 * M_PI, drand48() * 2 * M_PI };
	int n = (int)(w / 4) + 3;
	double ys[n];
	for (int i = 0; i < n; i++) {
		double t = i * 4 / w, u = 2 * M_PI * t;
		ys[i] = fmin(1, fmax(0.05, 0.28 + 0.06 * sin(1.3 * u + ph[0]) + 0.04 * sin(3.7 * u + ph[1]) + 0.02 * sin(9 * u + ph[2]) + 0.72 * pow(fabs(2 * t - 1), 4)));
	}
	CAGradientLayer *g = [CAGradientLayer layer];
	g.colors = @[ (id)[UIColor colorWithWhite:1 alpha:0.96].CGColor, (id)[UIColor colorWithRed:0.90 green:0.93 blue:0.97 alpha:0.96].CGColor ];
	g.frame = CGRectMake(0, s.height - h, w, h);
	CAShapeLayer *m = [CAShapeLayer layer];
	m.frame = g.bounds;
	m.path = AHDriftPath(ys, n, w, h, 1);
	g.mask = m;
	if (still) return g;
	NSMutableArray *steps = [NSMutableArray array], *times = [NSMutableArray array];
	for (int k = 0; k <= 8; k++) {
		[steps addObject:(__bridge id)AHDriftPath(ys, n, w, h, k / 8.0)];
		[times addObject:@(1 - sqrt(1 - k / 8.0))];
	}
	CAKeyframeAnimation *a = [CAKeyframeAnimation animationWithKeyPath:@"path"];
	a.values = steps;
	a.keyTimes = times;
	a.beginTime = CACurrentMediaTime() + 15;
	a.duration = 300;
	a.removedOnCompletion = NO;
	a.fillMode = kCAFillModeBoth;
	[m addAnimation:a forKey:@"grow"];
	return g;
}

static BOOL AHCarolWord(NSString *s) {
	for (NSString *k in @[ @"christmas", @"xmas", @"x-mas", @"santa", @"jingle", @"sleigh", @"snowman", @"mistletoe", @"noel", @"navidad", @"let it snow", @"silent night",
	                       @"holy night", @"winter wonderland", @"rudolph", @"캐롤", @"캐럴", @"크리스마스", @"산타", @"루돌프", @"징글", @"눈사람", @"성탄", @"クリスマス" ])
		if ([s containsString:k]) return YES;
	return NO;
}

static BOOL AHCarol(void) {
	static __weak NSArray *seen;
	static BOOL sung;
	NSDictionary *i = MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo;
	NSString *title = i[MPMediaItemPropertyTitle] ?: @"";
	if (AHCarolWord([NSString stringWithFormat:@"%@ %@", title, i[MPMediaItemPropertyAlbumTitle] ?: @""].lowercaseString)) return YES;
	id store = AHGet(NSClassFromString(@"RLStore"), @"shared");
	NSArray *lines = [title isEqual:AHGet(store, @"title")] ? AHGet(store, @"lines") : nil;
	if (![lines isKindOfClass:NSArray.class] || !lines.count) return NO;
	if (lines != seen) {
		NSMutableString *text = [NSMutableString string];
		for (id line in lines) {
			for (id syl in AHGet(line, @"main")) [text appendString:AHGet(syl, @"text") ?: @""];
			[text appendString:@"\n"];
		}
		seen = lines;
		sung = AHCarolWord(text.lowercaseString);
	}
	return sung;
}

@interface AHSnowView : UIView
- (void)puffAt:(CGPoint)p;
@end
@implementation AHSnowView {
	CGSize _laid;
	CALayer *_fall;
	NSTimer *_carolTimer;
	double _lastPuff;
}
- (void)safeAreaInsetsDidChange {
	[super safeAreaInsetsDidChange];
	_laid = CGSizeZero;
	[self setNeedsLayout];
}
- (void)layoutSubviews {
	[super layoutSubviews];
	CGSize s = self.bounds.size;
	if (CGSizeEqualToSize(s, _laid) || s.width < 1) return;
	_laid = s;
	for (CALayer *l in [self.layer.sublayers copy]) [l removeFromSuperlayer];
	_fall = nil;
	BOOL still = UIAccessibilityIsReduceMotionEnabled();
	if (!still) {
		_fall = [CALayer layer];
		_fall.frame = self.bounds;
		for (int d = 0; d < 3; d++) [_fall addSublayer:AHFall(d, s)];
		[self.layer addSublayer:_fall];
	}
	[self.layer addSublayer:AHDrift(s, self.safeAreaInsets.bottom, still)];
}
- (void)didMoveToWindow {
	[super didMoveToWindow];
	[_carolTimer invalidate];
	_carolTimer = nil;
	if (!self.window) return;
	__weak AHSnowView *ws = self;
	_carolTimer = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *t) { [ws carol]; }];
}
- (void)carol {
	float birth = AHCarol() ? 3 : 1;
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	for (CAEmitterLayer *e in _fall.sublayers) e.birthRate = birth;
	[CATransaction commit];
}
- (void)puffAt:(CGPoint)p {
	double now = CACurrentMediaTime();
	if (!_fall || now - _lastPuff < 0.08) return;
	_lastPuff = now;
	CAEmitterCell *c = [CAEmitterCell emitterCell];
	c.contents = (__bridge id)AHFlake(NO);
	c.birthRate = 160;
	c.lifetime = 1;
	c.lifetimeRange = 0.3;
	c.velocity = 60;
	c.velocityRange = 35;
	c.emissionRange = 2 * M_PI;
	c.yAcceleration = 110;
	c.scale = 0.09;
	c.scaleRange = 0.04;
	c.alphaSpeed = -0.9;
	c.color = [UIColor colorWithWhite:1 alpha:0.9].CGColor;
	CAEmitterLayer *e = [CAEmitterLayer layer];
	e.frame = self.bounds;
	e.emitterShape = kCAEmitterLayerPoint;
	e.emitterPosition = p;
	e.beginTime = now;
	e.emitterCells = @[ c ];
	[self.layer addSublayer:e];
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.06 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		[CATransaction begin];
		[CATransaction setDisableActions:YES];
		e.birthRate = 0;
		[CATransaction commit];
	});
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [e removeFromSuperlayer]; });
}
@end

static void (*orig_sendEvent)(UIWindow *, SEL, UIEvent *);
static void hook_sendEvent(UIWindow *self, SEL _cmd, UIEvent *e) {
	orig_sendEvent(self, _cmd, e);
	if (e.type != UIEventTypeTouches) return;
	AHSnowView *v = objc_getAssociatedObject(self, kSnow);
	if (!v) return;
	for (UITouch *t in e.allTouches)
		if (t.phase == UITouchPhaseBegan) [v puffAt:[t locationInView:v]];
}

static void (*orig_winAdd)(UIWindow *, SEL, UIView *);
static void hook_winAdd(UIWindow *self, SEL _cmd, UIView *v) {
	orig_winAdd(self, _cmd, v);
	UIView *snow = objc_getAssociatedObject(self, kSnow);
	if (snow && v != snow && snow.superview == self) [self bringSubviewToFront:snow];
}

static void AHSnowSync(BOOL redo) {
	static BOOL hooked;
	BOOL on = AHXmasOn();
	for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
		if (![sc isKindOfClass:UIWindowScene.class]) continue;
		UIWindowScene *s = (UIWindowScene *)sc;
		UIWindow *main = s.keyWindow;
		for (UIWindow *w in s.windows)
			if (!main && w.rootViewController) main = w;
		for (UIWindow *w in s.windows) {
			UIView *v = objc_getAssociatedObject(w, kSnow);
			if (!v || (on && w == main && !redo)) continue;
			objc_setAssociatedObject(w, kSnow, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
			[UIView animateWithDuration:redo ? 0 : 0.6 animations:^{ v.alpha = 0; } completion:^(BOOL f) { [v removeFromSuperview]; }];
		}
		if (!on || !main || objc_getAssociatedObject(main, kSnow)) continue;
		if (!hooked) {
			hooked = YES;
			AHHook(UIWindow.class, @selector(didAddSubview:), (IMP)hook_winAdd, (IMP *)&orig_winAdd);
			AHHook(UIWindow.class, @selector(sendEvent:), (IMP)hook_sendEvent, (IMP *)&orig_sendEvent);
		}
		AHSnowView *v = [[AHSnowView alloc] initWithFrame:main.bounds];
		v.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
		v.userInteractionEnabled = NO;
		v.accessibilityElementsHidden = YES;
		v.alpha = 0;
		objc_setAssociatedObject(main, kSnow, v, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		[main addSubview:v];
		[UIView animateWithDuration:1.2 animations:^{ v.alpha = 1; }];
	}
}

static void AHXmasInit(void) {
	for (NSString *name in @[ UISceneDidActivateNotification, UIWindowDidBecomeKeyNotification, UIApplicationSignificantTimeChangeNotification, UIAccessibilityReduceMotionStatusDidChangeNotification ])
		[NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *n) {
			BOOL redo = [n.name isEqualToString:UIAccessibilityReduceMotionStatusDidChangeNotification];
			dispatch_async(dispatch_get_main_queue(), ^{ AHSnowSync(redo); });
		}];
}

static BOOL gAlbum;
static BOOL AHAlbumOn(void) {
	id on = [NSUserDefaults.standardUserDefaults objectForKey:@"ah.album"];
	return !on || [on boolValue];
}

@interface AHSettings : NSObject
@end
@implementation AHSettings
+ (NSArray *)ttSections {
	return @[ @{ @"items": @[
		@{ @"type": @"switch", @"key": @"ah.album", @"default": @YES, @"restart": @(gAlbum), @"title": AHL(@"Album pages like Apple Music") },
		@{ @"type": @"switch", @"key": @"ah.logo", @"default": @YES, @"title": AHL(@"Title as logo"), @"indent": @YES, @"visible": ^BOOL { return AHAlbumOn(); } },
		@{ @"type": @"switch", @"key": @"ah.xmas", @"default": @(AHXmasDay()), @"title": @"Christmas", @"visible": ^BOOL { return AHXmasShown(); }, @"set": ^(id v) { AHSnowSync(NO); } },
	] } ];
}
@end

__attribute__((constructor)) static void AHInit(void) {
	id enabled = [NSUserDefaults.standardUserDefaults objectForKey:@"tt.TidalDesign.enabled"];
	if (enabled && ![enabled boolValue] && NSClassFromString(@"TTCore")) return AHLog(@"turned off in TidalCore's settings");
	AHXmasInit();
	if (!(gAlbum = AHAlbumOn())) return AHLog(@"album page off");
	if (!NSClassFromString(@"UIGlassContainerEffect")) return AHLog(@"iOS < 26, not loading");
	if (UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPhone) return AHLog(@"not an iPhone, not loading");
	gCell = objc_getClass("_TtC4WiMP29AlbumHeaderCollectionViewCell");
	gScene = objc_getClass("_TtC4WiMP10AlbumScene");
	gGradient = objc_getClass("_TtC4WiMP12GradientView");
	gRow = objc_getClass("_TtC4WiMP23MediaItemCellWithNumber");
	Class kf = objc_getClass("_TtC10Kingfisher17AnimatedImageView");
	if (!gCell || !gScene) return AHLog(@"TIDAL classes missing (cell %@, scene %@)", gCell, gScene);
	gLogos = [NSCache new];
	AHHook(gCell, @selector(layoutSubviews), (IMP)hook_cellLayout, (IMP *)&orig_cellLayout);
	[NSNotificationCenter.defaultCenter addObserverForName:@"PerigeeAlbumColor" object:nil queue:nil usingBlock:^(NSNotification *n) {
		UICollectionViewCell *cell = n.object;
		NSString *bg = n.userInfo[@"bg"];
		dispatch_async(dispatch_get_main_queue(), ^{
			if (![cell isKindOfClass:gCell] || ![bg isKindOfClass:NSString.class] || [objc_getAssociatedObject(cell, kApple) isEqual:bg]) return;
			objc_setAssociatedObject(cell, kApple, bg, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
			static int logged;
			if (logged++ < 6) AHLog(@"Apple color %@", bg);
			AHState *st = objc_getAssociatedObject(cell, kState);
			if (!st.fixed) return;
			[UIView animateWithDuration:0.35 animations:^{
				AHTone(cell, st);
				[cell setNeedsLayout];
				[cell layoutIfNeeded];
			}];
		});
	}];
	Class ac = objc_getClass("_TtC4WiMP17AnimatedCoverView");
	if (ac) AHHook(ac, NSSelectorFromString(@"applicationDidBecomeActive:"), (IMP)hook_coverActive, (IMP *)&orig_coverActive);
	if (ac) AHHook(ac, @selector(layoutSubviews), (IMP)hook_coverLayout, (IMP *)&orig_coverLayout);
	AHHook(gScene, @selector(scrollViewDidScroll:), (IMP)hook_scroll, (IMP *)&orig_scroll);
	Ivar mo = class_getInstanceVariable(gScene, "maxContentOffset");
	gMaxOffset = mo ? ivar_getOffset(mo) : 0;
	if (!mo) AHLog(@"missing maxContentOffset");
	AHHook(gCell, @selector(makeStretchyHeaderWithFrame:contentOffsetY:), (IMP)hook_stretch, (IMP *)&orig_stretch);
	AHHook(gCell, @selector(preferredLayoutAttributesFittingAttributes:), (IMP)hook_pref, (IMP *)&orig_pref);
	AHHook(gScene, @selector(collectionView:willDisplayCell:forItemAtIndexPath:), (IMP)hook_willDisplay, (IMP *)&orig_willDisplay);
	if (gRow) AHHook(gRow, @selector(layoutSubviews), (IMP)hook_rowLayout, (IMP *)&orig_rowLayout);
	else AHLog(@"missing MediaItemCellWithNumber");
	AHHook(gScene, @selector(collectionView:didUnhighlightItemAtIndexPath:), (IMP)hook_unhighlight, (IMP *)&orig_unhighlight);
	AHHook(gScene, @selector(collectionView:didHighlightItemAtIndexPath:), (IMP)hook_highlight, (IMP *)&orig_highlight);
	AHHook(gScene, @selector(collectionView:viewForSupplementaryElementOfKind:atIndexPath:), (IMP)hook_supplementary, (IMP *)&orig_supplementary);
	AHHook(kf ?: UIImageView.class, @selector(setImage:), (IMP)hook_setImage, (IMP *)&orig_setImage);
	AHLog(@"loaded");
}
