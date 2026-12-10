// Loaded weakly into TIDAL's watchOS app. Only Foundation is linked strongly (NaturalLanguage, CoreText, CoreGraphics weakly):
// anything else is looked up at runtime, since a symbol missing at bind time aborts the launch even for a weak dylib.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#import <CoreMedia/CMTime.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>
#import <WatchConnectivity/WatchConnectivity.h>
#import "../PerigeeLyrics/src/RL.h"

#define WLClass(n) NSClassFromString(@#n)
#ifndef WL_DEBUG
#define WL_DEBUG 0
#endif

static const NSTimeInterval kTick = 0.08;
// ponytail: sizes guessed without a device, tune from a screenshot
static const CGFloat kSide = 8, kFont = 17, kFocus = 0.38, kDot = 5, kDim = 0.35;

// watchOS has these UIKit/AVFoundation/MediaPlayer classes at runtime, but the iOS SDK headers mark them unavailable there
typedef struct { CGFloat top, left, bottom, right; } WLInsets;

@protocol WLLayer
@property (nonatomic) CGFloat cornerRadius, shadowRadius, contentsScale;
@property (nonatomic) float opacity, shadowOpacity;
@property (nonatomic) BOOL masksToBounds;
@property (nonatomic) CGRect frame, bounds;
@property (nonatomic) CGPoint position, anchorPoint, startPoint, endPoint;
@property (nonatomic) CGSize shadowOffset;
@property (nonatomic) CGColorRef shadowColor, backgroundColor;
@property (nonatomic, strong) id contents;
@property (nonatomic, strong) id<WLLayer> mask;
@property (nonatomic, copy) NSArray *colors, *locations;
- (void)addSublayer:(id<WLLayer>)layer;
- (void)addAnimation:(id)animation forKey:(NSString *)key;
- (void)removeAnimationForKey:(NSString *)key;
- (void)removeAllAnimations;
@end

@protocol WLCA
+ (id)layer;
+ (id)animationWithKeyPath:(NSString *)path;
+ (id)functionWithControlPoints:(float)x1 :(float)y1 :(float)x2 :(float)y2;
+ (void)begin;
+ (void)commit;
+ (void)setDisableActions:(BOOL)flag;
+ (void)setAnimationDuration:(NSTimeInterval)duration;
@property (nonatomic, strong) id fromValue, toValue, timingFunction;
@property (nonatomic, copy) NSArray *values;
@property (nonatomic) double beginTime, duration;
@property (nonatomic, copy) NSString *fillMode;
@property (nonatomic, getter=isAdditive) BOOL additive;
@end

@protocol WLView <NSObject>
@property (nonatomic, getter=isHidden) BOOL hidden;
@property (nonatomic) CGRect frame, bounds;
@property (nonatomic) CGPoint center;
@property (nonatomic, readonly) NSArray<id<WLView>> *subviews;
@property (nonatomic, readonly) id<WLView> superview;
@property (nonatomic, readonly) id<WLLayer> layer;
@property (nonatomic, getter=isUserInteractionEnabled) BOOL userInteractionEnabled;
@property (nonatomic) CGFloat alpha;
@property (nonatomic) CGAffineTransform transform;
@property (nonatomic) BOOL clipsToBounds;
@property (nonatomic, readonly) BOOL isKeyWindow;
@property (nonatomic, readonly) WLInsets safeAreaInsets;
@property (nonatomic) NSInteger numberOfLines, textAlignment;
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) NSAttributedString *attributedText;
@property (nonatomic, strong) id font, textColor, backgroundColor;
@property (nonatomic) BOOL adjustsFontSizeToFitWidth;
@property (nonatomic) CGFloat minimumScaleFactor;
- (CGRect)convertRect:(CGRect)rect toView:(id<WLView>)view;
- (void)addSubview:(id<WLView>)view;
- (void)bringSubviewToFront:(id<WLView>)view;
- (void)removeFromSuperview;
- (void)addGestureRecognizer:(id)recognizer;
- (CGSize)sizeThatFits:(CGSize)size;
@end

@protocol WLPan <NSObject>
- (instancetype)initWithTarget:(id)target action:(SEL)action;
@property (nonatomic, readonly) NSInteger state;
@property (nonatomic, weak) id delegate;
- (CGPoint)translationInView:(id<WLView>)view;
- (CGPoint)velocityInView:(id<WLView>)view;
@end

@protocol WLApp <NSObject>
+ (id<WLApp>)sharedApplication;
@property (nonatomic, readonly) NSInteger applicationState;
@property (nonatomic, readonly) NSSet *connectedScenes;
@property (nonatomic, readonly) NSArray<id<WLView>> *windows;
@end

@protocol WLItem
@property (nonatomic, readonly) CMTime duration;
@end

@protocol WLPlayer <NSObject>
@property (nonatomic, readonly) float rate;
@property (nonatomic, readonly) CMTime currentTime;
@property (nonatomic, readonly) NSInteger timeControlStatus;
@property (nonatomic, readonly) id<WLItem> currentItem;
@end

// Always On: the system renders frames ahead of time through UIKit's BacklightServices timelines, the same path TimelineView uses
@protocol WLAlwaysOn
@property (nonatomic, readonly) id rootViewController, windowScene, _backlightSceneEnvironment, presentationInterval;
@property (nonatomic, readonly) NSArray *_effectiveControllersForAlwaysOnTimelines;
+ (id)timelineWithUpdateInterval:(NSTimeInterval)interval startDate:(NSDate *)date identifier:(id)identifier configure:(id)configure;
- (void)invalidateAllTimelinesForReason:(NSString *)reason;
@end

@protocol WLUIClasses
+ (id)boldSystemFontOfSize:(CGFloat)size;
+ (id)colorWithWhite:(CGFloat)white alpha:(CGFloat)alpha;
+ (void)animateWithDuration:(NSTimeInterval)duration animations:(void (^)(void))animations;
+ (void)animateWithDuration:(NSTimeInterval)duration delay:(NSTimeInterval)delay usingSpringWithDamping:(CGFloat)damping initialSpringVelocity:(CGFloat)velocity options:(NSUInteger)options animations:(void (^)(void))animations completion:(void (^)(BOOL))completion;
+ (void)performWithoutAnimation:(void (^)(void))actions;
@end

@protocol WLNowPlaying
+ (id)defaultCenter;
+ (id)imageWithData:(NSData *)data;
@property (nonatomic, copy) NSDictionary *nowPlayingInfo;
- (instancetype)initWithBoundsSize:(CGSize)size requestHandler:(id (^)(CGSize size))handler;
@end

static void WLLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void WLLog(NSString *fmt, ...) {
	va_list args;
	va_start(args, fmt);
	NSString *line = [[NSString alloc] initWithFormat:fmt arguments:args];
	va_end(args);
	os_log(OS_LOG_DEFAULT, "[TidalWatchLyrics] %{public}@", line);
}

static __weak id<WLPlayer> gPlayer;
static __weak id gItem;
static NSDictionary *gTrack;
static NSHashTable *gMediaPlayers;
static Class gMediaPlayerClass;
static NSString *gKey;
static NSArray<RLLine *> *gLines;
static id<WLView> gLabel, gPage, gText, gDots;
static id<WLPan> gPan;
static __weak id<WLView> gWindow;
static id gBuiltFor;
static NSInteger gFocus;
static CGFloat gProgress;
static BOOL gCanPage;
static NSTimer *gTimer;
static BOOL gSawVolume, gPhoneMode;

static id WLAs(id v, Class c) { return [v isKindOfClass:c] ? v : nil; }

// TIDAL keeps the playing track only in Swift structs, read through the Swift runtime's type metadata so the
// field offsets are right on both arm64_32 and arm64
typedef struct {
	void *copyBuffer, *destroy, *copy, *assignCopy, *take, *assignTake, *getEnumTagSinglePayload, *storeEnumTagSinglePayload;
	size_t size, stride;
	uint32_t flags, extraInhabitants;
	unsigned (*getEnumTag)(const void *value, const void *type);
} WLWitnesses;

static const void *(*WLTypeNamed)(const char *, size_t, const void *, const void *);
static bool (*WLCast)(void *, const void *, const void *, const void *, size_t);
static const void *gStringType, *gNSStringType;

static const WLWitnesses *WLVW(const void *type) { return ((const WLWitnesses *const *)type)[-1]; }
static const uint8_t *WLDesc(const void *type) { return ((const uint8_t *const *)type)[1]; }
static uintptr_t WLKind(const void *type) { return *(const uintptr_t *)type; }
static const void *WLGeneric(const void *type) { return ((const void *const *)type)[2]; }
static const uint8_t *WLRel(const uint8_t *p) { return p + *(const int32_t *)p; }

static size_t WLMangledLength(const uint8_t *m) {
	const uint8_t *e = m;
	while (*e) e += *e <= 0x17 ? 5 : *e <= 0x1f ? 1 + sizeof(void *) : 1;
	return e - m;
}

// Index (and type) of a stored property or enum case, from the type's Swift reflection field descriptor
static int WLFieldNamed(const uint8_t *desc, const char *name, const void **type) {
	if (!desc || !*(const int32_t *)(desc + 16)) return -1;
	const uint8_t *fd = WLRel(desc + 16);
	uint16_t size = *(const uint16_t *)(fd + 10);
	uint32_t n = *(const uint32_t *)(fd + 12);
	for (uint32_t i = 0; i < n; i++) {
		const uint8_t *r = fd + 16 + i * size;
		if (strcmp((const char *)WLRel(r + 8), name)) continue;
		if (type) {
			const uint8_t *m = WLRel(r + 4);
			*type = WLTypeNamed((const char *)m, WLMangledLength(m), desc, NULL);
		}
		return i;
	}
	return -1;
}
static uint32_t WLField(const void *type, int i) { return ((const uint32_t *)((const void *const *)type + *(const uint32_t *)(WLDesc(type) + 24)))[i]; }

static NSString *WLString(const uint8_t *value, const void *type) {
	void *s = NULL;
	return type && WLCast(&s, value, type, gNSStringType, 0) ? (__bridge_transfer NSString *)s : nil;
}

static const uint8_t *WLElements(const uint8_t *array, const void *type, intptr_t *count) {
	size_t mask = WLVW(type)->flags & 0xff;
	*count = array ? ((const intptr_t *)array)[2] : 0;
	return array + ((4 * sizeof(void *) + mask) & ~mask);
}

static const uint8_t *WLIvar(id obj, const char *name) {
	Ivar v = class_getInstanceVariable(object_getClass(obj), name);
	return v ? (const uint8_t *)(__bridge const void *)obj + ivar_getOffset(v) : NULL;
}

static NSString *gWhy = @"";

// Watch.MediaPlayer.playQueue: [Watch.QueueItem(modelMediaItem: ModelKit.ModelMediaItem, playerItem: AVPlayerItem, ...)],
// falling back to MediaPlayer.playQueueItemToPlay: ModelKit.ModelMediaItem?. Types come from the fields, since QueueItem is private.
static NSDictionary *WLTrack(id<WLPlayer> p) {
	static int state, qMedia, qPlayer, mTrack, tTitle, tDuration, tArtists, aName, tAlbum, tImage, tId;
	static const void *queueItem, *mediaItem, *track, *artist, *albumType, *imageType, *idType;
	if (!state) {
		state = -1;
		const uint8_t *mp = gMediaPlayerClass ? *(const uint8_t *const *)((const uint8_t *)(__bridge const void *)gMediaPlayerClass + (sizeof(void *) == 8 ? 64 : 44)) : NULL;
		const void *queue = NULL, *toPlay = NULL, *artists = NULL;
		if (!WLTypeNamed || !WLCast || !gStringType || !gNSStringType || WLFieldNamed(mp, "playQueue", &queue) < 0 || WLFieldNamed(mp, "playQueueItemToPlay", &toPlay) < 0 || !queue || !toPlay || WLKind(queue) != 0x200 || WLKind(toPlay) != 0x202) {
			gWhy = @"E1";
			return nil;
		}
		queueItem = WLGeneric(queue), mediaItem = WLGeneric(toPlay);
		qMedia = WLFieldNamed(WLDesc(queueItem), "modelMediaItem", NULL), qPlayer = WLFieldNamed(WLDesc(queueItem), "playerItem", NULL);
		mTrack = WLKind(mediaItem) == 0x201 && (WLVW(mediaItem)->flags & 0x200000) ? WLFieldNamed(WLDesc(mediaItem), "track", &track) : -1;
		if (WLKind(queueItem) != 0x200 || qMedia < 0 || qPlayer < 0 || mTrack < 0 || !track || WLKind(track) != 0x200) {
			gWhy = [NSString stringWithFormat:@"E2 %lx %d %d %d", (unsigned long)WLKind(queueItem), qMedia, qPlayer, mTrack];
			return nil;
		}
		tTitle = WLFieldNamed(WLDesc(track), "title", NULL), tDuration = WLFieldNamed(WLDesc(track), "durationInSeconds", NULL), tArtists = WLFieldNamed(WLDesc(track), "artists", &artists);
		if (tTitle < 0 || tDuration < 0 || tArtists < 0 || !artists || WLKind(artists) != 0x200 || WLKind(artist = WLGeneric(artists)) != 0x200 || (aName = WLFieldNamed(WLDesc(artist), "name", NULL)) < 0) {
			gWhy = [NSString stringWithFormat:@"E3 %d %d %d", tTitle, tDuration, tArtists];
			return nil;
		}
		tAlbum = WLFieldNamed(WLDesc(track), "albumTitle", &albumType), tImage = WLFieldNamed(WLDesc(track), "imageId", &imageType);
		tId = WLFieldNamed(WLDesc(track), "uuid", &idType);
		state = 1;
	}
	if (state < 0) return nil;

	const WLWitnesses *mw = WLVW(mediaItem);
	const void *current = (__bridge const void *)p.currentItem;
	NSMutableString *why = [NSMutableString stringWithFormat:@"I%d", current != NULL];
	const uint8_t *t = NULL;
	for (id mp in gMediaPlayers) {
		const uint8_t *player = WLIvar(mp, "player"), *queue = WLIvar(mp, "playQueue"), *toPlay = WLIvar(mp, "playQueueItemToPlay");
		BOOL same = player && *(const void *const *)player == (__bridge const void *)p;
		[why appendFormat:@" P%d", same];
		if (!same || !queue) continue;
		intptr_t n, hit = -1;
		const uint8_t *items = WLElements(*(const uint8_t *const *)queue, queueItem, &n);
		for (intptr_t i = 0; i < n && i < 10000 && hit < 0; i++)
			if (*(const void *const *)(items + i * WLVW(queueItem)->stride + WLField(queueItem, qPlayer)) == current) hit = i;
		[why appendFormat:@"Q%ldH%ld", (long)n, (long)hit];
		if (hit >= 0) {
			const uint8_t *m = items + hit * WLVW(queueItem)->stride + WLField(queueItem, qMedia);
			unsigned tag = mw->getEnumTag(m, mediaItem);
			[why appendFormat:@"C%u", tag];
			if (tag == (unsigned)mTrack) t = m;
		}
		if (!t && toPlay) {
			unsigned none = ((unsigned (*)(const void *, unsigned, const void *))mw->getEnumTagSinglePayload)(toPlay, 1, mediaItem);
			unsigned tag = none ? 9 : mw->getEnumTag(toPlay, mediaItem);
			[why appendFormat:@"T%u", tag];
			if (tag == (unsigned)mTrack) t = toPlay;
		}
		if (t) break;
	}
	gWhy = why;
	if (!t) return nil;
	intptr_t artists;
	const uint8_t *first = WLElements(*(const uint8_t *const *)(t + WLField(track, tArtists)), artist, &artists);
	return @{ @"title" : WLString(t + WLField(track, tTitle), gStringType) ?: @"",
	          @"artist" : artists > 0 ? WLString(first + WLField(artist, aName), gStringType) ?: @"" : @"",
	          @"album" : tAlbum >= 0 ? WLString(t + WLField(track, tAlbum), albumType) ?: @"" : @"",
	          @"image" : tImage >= 0 ? WLString(t + WLField(track, tImage), imageType) ?: @"" : @"",
	          @"id" : tId >= 0 ? WLString(t + WLField(track, tId), idType) ?: @"" : @"",
	          @"duration" : @(*(const intptr_t *)(t + WLField(track, tDuration))) };
}

static id<WLView> WLWindow(id<WLApp> app) {
	NSMutableArray<id<WLView>> *ws = [NSMutableArray array];
	if ([app respondsToSelector:@selector(connectedScenes)])
		for (id s in app.connectedScenes)
			if ([s respondsToSelector:@selector(windows)]) [ws addObjectsFromArray:[s windows]];
	if (!ws.count && [app respondsToSelector:@selector(windows)]) [ws addObjectsFromArray:app.windows];
	for (id<WLView> w in ws)
		if (w.isKeyWindow) return w;
	for (id<WLView> w in ws)
		if (!w.hidden) return w;
	return nil;
}

// TIDAL's player screen is the one with the Digital Crown volume control
static BOOL WLOnPlayer(id<WLView> v, id<WLView> w, int depth) {
	if (v.hidden || v == gLabel || depth > 40) return NO;
	if ([NSStringFromClass(v.class) rangeOfString:@"Volume"].location != NSNotFound) {
		CGRect r = [v convertRect:v.bounds toView:w], b = w.bounds;
		if (r.origin.x < b.size.width && r.origin.x + r.size.width > 0 && r.origin.y < b.size.height && r.origin.y + r.size.height > 0) return gSawVolume = YES;
	}
	for (id<WLView> s in v.subviews)
		if (WLOnPlayer(s, w, depth + 1)) return YES;
	return NO;
}

static id<WLView> WLNewLabel(CGFloat size) {
	id<WLView> l = [WLClass(UILabel) new];
	l.numberOfLines = 0;
	l.font = [(Class<WLUIClasses>)WLClass(UIFont) boldSystemFontOfSize:size];
	l.textColor = [(Class<WLUIClasses>)WLClass(UIColor) colorWithWhite:1 alpha:1];
	l.userInteractionEnabled = NO;
	return l;
}

// The lyrics page sits right of TIDAL's player: swiping moves both, like a paged TabView
static void WLLayout(id<WLView> w) {
	CGFloat W = w.bounds.size.width, H = w.bounds.size.height;
	gPage.frame = CGRectMake(W * (1 - gProgress), 0, W, H);
	gDots.frame = CGRectMake((W - 3 * kDot) / 2, H - kDot - 4, 3 * kDot, kDot);
	CGAffineTransform shift = { 1, 0, 0, 1, -W * gProgress, 0 };
	for (id<WLView> v in w.subviews)
		if (v != gPage && v != gDots && v != gLabel) v.transform = shift;
}

static void WLSetProgress(CGFloat p, BOOL animated) {
	id<WLView> w = gWindow;
	gProgress = p;
	if (!w) return;
	if (animated) [(Class<WLUIClasses>)WLClass(UIView) animateWithDuration:0.3 animations:^{ WLLayout(w); }];
	else WLLayout(w);
	NSArray<id<WLView>> *dots = gDots.subviews;
	for (NSUInteger i = 0; i < dots.count; i++) dots[i].alpha = i == (p > 0.5) ? 1 : kDim;
}

@interface WLPager : NSObject
@end

@implementation WLPager
- (BOOL)gestureRecognizerShouldBegin:(id<WLPan>)g {
	CGPoint v = [g velocityInView:gWindow];
	return gCanPage && fabs(v.x) > fabs(v.y) && (gProgress > 0.5 ? v.x > 0 : v.x < 0);
}

- (void)pan:(id<WLPan>)g {
	static CGFloat from;
	id<WLView> w = gWindow;
	if (g.state == 1) {
		from = gProgress;
		[w bringSubviewToFront:gPage];
		[w bringSubviewToFront:gDots];
	}
	CGFloat p = MIN(1, MAX(0, from - [g translationInView:w].x / MAX(1, w.bounds.size.width)));
	if (g.state <= 2) {
		WLSetProgress(p, NO);
		return;
	}
	CGFloat vx = [g velocityInView:w].x;
	WLSetProgress(fabs(vx) > 300 ? vx < 0 : p > 0.5, YES);
}
@end

static void WLAttach(id<WLView> w) {
	static WLPager *pager;
	if (!gPage) {
		Class<WLUIClasses> color = (Class<WLUIClasses>)WLClass(UIColor);
		gPage = [WLClass(UIView) new];
		gPage.backgroundColor = [color colorWithWhite:0 alpha:1];
		gPage.clipsToBounds = YES;
		gText = [WLClass(UIView) new];
		[gPage addSubview:gText];
		gDots = [WLClass(UIView) new];
		gDots.userInteractionEnabled = NO;
		for (int i = 0; i < 2; i++) {
			id<WLView> d = [WLClass(UIView) new];
			d.frame = CGRectMake(i * 2 * kDot, 0, kDot, kDot);
			d.backgroundColor = [color colorWithWhite:1 alpha:1];
			d.layer.cornerRadius = kDot / 2;
			[gDots addSubview:d];
		}
		pager = [WLPager new];
		gPan = [[WLClass(UIPanGestureRecognizer) alloc] initWithTarget:pager action:@selector(pan:)];
		gPan.delegate = pager;
		WLLog(@"lyrics page %@", gPan ? @"ready" : @"has no UIPanGestureRecognizer");
	}
	if (gPage.superview == w) return;
	[w addSubview:gPage];
	[w addSubview:gDots];
	[w addGestureRecognizer:gPan];
	gWindow = w;
	gBuiltFor = nil;
	WLSetProgress(gProgress, NO);
}

static void WLInvalidate(void);

// QuartzCore's headers are unavailable on watchOS, so its classes are looked up at runtime
#define WLCA(n) ((Class<WLCA>)NSClassFromString(@#n))
#define WLUIView ((Class<WLUIClasses>)WLClass(UIView))
static double (*WLMediaTime)(void);
static CGFloat gScale = 2;
static BOOL gUnsynced, gShown;
static const CGFloat kPad = 8, kGlow = 0.6;
static const double kBreakMin = 5, kBreakWait = 0.3, kBreakIn = 0.5, kBreakOut = 0.4, kBreakClose = 0.5;

static CGColorRef WLWhite(CGFloat a) {
	static CGColorRef on, off;
	if (!on) on = CGColorCreateSRGB(1, 1, 1, 1), off = CGColorCreateSRGB(1, 1, 1, 0);
	return a > 0 ? on : off;
}

static CTFontRef WLFont(CGFloat size, BOOL bold) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		NSURL *bundle = [NSBundle.mainBundle URLForResource:@"Wave_Wave" withExtension:@"bundle"];
		for (NSURL *u in bundle ? [NSBundle URLsForResourcesWithExtension:@"otf" subdirectory:nil inBundleWithURL:bundle] : nil)
			CTFontManagerRegisterFontsForURL((__bridge CFURLRef)u, kCTFontManagerScopeProcess, NULL);
	});
	NSString *name = bold ? @"SquareSansText-Bold" : @"SquareSansText-SemiBold";
	CTFontRef f = CTFontCreateWithName((__bridge CFStringRef)name, size, NULL);
	if ([(__bridge_transfer NSString *)CTFontCopyPostScriptName(f) isEqualToString:name]) return f;
	CTFontRef sys = CTFontCreateUIFontForLanguage(bold ? kCTFontUIFontEmphasizedSystem : kCTFontUIFontSystem, size, NULL);
	if (!sys) return f;
	CFRelease(f);
	return sys;
}

static NSString *WLTrimEnd(NSString *s) {
	NSRange r = [s rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet.invertedSet options:NSBackwardsSearch];
	return r.location == NSNotFound ? @"" : [s substringToIndex:NSMaxRange(r)];
}

@interface WLSlot : NSObject {
@public
	RLSyl *syl;
	NSString *text;
	CGFloat textWidth, advance, w, edge, midY, a0, a1, inkL, inkR;
	CGRect rect;
	id<WLLayer> wipe;
}
@end
@implementation WLSlot
@end

static NSMutableArray<WLSlot *> *WLMeasure(NSArray<RLSyl *> *syls, NSDictionary *attrs, CGFloat width, NSSet<RLSyl *> *letters) {
	NSMutableString *all = [NSMutableString string];
	NSMutableArray *starts = [NSMutableArray array];
	for (RLSyl *s in syls) {
		[starts addObject:@(all.length)];
		[all appendString:s.text ?: @""];
	}
	NSMutableAttributedString *str = [[NSMutableAttributedString alloc] initWithString:all attributes:attrs];
	for (NSNumber *k in starts)
		if (k.unsignedIntegerValue) [str addAttribute:(id)kCTLigatureAttributeName value:@0 range:[all rangeOfComposedCharacterSequenceAtIndex:k.unsignedIntegerValue - 1]];
	CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)str);
	NSMutableIndexSet *heads = [NSMutableIndexSet indexSet];
	for (id run in (__bridge NSArray *)CTLineGetGlyphRuns(line)) {
		CFIndex n = CTRunGetGlyphCount((__bridge CTRunRef)run);
		NSMutableData *idx = [NSMutableData dataWithLength:n * sizeof(CFIndex)], *gl = [NSMutableData dataWithLength:n * sizeof(CGGlyph)];
		CTRunGetStringIndices((__bridge CTRunRef)run, CFRangeMake(0, 0), idx.mutableBytes);
		CTRunGetGlyphs((__bridge CTRunRef)run, CFRangeMake(0, 0), gl.mutableBytes);
		for (CFIndex g = 0; g < n; g++)
			if (((CGGlyph *)gl.mutableBytes)[g] != 0xFFFF) [heads addIndex:((CFIndex *)idx.mutableBytes)[g]];
	}
	NSMutableArray<WLSlot *> *slots = [NSMutableArray array];
	void (^add)(RLSyl *, NSUInteger, NSString *, NSUInteger, CGFloat) = ^(RLSyl *syl, NSUInteger at, NSString *text, NSUInteger from, CGFloat w) {
		WLSlot *s = [WLSlot new];
		s->syl = syl;
		s->text = WLTrimEnd(text);
		CGFloat x0 = CTLineGetOffsetForStringIndex(line, at, NULL), x1 = CTLineGetOffsetForStringIndex(line, at + s->text.length, NULL), base = CTLineGetOffsetForStringIndex(line, from, NULL);
		s->textWidth = ceil(x1 - x0);
		s->advance = CTLineGetOffsetForStringIndex(line, at + text.length, NULL) - x0;
		s->a0 = w > 0 ? (x0 - base) / w : 0;
		s->a1 = w > 0 ? (x1 - base) / w : 1;
		s->inkR = s->textWidth;
		if (s->text.length) {
			CTLineRef one = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:s->text attributes:attrs]);
			CGRect ink = CTLineGetBoundsWithOptions(one, kCTLineBoundsUseGlyphPathBounds);
			CFRelease(one);
			if (!CGRectIsEmpty(ink)) s->inkL = MIN(0, floor(CGRectGetMinX(ink))), s->inkR = MAX(s->textWidth, ceil(CGRectGetMaxX(ink)));
		}
		[slots addObject:s];
	};
	[syls enumerateObjectsUsingBlock:^(RLSyl *syl, NSUInteger i, BOOL *stop) {
		NSUInteger at = [starts[i] unsignedIntegerValue];
		NSString *text = syl.text ?: @"", *trim = WLTrimEnd(text);
		CGFloat w = CTLineGetOffsetForStringIndex(line, at + trim.length, NULL) - CTLineGetOffsetForStringIndex(line, at, NULL);
		if ((w > width || [letters containsObject:syl]) && trim.length > 1) {
			__block NSUInteger from = 0;
			[trim enumerateSubstringsInRange:NSMakeRange(0, trim.length) options:NSStringEnumerationByComposedCharacterSequences | NSStringEnumerationSubstringNotRequired usingBlock:^(NSString *c, NSRange r, NSRange er, BOOL *st) {
				NSUInteger end = NSMaxRange(r);
				if (end < trim.length && ![heads containsIndex:at + end]) return;
				add(syl, at + from, end == trim.length ? [text substringFromIndex:from] : [trim substringWithRange:NSMakeRange(from, end - from)], at, w);
				from = end;
			}];
		} else
			add(syl, at, text, at, w);
	}];
	CFRelease(line);
	return slots;
}

static CGFloat WLWordWidth(NSArray<WLSlot *> *word) {
	CGFloat w = word.lastObject->textWidth;
	for (NSUInteger i = 0; i + 1 < word.count; i++) w += word[i]->advance;
	return w;
}

static CGFloat WLRowWidth(NSArray<NSArray<WLSlot *> *> *row) {
	if (!row.count) return 0;
	CGFloat w = 0;
	for (NSArray<WLSlot *> *word in row)
		for (WLSlot *s in word) w += s->advance;
	return w - row.lastObject.lastObject->advance + row.lastObject.lastObject->textWidth;
}

@interface WLPiece : NSObject {
@public
	NSArray<WLSlot *> *slots;
	CGRect r, sr;
	id<WLLayer> base, hi, shine;
	CGFloat dx, dy, sc, glow;
	BOOL moving;
}
@end
@implementation WLPiece
@end

@interface WLMotion : NSObject {
@public
	NSArray<WLPiece *> *pieces;
	double start, spacing, hold, settle, run, swell, shine;
	BOOL glyph, cjk;
}
@end
@implementation WLMotion
@end

@interface WLBlock : NSObject {
@public
	NSMutableArray<WLSlot *> *slots;
	NSArray<WLPiece *> *pieces;
	NSArray<WLMotion *> *motion;
	NSDictionary *attrs;
	CTFontRef font;
	CGFloat height, size, blur, rowH, ay;
	id<WLLayer> glow;
	BOOL drawn, masked;
	double anchor;
	NSUInteger gen;
	NSInteger rest;
}
@end
@implementation WLBlock
- (void)dealloc {
	if (font) CFRelease(font);
}
@end

// the tag must stay CATransform3D: Core Animation reads transform NSValues by their @encode
typedef struct CATransform3D { CGFloat m11, m12, m13, m14, m21, m22, m23, m24, m31, m32, m33, m34, m41, m42, m43, m44; } WLT3D;
static const CGFloat kLift = -0.088;

static NSCharacterSet *WLHanKana(void) {
	static NSMutableCharacterSet *set;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		set = [NSMutableCharacterSet characterSetWithRange:NSMakeRange(0x3400, 0x4DC0 - 0x3400)];
		[set addCharactersInRange:NSMakeRange(0x4E00, 0xA000 - 0x4E00)];
		[set addCharactersInRange:NSMakeRange(0x3040, 0x3100 - 0x3040)];
	});
	return set;
}

static double WLOsc(double t) {
	double w = sqrt(14 - 3.5 * 3.5);
	return exp(-3.5 * t) * (cos(w * t) + 3.5 / w * sin(w * t));
}

static double WLRamp(double t, double settle) {
	if (t <= 0) return 0;
	double ph = 2 * M_PI * t / MAX(0.001, settle);
	return 1 - (1 + ph) * exp(-ph);
}

static BOOL WLGlyphWord(NSArray<RLSyl *> *word, BOOL bg) {
	NSString *text = [[[word valueForKey:@"text"] componentsJoinedByString:@""] stringByReplacingOccurrencesOfString:@" " withString:@""];
	double end = word.firstObject.start;
	for (RLSyl *s in word) end = MAX(end, s.end);
	__block NSUInteger n = 0;
	[text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByComposedCharacterSequences | NSStringEnumerationSubstringNotRequired usingBlock:^(NSString *c, NSRange r, NSRange er, BOOL *st) { n++; }];
	if ([text rangeOfCharacterFromSet:WLHanKana()].location != NSNotFound) return n > 1;
	return !bg && end - word.firstObject.start >= 1 && n <= 7;
}

static WLBlock *WLBlockMake(NSArray<RLSyl *> *syls, CGFloat size, BOOL bold, CGFloat width, BOOL right, id<WLLayer> parent, NSInteger rise) {
	WLBlock *b = [WLBlock new];
	b->font = WLFont(size, bold);
	b->size = size;
	b->anchor = NAN;
	b->rest = 2;
	b->attrs = @{ (id)kCTFontAttributeName: (__bridge id)b->font, (id)kCTKernAttributeName: @(-0.02 * size), (id)kCTForegroundColorFromContextAttributeName: @YES };
	BOOL timed = NO;
	for (RLSyl *s in syls) timed |= s.end - s.start > 0.01;
	if (!timed) rise = 0;
	NSMutableSet<RLSyl *> *letters = [NSMutableSet set];
	NSMutableArray<RLSyl *> *group = [NSMutableArray array];
	for (RLSyl *s in rise ? syls : @[]) {
		[group addObject:s];
		if (s != syls.lastObject && WLTrimEnd(s.text ?: @"").length == s.text.length) continue;
		if (WLGlyphWord(group, rise == 2)) [letters addObjectsFromArray:group];
		[group removeAllObjects];
	}
	b->slots = WLMeasure(syls, b->attrs, width, letters);

	NSMutableArray<NSArray<WLSlot *> *> *words = [NSMutableArray array];
	NSMutableArray<WLSlot *> *word = [NSMutableArray array];
	for (WLSlot *s in b->slots) {
		[word addObject:s];
		if (s->advance > s->textWidth + 0.5 || s == b->slots.lastObject) {
			[words addObject:word];
			word = [NSMutableArray array];
		}
	}
	NSMutableArray<WLMotion *> *motion = [NSMutableArray array];
	for (NSArray<WLSlot *> *w in words) {
		if (!rise) break;
		double we = w.firstObject->syl.start;
		for (WLSlot *s in w) we = MAX(we, s->syl.end);
		WLMotion *m = [WLMotion new];
		m->start = w.firstObject->syl.start;
		m->glyph = [letters containsObject:w.firstObject->syl];
		if (m->glyph) {
			m->cjk = [[[w valueForKey:@"text"] componentsJoinedByString:@""] rangeOfCharacterFromSet:WLHanKana()].location != NSNotFound;
			double d = MAX(0.001, we - m->start), n = w.count, step = d / n * (m->cjk ? 0.4 : 0.35);
			m->spacing = m->cjk ? MIN(MIN(step, 0.05), 0.2 / n) : MIN(step, 0.35);
			m->hold = 2 * d / n;
			m->settle = MIN(3, d);
			m->swell = m->cjk ? 0 : MAX(0, MIN(1, d - 1));
			m->shine = m->cjk ? 0 : 0.45 * MAX(0, MIN(1, (d - 1) / 0.5));
			m->run = MAX(m->hold + 2 * m->settle, m->cjk ? 3 : 0);
		}
		[motion addObject:m];
	}
	NSMutableArray<NSMutableArray<NSArray<WLSlot *> *> *> *rows = [NSMutableArray arrayWithObject:[NSMutableArray array]];
	CGFloat x = 0;
	for (NSArray<WLSlot *> *w in words)
		for (id piece in WLWordWidth(w) > width ? (NSArray *)w : (NSArray *)@[ w ]) {
			NSArray<WLSlot *> *p = [piece isKindOfClass:NSArray.class] ? piece : @[ piece ];
			if (x > 0 && x + WLWordWidth(p) > width) {
				[rows addObject:[NSMutableArray array]];
				x = 0;
			}
			[rows.lastObject addObject:p];
			for (WLSlot *s in p) x += s->advance;
		}
	NSUInteger n = rows.count;
	if (n >= 2 && rows[n - 1].count == 1 && rows[n - 2].count >= 2) {
		NSMutableArray *last = [rows[n - 1] mutableCopy];
		[last insertObject:rows[n - 2].lastObject atIndex:0];
		if (WLRowWidth(last) <= width) {
			[rows[n - 2] removeLastObject];
			rows[n - 1] = last;
		}
	}

	CGFloat rowH = round(size * 1.235), lineH = ceil(CTFontGetAscent(b->font) + CTFontGetDescent(b->font) + CTFontGetLeading(b->font)), y = 0;
	for (NSArray<NSArray<WLSlot *> *> *row in rows) {
		x = right ? width - WLRowWidth(row) : 0;
		for (NSArray<WLSlot *> *w in row)
			for (WLSlot *s in w) {
				s->rect = CGRectMake(x, y + (rowH - lineH) / 2, s->textWidth, lineH);
				x += s->advance;
			}
		y += rowH;
	}
	b->height = y;
	b->rowH = rowH;
	b->ay = 0.3 * lineH;

	[WLCA(CATransaction) begin];
	[WLCA(CATransaction) setDisableActions:YES];
	b->glow = [WLCA(CALayer) layer];
	b->glow.frame = CGRectMake(-kPad, -kPad, width + 2 * kPad, y + 2 * kPad);
	b->glow.shadowColor = WLWhite(1);
	b->glow.shadowOffset = CGSizeZero;
	b->glow.shadowRadius = size * 0.3;
	CGFloat pad = ceil(0.25 * size), spad = ceil(0.7 * size);
	NSMutableArray<WLPiece *> *pieces = [NSMutableArray array];
	WLPiece *(^piece)(NSArray<WLSlot *> *, CGRect, BOOL) = ^WLPiece *(NSArray<WLSlot *> *slots, CGRect r, BOOL shine) {
		WLPiece *p = [WLPiece new];
		p->slots = slots;
		p->r = r;
		p->sc = 1;
		p->base = [WLCA(CALayer) layer];
		p->hi = [WLCA(CALayer) layer];
		p->base.frame = r;
		p->hi.frame = CGRectOffset(r, kPad, kPad);
		p->base.contentsScale = p->hi.contentsScale = gScale;
		[parent addSublayer:p->base];
		[b->glow addSublayer:p->hi];
		if (shine) {
			p->sr = CGRectInset(r, pad - spad, pad - spad);
			p->shine = [WLCA(CALayer) layer];
			p->shine.frame = p->sr;
			p->shine.contentsScale = gScale;
			p->shine.opacity = 0;
		}
		[pieces addObject:p];
		return p;
	};
	if (!motion.count) piece(b->slots, CGRectMake(-kPad, -kPad, width + 2 * kPad, y + 2 * kPad), NO);
	for (NSUInteger i = 0; i < motion.count; i++) {
		WLMotion *m = motion[i];
		NSMutableArray<WLPiece *> *mine = [NSMutableArray array];
		for (id part in m->glyph ? (NSArray *)words[i] : (NSArray *)@[ words[i] ]) {
			NSArray<WLSlot *> *slots = [part isKindOfClass:NSArray.class] ? part : @[ part ];
			CGRect bb = CGRectNull;
			for (WLSlot *s in slots) bb = CGRectUnion(bb, s->rect);
			[mine addObject:piece(slots, CGRectInset(bb, -pad, -pad), m->shine > 0)];
		}
		m->pieces = mine;
	}
	b->pieces = pieces;
	b->motion = motion.count ? motion : nil;
	[parent addSublayer:b->glow];
	for (WLPiece *p in pieces)
		if (p->shine) [parent addSublayer:p->shine];
	[WLCA(CATransaction) commit];
	return b;
}

// Blurred text is drawn as its own shadow: the glyphs land left of the bitmap and only the shadow, offset back, shows
static id WLTextImage(WLBlock *b, NSArray<WLSlot *> *slots, CGRect r, CGFloat alpha, CGFloat blur) {
	CGSize size = r.size;
	CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
	CGContextRef c = CGBitmapContextCreate(NULL, ceil(size.width * gScale), ceil(size.height * gScale), 8, 0, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
	CGColorSpaceRelease(cs);
	if (!c) return nil;
	CGContextScaleCTM(c, gScale, gScale);
	CGContextTranslateCTM(c, 0, size.height);
	CGContextScaleCTM(c, 1, -1);
	CGContextSetTextMatrix(c, CGAffineTransformMakeScale(1, -1));
	CGContextSetGrayFillColor(c, 1, alpha);
	CGFloat shift = 0;
	if (blur > 0) {
		shift = size.width + 4 * blur + 20;
		CGContextSetShadowWithColor(c, CGSizeMake(shift * gScale, 0), blur * gScale, WLWhite(1));
	}
	CGFloat ascent = CTFontGetAscent(b->font);
	for (WLSlot *s in slots) {
		CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:s->text attributes:b->attrs]);
		CGContextSetTextPosition(c, s->rect.origin.x - r.origin.x - shift, s->rect.origin.y - r.origin.y + ascent);
		CTLineDraw(line, c);
		CFRelease(line);
	}
	CGImageRef image = CGBitmapContextCreateImage(c);
	CGContextRelease(c);
	return CFBridgingRelease(image);
}

static CGFloat WLBaseAlpha(void) { return gUnsynced ? 1 : 0.3; }

static void WLBlockDraw(WLBlock *b, BOOL drawn) {
	if (!b || drawn == b->drawn) return;
	b->drawn = drawn;
	[WLCA(CATransaction) begin];
	[WLCA(CATransaction) setDisableActions:YES];
	for (WLPiece *p in b->pieces) {
		p->base.contents = drawn ? WLTextImage(b, p->slots, p->r, WLBaseAlpha(), b->blur) : nil;
		p->hi.contents = drawn && b->masked ? WLTextImage(b, p->slots, p->r, 1, 0) : nil;
		p->shine.contents = drawn && p->shine ? WLTextImage(b, p->slots, p->sr, 1, 0.3 * b->size) : nil;
	}
	[WLCA(CATransaction) commit];
}

static void WLBlockBlur(WLBlock *b, CGFloat blur) {
	if (!b || blur == b->blur) return;
	b->blur = blur;
	if (!b->drawn) return;
	[WLCA(CATransaction) begin];
	[WLCA(CATransaction) setDisableActions:YES];
	for (WLPiece *p in b->pieces) p->base.contents = WLTextImage(b, p->slots, p->r, WLBaseAlpha(), blur);
	[WLCA(CATransaction) commit];
}

static CGFloat WLWipeX(WLSlot *s, CGFloat p) { return -s->w - s->edge + p * (s->w + s->edge); }

static void WLMask(WLBlock *b) {
	b->masked = YES;
	CGFloat lineH = b->slots.count ? b->slots[0]->rect.size.height : 0;
	for (WLPiece *p in b->pieces) {
		id<WLLayer> mask = [WLCA(CALayer) layer];
		mask.frame = p->hi.bounds;
		NSArray<WLSlot *> *slots = p->slots;
		for (NSUInteger j = 0; j < slots.count; j++) {
			WLSlot *s = slots[j];
			BOOL openL = j == 0 || slots[j - 1]->advance > slots[j - 1]->textWidth + 0.5 || slots[j - 1]->rect.origin.y != s->rect.origin.y;
			BOOL openR = j + 1 == slots.count || s->advance > s->textWidth + 0.5 || slots[j + 1]->rect.origin.y != s->rect.origin.y;
			CGFloat l = openL ? s->inkL : 0;
			id<WLLayer> clip = [WLCA(CALayer) layer];
			s->w = (openR ? s->inkR : s->textWidth) - l;
			clip.frame = CGRectMake(s->rect.origin.x - p->r.origin.x + l, s->rect.origin.y - p->r.origin.y - (b->rowH - lineH) / 2, s->w, b->rowH);
			clip.masksToBounds = YES;
			[mask addSublayer:clip];
			s->edge = MIN(0.5 * s->w, 0.4 * b->rowH);
			s->midY = b->rowH / 2;
			CGFloat g = MAX(1, 2 * s->w + s->edge);
			s->wipe = [WLCA(CAGradientLayer) layer];
			s->wipe.bounds = CGRectMake(0, 0, g, b->rowH);
			s->wipe.anchorPoint = CGPointMake(0, 0.5);
			s->wipe.startPoint = CGPointMake(0, 0.5);
			s->wipe.endPoint = CGPointMake(1, 0.5);
			s->wipe.colors = @[ (__bridge id)WLWhite(1), (__bridge id)WLWhite(1), (__bridge id)WLWhite(0), (__bridge id)WLWhite(0) ];
			s->wipe.locations = @[ @0, @(s->w / g), @((s->w + s->edge) / g), @1 ];
			s->wipe.position = CGPointMake(WLWipeX(s, 0), s->midY);
			[clip addSublayer:s->wipe];
		}
		p->hi.mask = mask;
		if (b->drawn) p->hi.contents = WLTextImage(b, p->slots, p->r, 1, 0);
	}
}

static void WLMotionAt(WLMotion *w, NSUInteger i, double since, CGFloat em, CGFloat v[4]) {
	NSUInteger n = w->pieces.count;
	CGFloat dx = 0, dy = 0, sc = 1, shine = 0;
	if (since >= 0 && !w->glyph) dy = kLift * em * (since >= 2 ? 1 : 1 - WLOsc(since));
	else if (since >= 0) {
		double u = since - (i + 1) * w->spacing, rise = u >= w->run, bump = 0;
		if (u > 0 && u < w->run) {
			rise = w->cjk ? 1 - WLOsc(u) : WLRamp(u, w->settle);
			bump = WLRamp(u, w->settle) * (1 - WLRamp(u - w->hold, w->settle));
			double k = u / w->run;
			shine = w->shine * (k < 0.15 ? k / 0.15 * 0.8 : k < 0.3 ? 0.8 + (k - 0.15) / 0.15 * 0.2 : k < 0.6 ? 1 - (k - 0.3) / 0.3 * 0.7 : 0.3 * (1 - k) / 0.4);
		}
		dx = (i - (n - 1) / 2.0) * 0.05 * w->swell * bump * em;
		dy = (kLift * rise - 0.0625 * w->swell * bump) * em;
		sc = 1 + 0.1 * w->swell * bump;
	}
	v[0] = dx, v[1] = dy, v[2] = sc, v[3] = shine;
}

static NSValue *WLTransform(CGFloat dx, CGFloat dy, CGFloat sc, CGFloat ay) {
	WLT3D m = { sc, 0, 0, 0, 0, sc, 0, 0, 0, 0, 1, 0, dx, (1 - sc) * ay + dy, 0, 1 };
	return [NSValue valueWithBytes:&m objCType:@encode(WLT3D)];
}

static void WLPlace(WLBlock *b, WLPiece *p, CGFloat dx, CGFloat dy, CGFloat sc, CGFloat shine) {
	if (p->moving) {
		[p->base removeAnimationForKey:@"rise"];
		[p->hi removeAnimationForKey:@"rise"];
		[p->shine removeAnimationForKey:@"rise"];
		[p->shine removeAnimationForKey:@"shine"];
		p->moving = NO;
	} else if (fabs(dx - p->dx) < 0.005 && fabs(dy - p->dy) < 0.005 && fabs(sc - p->sc) < 0.0002 && fabs(shine - p->glow) < 0.005)
		return;
	p->dx = dx, p->dy = dy, p->sc = sc, p->glow = shine;
	NSValue *v = WLTransform(dx, dy, sc, b->ay);
	[(id)p->base setValue:v forKey:@"transform"];
	[(id)p->hi setValue:v forKey:@"transform"];
	if (!p->shine) return;
	[(id)p->shine setValue:v forKey:@"transform"];
	p->shine.opacity = shine;
}

static void WLAnimate(WLBlock *b, WLMotion *w, NSUInteger i, double since, double end, double now, double rate) {
	WLPiece *p = w->pieces[i];
	double from = MAX(0, since);
	NSUInteger n = (NSUInteger)ceil((end - from) * 30) + 1;
	NSMutableArray *tf = [NSMutableArray arrayWithCapacity:n], *op = p->shine ? [NSMutableArray arrayWithCapacity:n] : nil;
	CGFloat v[4];
	for (NSUInteger k = 0; k < n; k++) {
		WLMotionAt(w, i, from + (end - from) * k / (n - 1), b->size, v);
		[tf addObject:WLTransform(v[0], v[1], v[2], b->ay)];
		[op addObject:@(v[3])];
	}
	WLPlace(b, p, 0, kLift * b->size, 1, 0);
	id<WLCA> a = [WLCA(CAKeyframeAnimation) animationWithKeyPath:@"transform"];
	a.values = tf;
	a.beginTime = since >= 0 ? now : now - since / rate;
	a.duration = MAX(0.05, (end - from) / rate);
	a.fillMode = @"backwards";
	[p->base addAnimation:a forKey:@"rise"];
	[p->hi addAnimation:a forKey:@"rise"];
	if (p->shine) {
		[p->shine addAnimation:a forKey:@"rise"];
		id<WLCA> s = [WLCA(CAKeyframeAnimation) animationWithKeyPath:@"opacity"];
		s.values = op;
		s.beginTime = a.beginTime;
		s.duration = a.duration;
		s.fillMode = @"backwards";
		[p->shine addAnimation:s forKey:@"shine"];
	}
	p->moving = YES;
}

static void WLBlockMove(WLBlock *b, double t, double rate, BOOL simple) {
	BOOL animate = !simple && rate > 0;
	double now = WLMediaTime();
	CGFloat v[4];
	for (WLMotion *w in b->motion)
		for (NSUInteger i = 0; i < w->pieces.count; i++) {
			double since = t - w->start, end = w->glyph ? (i + 1) * w->spacing + w->run : 2;
			if (animate && since < end) {
				WLAnimate(b, w, i, since, end, now, rate);
				continue;
			}
			WLMotionAt(w, i, since, b->size, v);
			WLPlace(b, w->pieces[i], v[0], v[1], v[2], v[3]);
		}
	b->rest = 0;
}

static void WLBlockRest(WLBlock *b, NSInteger want, double t, double rate, BOOL simple) {
	if (!b || !b->motion || b->rest == want) return;
	double cur = simple || rate <= 0 ? NAN : WLMediaTime() - t / rate;
	BOOL keep = b->rest == 0 && want > 0 && fabs(cur - b->anchor) < 0.15;
	b->rest = want;
	if (keep) return;
	[WLCA(CATransaction) begin];
	[WLCA(CATransaction) setDisableActions:YES];
	for (WLPiece *p in b->pieces) WLPlace(b, p, 0, want > 0 ? kLift * b->size : 0, 1, 0);
	[WLCA(CATransaction) commit];
}

// Each syllable's sweep is one Core Animation scheduled ahead, so it runs with no per-frame work.
// Simple (Always On, Low Power Mode): whole syllables light up, no glow.
static void WLBlockUpdate(WLBlock *b, double t, double rate, BOOL simple) {
	if (!b) return;
	b->gen++;
	[WLCA(CATransaction) begin];
	[WLCA(CATransaction) setDisableActions:YES];
	if (!b->masked) WLMask(b);
	[b->glow removeAnimationForKey:@"opacity"];
	b->glow.opacity = 1;
	double now = WLMediaTime(), anchor = simple || rate <= 0 ? NAN : now - t / rate;
	BOOL same = !isnan(anchor) && !isnan(b->anchor) && fabs(anchor - b->anchor) < 0.15, lit = NO;
	for (WLSlot *s in b->slots) {
		double len = s->syl.end - s->syl.start, from = s->syl.start + s->a0 * len, span = (s->a1 - s->a0) * len;
		BOOL step = simple || len <= 0.01;
		CGFloat p = step ? t >= s->syl.start : MAX(0, MIN(1, (t - from) / MAX(0.001, span)));
		lit |= p > 0;
		if (same && !step) continue;
		[s->wipe removeAnimationForKey:@"wipe"];
		if (step || isnan(anchor) || p >= 1) {
			s->wipe.position = CGPointMake(WLWipeX(s, p), s->midY);
			continue;
		}
		id<WLCA> a = [WLCA(CABasicAnimation) animationWithKeyPath:@"position.x"];
		a.fromValue = @(WLWipeX(s, p));
		a.toValue = @(WLWipeX(s, 1));
		a.beginTime = p > 0 ? now : now + (from - t) / rate;
		a.duration = MAX(0.05, span * (1 - p) / rate);
		a.fillMode = @"backwards";
		[s->wipe addAnimation:a forKey:@"wipe"];
		s->wipe.position = CGPointMake(WLWipeX(s, 1), s->midY);
	}
	if (!same && b->motion) WLBlockMove(b, t, rate, simple);
	if (!same) b->anchor = anchor;
	b->glow.shadowOpacity = lit && !simple ? kGlow : 0;
	[WLCA(CATransaction) commit];
}

static void WLBlockFade(WLBlock *b, BOOL simple, BOOL finish) {
	if (!b || !b->masked) return;
	NSUInteger gen = ++b->gen;
	void (^reset)(void) = ^{
		if (gen != b->gen) return;
		[WLCA(CATransaction) begin];
		[WLCA(CATransaction) setDisableActions:YES];
		for (WLSlot *s in b->slots) {
			[s->wipe removeAnimationForKey:@"wipe"];
			s->wipe.position = CGPointMake(WLWipeX(s, 0), s->midY);
		}
		b->glow.shadowOpacity = 0;
		[b->glow removeAnimationForKey:@"opacity"];
		b->glow.opacity = 1;
		b->anchor = NAN;
		[WLCA(CATransaction) commit];
	};
	if (simple) {
		reset();
		return;
	}
	[WLCA(CATransaction) begin];
	[WLCA(CATransaction) setDisableActions:YES];
	for (WLSlot *s in finish ? b->slots : nil) {
		[s->wipe removeAnimationForKey:@"wipe"];
		s->wipe.position = CGPointMake(WLWipeX(s, 1), s->midY);
	}
	[WLCA(CATransaction) commit];
	[WLCA(CATransaction) begin];
	[WLCA(CATransaction) setAnimationDuration:0.5];
	b->glow.opacity = 0;
	[WLCA(CATransaction) commit];
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), reset);
}

@interface WLRow : NSObject {
@public
	RLLine *line;
	id<WLView> view, bgBox, trBox;
	WLBlock *main, *bg, *tr;
	CGFloat bgH, trH, trPad, top;
	double doneAt;
	BOOL active;
}
@end
@implementation WLRow
@end

static WLRow *WLRowMake(RLLine *line, CGFloat width, CGFloat size) {
	WLRow *r = [WLRow new];
	r->line = line;
	r->view = [WLClass(UIView) new];
	r->view.userInteractionEnabled = NO;
	NSInteger rise = RLBool(@"rise", YES);
	r->main = WLBlockMake(line.main, size, YES, width, line.right, r->view.layer, rise);
	CGFloat small = round(size * 0.65);
	if (line.bg.count) {
		CGFloat pad = round(small * 0.15);
		r->bgBox = [WLClass(UIView) new];
		r->bgBox.alpha = 0;
		r->bg = WLBlockMake(line.bg, small, NO, width, line.right, r->bgBox.layer, rise ? 2 : 0);
		r->bgBox.frame = CGRectMake(0, r->main->height + pad, width, r->bg->height);
		[r->view addSubview:r->bgBox];
		r->bgH = pad + r->bg->height;
	}
	NSArray<RLSyl *> *tr = RLTrFor(line);
	if (tr.count) {
		r->trPad = round(small * 0.3);
		r->trBox = [WLClass(UIView) new];
		r->tr = WLBlockMake(tr, small, NO, width, line.right, r->trBox.layer, 0);
		r->trBox.frame = CGRectMake(0, r->main->height + r->trPad, width, r->tr->height);
		[r->view addSubview:r->trBox];
		r->trH = r->trPad + r->tr->height;
	}
	r->view.layer.anchorPoint = CGPointMake(line.right ? 1 : 0, 0.5);
	r->view.bounds = CGRectMake(0, 0, width, r->main->height + r->trH);
	r->view.alpha = 0.7;
	r->view.transform = CGAffineTransformMakeScale(0.96, 0.96);
	return r;
}

static CGFloat WLRowHeight(WLRow *r) { return r->main->height + r->trH + (r->active ? r->bgH : 0); }

static void WLRowActive(WLRow *r, BOOL active, BOOL simple, double t) {
	if (active == r->active) return;
	r->active = active;
	void (^look)(void) = ^{
		r->view.alpha = active ? 1 : 0.7;
		r->view.transform = active ? CGAffineTransformIdentity : CGAffineTransformMakeScale(0.96, 0.96);
	};
	void (^boxes)(void) = ^{
		r->bgBox.alpha = active;
		r->trBox.frame = (CGRect){ CGPointMake(0, r->main->height + (active ? r->bgH : 0) + r->trPad), r->trBox.frame.size };
	};
	if (simple) {
		[WLUIView performWithoutAnimation:^{
			look();
			boxes();
		}];
	} else {
		// UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
		[WLUIView animateWithDuration:0.5 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0 options:(1 << 1) | (1 << 2) animations:look completion:nil];
		[WLUIView animateWithDuration:0.5 animations:boxes];
	}
	if (!active) {
		BOOL finish = t >= r->line.start;
		r->doneAt = WLMediaTime();
		WLBlockFade(r->main, simple, finish);
		WLBlockFade(r->bg, simple, finish);
		WLBlockFade(r->tr, simple, finish);
	}
}

static NSMutableArray<WLRow *> *gRows;
static NSIndexSet *gActive;
static NSInteger gBrk = -1;
static BOOL gBrkOpen;
static id<WLView> gBreak, gStatus, gCredit;
static NSArray<id<WLLayer>> *gBreakDots;
static CGFloat gWidth, gGap, gHeight;
static CGSize gBuiltSize;

static void WLBreakMake(CGFloat size) {
	CGFloat d = round(size * 0.42), gap = round(d * 0.6), h = round(size * 1.235);
	gBreak = [WLClass(UIView) new];
	gBreak.userInteractionEnabled = NO;
	gBreak.bounds = CGRectMake(0, 0, 3 * d + 2 * gap, h);
	NSMutableArray *dots = [NSMutableArray array];
	for (NSInteger i = 0; i < 3; i++) {
		id<WLLayer> dot = [WLCA(CALayer) layer];
		dot.frame = CGRectMake(i * (d + gap), (h - d) / 2, d, d);
		dot.cornerRadius = d / 2;
		dot.backgroundColor = WLWhite(1);
		[gBreak.layer addSublayer:dot];
		[dots addObject:dot];
	}
	gBreakDots = dots;
}

static double WLSmooth(double p) {
	p = MAX(0, MIN(1, p));
	return p * p * (3 - 2 * p);
}

static void WLBreakUpdate(double t, double s, double e, BOOL simple) {
	double leave = e - kBreakClose - kBreakOut, in = MAX(0, MIN(1, (t - s - kBreakWait) / kBreakIn));
	double scale = simple ? 1 : (1 - pow(1 - in, 3)) * (1 + 0.02 * sin((t - s) * M_PI * 2 / 3)), alpha = simple ? 1 : MIN(1, in * 2);
	if (t > leave && !simple) {
		double p = (t - leave) / kBreakOut, shrink = WLSmooth((p - 0.35) / 0.65);
		scale *= p < 0.35 ? 1 + 0.15 * WLSmooth(p / 0.35) : 1.15 * (1 - shrink);
		alpha *= 1 - shrink;
	}
	double third = MAX(0.01, (leave - s) / 3);
	[WLCA(CATransaction) begin];
	[WLCA(CATransaction) setDisableActions:YES];
	gBreak.transform = CGAffineTransformMakeScale(MAX(scale, 0.001), MAX(scale, 0.001));
	gBreak.alpha = alpha;
	for (NSUInteger i = 0; i < gBreakDots.count; i++) gBreakDots[i].opacity = 0.3 + 0.7 * MAX(0, MIN(1, (t - s - i * third) / third));
	[WLCA(CATransaction) commit];
}

static void WLRelayout(void) {
	CGFloat y = 0;
	for (NSUInteger i = 0; i < gRows.count; i++) {
		WLRow *r = gRows[i];
		if (gBrkOpen && (NSInteger)i == gBrk) {
			CGSize s = gBreak.bounds.size;
			CGPoint c = CGPointMake(r->line.right ? kSide + gWidth - s.width / 2 : kSide + s.width / 2, y + s.height / 2);
			[WLUIView performWithoutAnimation:^{ gBreak.center = c; }];
			y += s.height + gGap;
		}
		r->top = y;
		CGFloat h = WLRowHeight(r);
		r->view.bounds = CGRectMake(0, 0, gWidth, h);
		r->view.center = CGPointMake(r->line.right ? kSide + gWidth : kSide, y + h / 2);
		y += h + gGap;
	}
	if (gCredit) {
		gCredit.frame = CGRectMake(kSide, y, gWidth, [gCredit sizeThatFits:CGSizeMake(gWidth, CGFLOAT_MAX)].height);
		y += gCredit.frame.size.height;
	}
	gHeight = y;
}

static void WLScrollTo(BOOL animated, BOOL bounce, BOOL simple) {
	CGFloat W = gPage.bounds.size.width, H = gPage.bounds.size.height;
	WLRow *r = gFocus >= 0 && gFocus < (NSInteger)gRows.count ? gRows[gFocus] : gRows.firstObject;
	CGFloat mid = gBrkOpen && gFocus == gBrk ? gBreak.center.y : r ? r->top + WLRowHeight(r) / 2 : 0;
	CGRect to = CGRectMake(0, round(H * kFocus - mid), W, MAX(H, gHeight));
	CGFloat delta = gText.frame.origin.y - to.origin.y;
	if (!animated || simple || fabs(delta) < 2) {
		[gText.layer removeAllAnimations];
		[WLUIView performWithoutAnimation:^{ gText.frame = to; }];
		return;
	}
	if (!bounce) {
		[WLUIView animateWithDuration:0.8 delay:0 usingSpringWithDamping:1 initialSpringVelocity:0 options:(1 << 1) | (1 << 2) animations:^{ gText.frame = to; } completion:nil];
		return;
	}
	// Perigee Lyrics' bounce: the lines below the new one follow it up one after another
	[gText.layer removeAllAnimations];
	[WLUIView performWithoutAnimation:^{ gText.frame = to; }];
	static NSUInteger n;
	NSString *key = [NSString stringWithFormat:@"bounce%lu", (unsigned long)++n];
	id curve = [WLCA(CAMediaTimingFunction) functionWithControlPoints:0.41 :0 :0.12 :0.99];
	double now = WLMediaTime();
	CGFloat top = -to.origin.y - fabs(delta) - 60, bottom = -to.origin.y + H + 60;
	id (^wave)(NSInteger) = ^id(NSInteger i) {
		id<WLCA> a = [WLCA(CABasicAnimation) animationWithKeyPath:@"position.y"];
		a.additive = YES;
		a.fromValue = @(delta);
		a.toValue = @0;
		a.duration = 0.4;
		a.beginTime = now + MAX(0, i - gFocus) * 0.03;
		a.fillMode = @"backwards";
		a.timingFunction = curve;
		return a;
	};
	for (NSInteger i = 0; i < (NSInteger)gRows.count; i++) {
		WLRow *row = gRows[i];
		if (row->top + WLRowHeight(row) < top || row->top > bottom) continue;
		[row->view.layer addAnimation:wave(i) forKey:key];
	}
	if (gCredit && CGRectGetMaxY(gCredit.frame) >= top && gCredit.frame.origin.y <= bottom) [gCredit.layer addAnimation:wave((NSInteger)gRows.count - 1) forKey:key];
}

static void WLBuild(void) {
	for (WLRow *r in gRows) [r->view removeFromSuperview];
	[gBreak removeFromSuperview];
	[gCredit removeFromSuperview];
	[gStatus removeFromSuperview];
	gRows = [NSMutableArray array];
	gActive = [NSIndexSet indexSet];
	gBreak = gCredit = gStatus = nil;
	gBrk = -1;
	gBrkOpen = NO;
	gFocus = -2;
	gUnsynced = gLines.count && [[gLines valueForKeyPath:@"@max.start"] doubleValue] <= 0;
	gScale = MAX(2, gWindow.layer.contentsScale);
	gBuiltSize = gPage.bounds.size;
	gWidth = gBuiltSize.width - 2 * kSide;
	gGap = round(kFont * 0.6);
	if (!gLines.count) {
		BOOL ko = [NSLocale.preferredLanguages.firstObject hasPrefix:@"ko"];
		gStatus = WLNewLabel(kFont);
		gStatus.text = gLines ? (ko ? @"가사 없음" : @"No lyrics") : (ko ? @"가사 불러오는 중…" : @"Loading lyrics…");
		gStatus.frame = CGRectMake(kSide, 0, gWidth, [gStatus sizeThatFits:CGSizeMake(gWidth, CGFLOAT_MAX)].height);
		[gText addSubview:gStatus];
		gHeight = gStatus.frame.size.height;
		[WLUIView performWithoutAnimation:^{ gText.frame = CGRectMake(0, round(gBuiltSize.height * kFocus - gHeight / 2), gBuiltSize.width, gBuiltSize.height); }];
		return;
	}
	for (RLLine *l in gLines) {
		WLRow *r = WLRowMake(l, gWidth, kFont);
		if (gUnsynced) WLRowActive(r, YES, YES, 0);
		[gText addSubview:r->view];
		[gRows addObject:r];
	}
	WLBreakMake(kFont);
	gBreak.hidden = YES;
	[gText addSubview:gBreak];
	NSString *credit = RLCredit(gLines).string;
	if (credit.length) {
		gCredit = WLNewLabel(11);
		gCredit.text = credit;
		gCredit.alpha = 0.32;
		[gText addSubview:gCredit];
	}
	[WLUIView performWithoutAnimation:^{ WLRelayout(); }];
	WLScrollTo(NO, NO, YES);
	WLInvalidate();
}

static void WLRender(double t, double rate, BOOL simple) {
	if (!gRows.count) return;
	NSMutableIndexSet *active = [NSMutableIndexSet indexSet];
	NSInteger last = -1, brk = -1;
	double sungTo = 0, bs = 0, be = 0;
	for (NSUInteger i = 0; i < gRows.count && !gUnsynced; i++) {
		RLLine *l = gRows[i]->line;
		double next = i + 1 < gRows.count ? gRows[i + 1]->line.start : INFINITY;
		if (t >= l.start && t < MAX(l.end, MIN(l.end + 2.5, next))) [active addIndex:i];
		if (t >= l.start) last = i;
		if (brk < 0 && t >= sungTo && t < l.start && l.start - sungTo >= kBreakMin) brk = i, bs = sungTo, be = l.start;
		sungTo = MAX(sungTo, l.end);
	}
	if (brk >= 0) [active removeAllIndexes];
	BOOL open = brk >= 0 && t < be - kBreakClose, moved = open != gBrkOpen || (open && brk != gBrk);
	gBrk = brk;
	gBrkOpen = open;
	gBreak.hidden = !open;
	if (open) WLBreakUpdate(t, bs, be, simple);
	__block BOOL resized = NO;
	[gActive enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
		if ([active containsIndex:i] || i >= gRows.count) return;
		CGFloat before = WLRowHeight(gRows[i]);
		WLRowActive(gRows[i], NO, simple, t);
		resized |= WLRowHeight(gRows[i]) != before;
	}];
	[active enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
		WLRow *r = gRows[i];
		CGFloat before = WLRowHeight(r);
		WLRowActive(r, YES, simple, t);
		resized |= WLRowHeight(r) != before;
		WLBlockUpdate(r->main, t, rate, simple);
		WLBlockUpdate(r->bg, t, rate, simple);
		WLBlockUpdate(r->tr, INFINITY, rate, YES);
	}];
	gActive = active;

	static const CGFloat kBlurEm[] = { 0, 0.035, 0.05, 0.06, 0.07 };
	NSInteger from = active.count ? (NSInteger)active.firstIndex : last;
	CGFloat y = -gText.frame.origin.y, H = gPage.bounds.size.height;
	for (NSUInteger i = 0; i < gRows.count; i++) {
		WLRow *r = gRows[i];
		NSInteger d = brk >= 0 ? MIN(4, (NSInteger)i >= brk ? (NSInteger)i - brk + open : brk - (NSInteger)i)
		            : [active containsIndex:i] ? 0 : MIN(4, labs((NSInteger)i - from));
		CGFloat blur = simple || gUnsynced || (last < 0 && brk < 0) || WLMediaTime() - r->doneAt < 0.5 ? 0 : round(kBlurEm[d] * kFont * 2) / 2;
		BOOL drawn = r->top + WLRowHeight(r) >= y - H && r->top <= y + 2 * H;
		if (![active containsIndex:i]) {
			NSInteger want = t >= r->line.start ? 1 : -1;
			WLBlockRest(r->main, want, t, rate, simple);
			WLBlockRest(r->bg, want, t, rate, simple);
		}
		WLBlock *blocks[] = { r->main, r->bg, r->tr };
		for (int k = 0; k < 3; k++) {
			WLBlockBlur(blocks[k], blur);
			WLBlockDraw(blocks[k], drawn);
		}
	}
	if (resized || moved) {
		if (simple) [WLUIView performWithoutAnimation:^{ WLRelayout(); }];
		else [WLUIView animateWithDuration:resized || open ? 0.5 : 0.3 animations:^{ WLRelayout(); }];
		if (gFocus >= 0) WLScrollTo(YES, NO, simple);
	}
	NSInteger focus = brk >= 0 ? brk : from;
	if (focus != gFocus) {
		BOOL bounce = gFocus >= 0 && focus > gFocus && focus - gFocus <= 2 && active.count <= 1;
		BOOL animated = gFocus != -2;
		gFocus = focus;
		WLScrollTo(animated, bounce, simple);
	}
}

static BOOL WLSimple(void) {
	id<WLApp> app = [(Class<WLApp>)WLClass(UIApplication) sharedApplication];
	NSProcessInfo *info = NSProcessInfo.processInfo;
	BOOL low = [info respondsToSelector:@selector(isLowPowerModeEnabled)] && ((BOOL (*)(id, SEL))objc_msgSend)(info, @selector(isLowPowerModeEnabled));
	return low || app.applicationState != 0;
}

static void WLShowPage(double t, BOOL simple) {
	if (!gPage || gProgress <= 0 || gPhoneMode) {
		gShown = NO;
		return;
	}
	id want = gLines ?: @"loading";
	if (want != gBuiltFor || !CGSizeEqualToSize(gBuiltSize, gPage.bounds.size)) {
		gBuiltFor = want;
		WLBuild();
	}
	if (!gShown && gFocus >= 0) gFocus = -2;
	gShown = YES;
	WLRender(t, gPlayer.rate, simple);
}

static double WLUptime(void) { return NSProcessInfo.processInfo.systemUptime; }

static double WLPlayback(void) {
	static double rawT, rawAt;
	id<WLPlayer> p = gPlayer;
	CMTime now = p.currentTime;
	double raw = now.timescale ? (double)now.value / now.timescale : 0, wall = NSProcessInfo.processInfo.systemUptime;
	if (raw != rawT || p.timeControlStatus != 2) rawT = raw, rawAt = wall;
	return raw + (wall - rawAt) * p.rate;
}

static double WLLyricTime(void) { return WLPlayback() + RLNum(@"offsetMs", 0) / 1000.0; }

static id gTimeline;
static __weak id gScene;
static unsigned long gTimelineCalls, gFrameCalls;
static IMP gOrigTimelines, gOrigFrame, gOrigFrameDone;

static NSArray *WLAddTimeline(NSArray *timelines) {
	gTimelineCalls++;
	if (!gTimeline) gTimeline = [(Class<WLAlwaysOn>)WLClass(BLSAlwaysOnTimeline) timelineWithUpdateInterval:1 startDate:NSDate.date identifier:@"TidalWatchLyrics" configure:nil];
	if (!gTimeline || [timelines containsObject:gTimeline]) return timelines;
	return [timelines ?: @[] arrayByAddingObject:gTimeline];
}

static void WLFrame(id<WLAlwaysOn> spec) {
	gFrameCalls++;
	NSDate *at = [(NSDateInterval *)spec.presentationInterval startDate];
	double t = WLLyricTime() + (at ? at.timeIntervalSinceNow * gPlayer.rate : 0);
	WLShowPage(t, YES);
}

static id WLTimelines(id self, SEL cmd, id interval) { return WLAddTimeline(((id (*)(id, SEL, id))gOrigTimelines)(self, cmd, interval)); }
static void WLFrameHook(id self, SEL cmd, id spec) {
	WLFrame(spec);
	((void (*)(id, SEL, id))gOrigFrame)(self, cmd, spec);
}
static void WLFrameHookDone(id self, SEL cmd, id spec, id done) {
	WLFrame(spec);
	((void (*)(id, SEL, id, id))gOrigFrameDone)(self, cmd, spec, done);
}

static void WLHook(Class c, SEL sel, IMP mine, IMP *orig) {
	Method m = class_getInstanceMethod(c, sel);
	if (m) *orig = class_replaceMethod(c, sel, mine, method_getTypeEncoding(m)) ?: method_getImplementation(m);
}

static NSString *gHooked = @"-";

static void WLHookAlwaysOn(id<WLAlwaysOn> w) {
	id<WLAlwaysOn> root = [(id)w respondsToSelector:@selector(rootViewController)] ? w.rootViewController : nil;
	if (!root || gOrigFrame || gOrigFrameDone) return;
	NSArray *observers = [(id)root respondsToSelector:@selector(_effectiveControllersForAlwaysOnTimelines)] ? root._effectiveControllersForAlwaysOnTimelines : nil;
	Class c = object_getClass(observers.firstObject ?: root);
	WLHook(c, @selector(_timelinesForDateInterval:), (IMP)WLTimelines, &gOrigTimelines);
	WLHook(c, @selector(_updateWithFrameSpecifier:), (IMP)WLFrameHook, &gOrigFrame);
	WLHook(c, NSSelectorFromString(@"_updateWithFrameSpecifier:completion:"), (IMP)WLFrameHookDone, &gOrigFrameDone);
	gHooked = [NSString stringWithFormat:@"%@ %lu %d%d%d", NSStringFromClass(c), (unsigned long)observers.count, !!gOrigTimelines, !!gOrigFrame, !!gOrigFrameDone];
	if ([(id)w respondsToSelector:@selector(windowScene)]) gScene = w.windowScene;
	WLLog(@"always on: %@", gHooked);
}

static void WLInvalidate(void) {
	id<WLAlwaysOn> scene = gScene;
	id<WLAlwaysOn> env = [(id)scene respondsToSelector:@selector(_backlightSceneEnvironment)] ? scene._backlightSceneEnvironment : nil;
	if ([(id)env respondsToSelector:@selector(invalidateAllTimelinesForReason:)]) [env invalidateAllTimelinesForReason:@"TidalWatchLyrics"];
}

static NSString *gNowKey;
static id gArtwork;
static double gNowT, gNowAt, gNowRate;

// TIDAL's watch app never fills Now Playing, so the Smart Stack shows a bare "TIDAL" with no title, artwork or progress
static void WLNowPlaying(NSDictionary *info, id<WLPlayer> p) {
	id<WLNowPlaying> center = [(Class<WLNowPlaying>)WLClass(MPNowPlayingInfoCenter) defaultCenter];
	NSString *key = info ? [NSString stringWithFormat:@"%@\n%@", info[@"title"], info[@"artist"]] : nil;
	if (!center || (!key && !gNowKey)) return;
	if (!key) {
		center.nowPlayingInfo = nil;
		gNowKey = nil;
		return;
	}
	double t = WLPlayback(), rate = p.rate, now = NSProcessInfo.processInfo.systemUptime;
	BOOL fresh = ![key isEqualToString:gNowKey];
	if (!fresh && rate == gNowRate && fabs(gNowT + (now - gNowAt) * gNowRate - t) < 1.5) return;
	if (fresh) {
		gArtwork = nil;
		NSString *image = [info[@"image"] stringByReplacingOccurrencesOfString:@"-" withString:@"/"];
		NSURL *url = image.length ? [NSURL URLWithString:[NSString stringWithFormat:@"https://resources.tidal.com/images/%@/320x320.jpg", image]] : nil;
		if (url) [[NSURLSession.sharedSession dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
			id img = data ? [(Class<WLNowPlaying>)WLClass(UIImage) imageWithData:data] : nil;
			if (img) dispatch_async(dispatch_get_main_queue(), ^{
				if (![key isEqualToString:gNowKey]) return;
				gArtwork = [[WLClass(MPMediaItemArtwork) alloc] initWithBoundsSize:CGSizeMake(320, 320) requestHandler:^id(CGSize size) { return img; }];
				gNowRate = -1;
			});
		}] resume];
	}
	NSMutableDictionary *d = [@{ @"title" : info[@"title"], @"artist" : info[@"artist"], @"playbackDuration" : info[@"duration"],
		                         @"MPNowPlayingInfoPropertyElapsedPlaybackTime" : @(t), @"MPNowPlayingInfoPropertyPlaybackRate" : @(rate) } mutableCopy];
	if ([info[@"album"] length]) d[@"albumTitle"] = info[@"album"];
	if (gArtwork) d[@"artwork"] = gArtwork;
	center.nowPlayingInfo = d;
	gNowKey = key, gNowT = t, gNowAt = now, gNowRate = rate;
}

@protocol WLScroll <WLView>
@property (nonatomic) CGSize contentSize;
- (void)setContentOffset:(CGPoint)offset animated:(BOOL)animated;
@end

@protocol WLTap <NSObject>
- (instancetype)initWithTarget:(id)target action:(SEL)action;
- (CGPoint)locationInView:(id<WLView>)view;
@end

@interface WLLink : NSObject <WCSessionDelegate>
@end

static WLLink *gLink;
static BOOL gForceTr, gAsking;
static NSDictionary *gPhone;
static NSArray<NSArray<NSString *> *> *gPhoneItems;
static double gPhoneAt, gAskAt;
static id<WLScroll> gQueue;
static id<WLView> gQueueList;
static id gQueueBuiltFor;
static const CGFloat kQRow = 40, kQHead = 26;

static WCSession *WLSession(void) {
	WCSession *s = [WLClass(WCSession) defaultSession];
	return s.activationState == WCSessionActivationStateActivated ? s : nil;
}

static id WLAliasPicks(id picks) {
	if (![picks isKindOfClass:NSDictionary.class]) return picks;
	NSMutableDictionary *d = [picks mutableCopy];
	for (NSString *k in picks) {
		NSMutableArray *parts = [[k componentsSeparatedByString:@"\n"] mutableCopy];
		if (parts.count < 2) continue;
		NSString *first = [[parts[1] componentsSeparatedByString:@", "].firstObject componentsSeparatedByString:@" & "].firstObject;
		if ([first isEqualToString:parts[1]]) continue;
		parts[1] = first;
		NSString *alias = [parts componentsJoinedByString:@"\n"];
		if (!picks[alias]) d[alias] = picks[k];
	}
	return d;
}

static void WLApplySettings(NSDictionary *ctx) {
	NSUserDefaults *u = RLDefaults;
	NSDictionary *have = [u persistentDomainForName:NSBundle.mainBundle.bundleIdentifier];
	NSMutableDictionary *want = [NSMutableDictionary dictionary];
	for (NSString *k in ctx)
		if (RLWatchSynced(k)) want[k] = [k isEqualToString:@"rl.picks"] || [k isEqualToString:@"rl.trPicks"] ? WLAliasPicks(ctx[k]) : ctx[k];
	NSMutableSet<NSString *> *changed = [NSMutableSet set];
	for (NSString *k in have)
		if (RLWatchSynced(k) && !want[k]) [u removeObjectForKey:k], [changed addObject:k];
	for (NSString *k in want)
		if (![have[k] isEqual:want[k]]) [u setObject:want[k] forKey:k], [changed addObject:k];
	if (!changed.count) return;
	WLLog(@"phone settings: %@", [changed.allObjects componentsJoinedByString:@" "]);
	BOOL refetch = [changed intersectsSet:[NSSet setWithArray:@[ @"rl.romanize", @"rl.brackets", @"rl.spicyKey", @"rl.picks" ]]];
	BOOL tr = [changed intersectsSet:[NSSet setWithArray:@[ @"rl.tr", @"rl.trLang", @"rl.trPicks" ]]];
	if (refetch) RLClearCache();
	if (refetch || tr) gKey = nil, gForceTr = tr;
	gBuiltFor = nil;
}

static void WLPhoneReply(NSDictionary *r) {
	if (![r isKindOfClass:NSDictionary.class]) return;
	if ([r[@"items"] isKindOfClass:NSArray.class]) gPhoneItems = r[@"items"];
	gPhone = r;
	gPhoneAt = WLUptime();
}

static void WLAskPhone(NSDictionary *extra) {
	WCSession *s = WLSession();
	if (!s || !s.reachable || (gAsking && !extra)) return;
	gAsking = YES;
	gAskAt = WLUptime();
	NSMutableDictionary *m = [NSMutableDictionary dictionaryWithObject:@1 forKey:@"q"];
	if (gPhone[@"sig"] && gPhoneItems) m[@"sig"] = gPhone[@"sig"];
	[m addEntriesFromDictionary:extra];
	[s sendMessage:m replyHandler:^(NSDictionary *r) {
		dispatch_async(dispatch_get_main_queue(), ^{ gAsking = NO; WLPhoneReply(r); });
	} errorHandler:^(NSError *e) {
		dispatch_async(dispatch_get_main_queue(), ^{ gAsking = NO; WLLog(@"phone: %@", e.localizedDescription); });
	}];
}

static BOOL WLPhoneOn(void) { return [gPhone[@"on"] boolValue] && gPhoneItems.count && WLUptime() - gPhoneAt < 10; }

static NSInteger WLQueueCurrent(void) { return [gPhone[@"pos"] integerValue] - [gPhone[@"from"] integerValue]; }

static void WLQueueFocus(BOOL animated) {
	CGFloat H = gQueue.bounds.size.height, total = gQueueList.frame.size.height;
	CGFloat y = MIN(MAX(0, kQHead + WLQueueCurrent() * kQRow - kQRow), MAX(0, total - H));
	if ([(id)gQueue respondsToSelector:@selector(setContentOffset:animated:)]) [gQueue setContentOffset:CGPointMake(0, y) animated:animated];
	else gQueueList.frame = CGRectMake(0, -y, gQueueList.frame.size.width, total);
}

static void WLQueueBuild(void) {
	for (id<WLView> v in gQueueList.subviews.copy) [v removeFromSuperview];
	CGFloat W = gPage.bounds.size.width, w = W - 2 * kSide;
	NSInteger cur = WLQueueCurrent();
	id<WLView> head = WLNewLabel(13);
	head.text = @"iPhone";
	head.alpha = 0.5;
	head.frame = CGRectMake(kSide, 4, w, kQHead - 4);
	[gQueueList addSubview:head];
	Class<WLUIClasses> color = (Class<WLUIClasses>)WLClass(UIColor);
	for (NSUInteger i = 0; i < gPhoneItems.count; i++) {
		NSArray *it = gPhoneItems[i];
		CGFloat y = kQHead + i * kQRow;
		if ((NSInteger)i == cur) {
			id<WLView> pill = [WLClass(UIView) new];
			pill.frame = CGRectMake(2, y, W - 4, kQRow - 2);
			pill.backgroundColor = [color colorWithWhite:1 alpha:0.18];
			pill.layer.cornerRadius = 8;
			pill.userInteractionEnabled = NO;
			[gQueueList addSubview:pill];
		}
		id<WLView> t = WLNewLabel(15), a = WLNewLabel(12);
		t.numberOfLines = a.numberOfLines = 1;
		t.text = it.count > 0 ? it[0] : @"";
		a.text = it.count > 1 ? it[1] : @"";
		t.frame = CGRectMake(kSide, y + 3, w, 19);
		a.frame = CGRectMake(kSide, y + 22, w, 15);
		t.alpha = (NSInteger)i == cur ? 1 : 0.7;
		a.alpha = 0.5;
		[gQueueList addSubview:t];
		[gQueueList addSubview:a];
	}
	CGFloat total = kQHead + gPhoneItems.count * kQRow + kSide;
	gQueueList.frame = CGRectMake(0, 0, W, total);
	if ([(id)gQueue respondsToSelector:@selector(setContentSize:)]) gQueue.contentSize = CGSizeMake(W, total);
	WLQueueFocus(NO);
}

static void WLQueueSet(BOOL phone) {
	if (phone != gPhoneMode) WLLog(@"phone queue %@, on player %d", phone ? @"shown" : @"hidden", gWindow ? WLOnPlayer(gWindow, gWindow, 0) : -1);
	gPhoneMode = phone;
	gText.hidden = phone;
	gQueue.hidden = !phone;
	if (!phone || !gQueue || gProgress <= 0) return;
	gQueue.frame = gPage.bounds;
	id want = @[ gPhoneItems, gPhone[@"pos"] ?: @-1, @(gPage.bounds.size.width) ];
	if ([want isEqual:gQueueBuiltFor]) return;
	gQueueBuiltFor = want;
	WLQueueBuild();
}

@implementation WLLink
- (void)session:(WCSession *)s activationDidCompleteWithState:(WCSessionActivationState)state error:(NSError *)error {
	WLLog(@"phone link %ld %@", (long)state, error.localizedDescription ?: @"");
	NSDictionary *ctx = s.receivedApplicationContext;
	dispatch_async(dispatch_get_main_queue(), ^{ WLApplySettings(ctx); });
}

- (void)session:(WCSession *)s didReceiveApplicationContext:(NSDictionary *)ctx {
	dispatch_async(dispatch_get_main_queue(), ^{ WLApplySettings(ctx); });
}

- (void)tap:(id<WLTap>)g {
	NSInteger i = (NSInteger)floor(([g locationInView:gQueueList].y - kQHead) / kQRow);
	if (i < 0 || i >= (NSInteger)gPhoneItems.count) return;
	NSMutableDictionary *p = [gPhone mutableCopy];
	p[@"pos"] = @([gPhone[@"from"] integerValue] + i);
	gPhone = p;
	WLAskPhone(@{ @"play" : p[@"pos"] });
}
@end

static void WLLinkStart(void) {
	dlopen("/System/Library/Frameworks/WatchConnectivity.framework/WatchConnectivity", RTLD_LAZY);
	Class c = WLClass(WCSession);
	if (![c isSupported]) return;
	gLink = [WLLink new];
	WCSession *s = [c defaultSession];
	s.delegate = gLink;
	[s activateSession];
}

static void WLQueueAttach(void) {
	if (gQueue) return;
	gQueue = [WLClass(UIScrollView) new] ?: [WLClass(UIView) new];
	gQueue.clipsToBounds = YES;
	gQueue.hidden = YES;
	gQueueList = [WLClass(UIView) new];
	[gQueue addSubview:gQueueList];
	[gQueue addGestureRecognizer:[[WLClass(UITapGestureRecognizer) alloc] initWithTarget:gLink action:@selector(tap:)]];
	[gPage addSubview:gQueue];
}

static unsigned long gTicks;

static void WLTick(void) {
	gTicks++;
	id<WLApp> app = [(Class<WLApp>)WLClass(UIApplication) sharedApplication];
	id<WLPlayer> p = gPlayer;
	NSDictionary *found = WLTrack(p);
	if (found) gItem = p.currentItem, gTrack = found;
	NSDictionary *info = p.currentItem == gItem ? gTrack : nil;
	NSString *title = info[@"title"], *artist = info[@"artist"] ?: @"", *trackId = [info[@"id"] length] && [info[@"id"] rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound ? info[@"id"] : nil;
	WLNowPlaying(title.length ? info : nil, p);

	NSString *key = [NSString stringWithFormat:@"%@\n%@", title, artist];
	if (title.length && ![key isEqualToString:gKey]) {
		gKey = key;
		gLines = nil;
		CMTime d = p.currentItem.duration;
		double duration = [info[@"duration"] doubleValue];
		if (duration <= 0 && (d.flags & kCMTimeFlags_Valid) && !(d.flags & kCMTimeFlags_Indefinite) && d.timescale) duration = (double)d.value / d.timescale;
		RLFetch(title, artist, nil, duration, NO, ^(NSArray<RLLine *> *lines) {
			if (![key isEqualToString:gKey]) return;
			gLines = lines ?: @[];
			NSString *lang = RLTrLang();
			BOOL force = gForceTr;
			gForceTr = NO;
			if (lines.count && RLBool(@"tr", NO) && (force || !lines.firstObject.mx[lang]))
				RLTranslate(lines, title, artist, lang, trackId ? ^NSString *{ return trackId; } : nil, ^(BOOL found) {
					if (found && gLines == lines) gBuiltFor = nil;
				});
		});
	}

	double t = WLLyricTime();
	BOOL phone = !title.length && WLPhoneOn();
	if (!title.length && WLUptime() - gAskAt > ([gPhone[@"on"] boolValue] ? 2 : 10)) WLAskPhone(nil);

	id<WLView> w = WLWindow(app);
	if (w) WLHookAlwaysOn((id<WLAlwaysOn>)w);
	if (WL_DEBUG && w) {
		if (!gLabel) {
			gLabel = WLNewLabel(11);
			gLabel.backgroundColor = [(Class<WLUIClasses>)WLClass(UIColor) colorWithWhite:0 alpha:0.6];
		}
		if (gLabel.superview != w) [w addSubview:gLabel];
		[w bringSubviewToFront:gLabel];
		gLabel.frame = CGRectMake(kSide, w.safeAreaInsets.top, w.bounds.size.width - 2 * kSide, 90);
		gLabel.text = [NSString stringWithFormat:@"s%ld k%lu t%.1f a%lu/%lu m%lu i%lu n%ld v%d g%.1f %@\n%@\n%@", (long)app.applicationState, gTicks, t, gTimelineCalls, gFrameCalls, (unsigned long)gMediaPlayers.count,
		                                         (unsigned long)info.count, gLines ? (long)gLines.count : -1L, WLOnPlayer(w, w, 0), gProgress, gWhy, gHooked, title];
	}
	gCanPage = w && (title.length || phone) && (gProgress > 0 || WLOnPlayer(w, w, 0) || !gSawVolume);
	if (!gCanPage) {
		if (gProgress > 0) WLSetProgress(0, NO);
		gDots.hidden = YES;
		return;
	}
	WLAttach(w);
	WLQueueAttach();
	gDots.hidden = NO;
	WLQueueSet(phone);
	WLShowPage(t, WLSimple());
}

static void WLRun(BOOL on) {
	if (on == (gTimer != nil)) return;
	[gTimer invalidate];
	gTimer = nil;
	gLabel.hidden = YES;
	if (!on) return;
	__block unsigned n = 0;
	gTimer = [NSTimer timerWithTimeInterval:kTick repeats:YES block:^(NSTimer *t) {
		if (n++ % 3 == 0) WLTick();
		else WLShowPage(WLLyricTime(), WLSimple());
	}];
	[NSRunLoop.mainRunLoop addTimer:gTimer forMode:NSRunLoopCommonModes];
}

static void WLObserve(const char *name, void (^block)(NSNotification *)) {
	NSString *__unsafe_unretained const *n = (NSString *__unsafe_unretained const *)dlsym(RTLD_DEFAULT, name);
	if (n) [NSNotificationCenter.defaultCenter addObserverForName:*n object:nil queue:NSOperationQueue.mainQueue usingBlock:block];
}

// Swift builds Watch.MediaPlayer without going through -init, but it registers itself for audio session notifications
static void (*WLOrigAddObserver)(id, SEL, id, SEL, NSNotificationName, id);
static void WLAddObserver(id center, SEL cmd, id observer, SEL sel, NSNotificationName name, id object) {
	if (gMediaPlayerClass && object_getClass(observer) == gMediaPlayerClass)
		dispatch_async(dispatch_get_main_queue(), ^{ [gMediaPlayers addObject:observer]; });
	WLOrigAddObserver(center, cmd, observer, sel, name, object);
}

__attribute__((constructor)) static void WLInit(void) {
	WLObserve("AVPlayerRateDidChangeNotification", ^(NSNotification *n) {
		id<WLPlayer> p = WLAs(n.object, WLClass(AVPlayer));
		if (p.rate > 0) gPlayer = p;
		WLInvalidate();
	});
	for (NSString *n in @[ @"UIApplicationDidBecomeActiveNotification", @"WKApplicationDidBecomeActiveNotification", @"UIApplicationWillEnterForegroundNotification", @"WKApplicationWillEnterForegroundNotification" ])
		WLObserve(n.UTF8String, ^(NSNotification *n) { WLRun(YES); });
	for (NSString *n in @[ @"UIApplicationDidEnterBackgroundNotification", @"WKApplicationDidEnterBackgroundNotification" ])
		WLObserve(n.UTF8String, ^(NSNotification *n) { WLRun(NO); });
	dispatch_async(dispatch_get_main_queue(), ^{ WLRun(YES); });
	[RLDefaults registerDefaults:@{ @"rl.tr" : @YES }];
	WLLinkStart();
	WLMediaTime = dlsym(RTLD_DEFAULT, "CACurrentMediaTime");
	if (!WLMediaTime) WLMediaTime = WLUptime;
	WLTypeNamed = dlsym(RTLD_DEFAULT, "swift_getTypeByMangledNameInContext");
	WLCast = dlsym(RTLD_DEFAULT, "swift_dynamicCast");
	gStringType = dlsym(RTLD_DEFAULT, "$sSSN");
	const void *(*objcMeta)(Class) = dlsym(RTLD_DEFAULT, "swift_getObjCClassMetadata");
	if (objcMeta) gNSStringType = objcMeta(NSString.class);
	gMediaPlayers = [NSHashTable weakObjectsHashTable];
	gMediaPlayerClass = WLClass(_TtC5Watch11MediaPlayer);
	Method add = class_getInstanceMethod(NSNotificationCenter.class, @selector(addObserver:selector:name:object:));
	if (gMediaPlayerClass && add) WLOrigAddObserver = (void (*)(id, SEL, id, SEL, NSNotificationName, id))method_setImplementation(add, (IMP)WLAddObserver);
	WLLog(@"loaded");
}
