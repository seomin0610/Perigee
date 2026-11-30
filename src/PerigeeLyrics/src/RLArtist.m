#import "RL.h"
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>

static NSCache *gArt, *gLogos;
static NSMutableDictionary<NSString *, NSDictionary *> *gFakes;
static NSHashTable<UIViewController *> *gPages;
static CADisplayLink *gLink;
static NSUInteger gFrame;
static const void *kRLPageArt = &kRLPageArt;
static const void *kRLPageState = &kRLPageState;

static NSString *const kRLMark = @"7e719ee0";
static NSString *const kRLStore = @"RLArtistPictures";
static NSString *const kRLArtStore = @"RLArtistArt";
static NSString *const kRLKeyMark = @"#FFFEFD";

static id RLIs(id v, Class c) { return [v isKindOfClass:c] ? v : nil; }
static void RLArtistBind(NSDictionary *info);

static NSString *RLLogoURL(NSDictionary *info) {
	NSString *tpl = info[@"logo"];
	return tpl ? [[tpl stringByReplacingOccurrencesOfString:@"{w}" withString:@"900"] stringByReplacingOccurrencesOfString:@"{h}" withString:@(lround(900 * [info[@"aspect"] doubleValue])).stringValue] : nil;
}

static void RLLogoPrefetch(NSDictionary *info) {
	NSString *u = RLLogoURL(info);
	if (!u || [gLogos objectForKey:u]) return;
	NSData *d;
	UIImage *img = RLGet(u, nil, 15, &d) == 200 && d ? [UIImage imageWithData:d] : nil;
	if (img) [gLogos setObject:img forKey:u];
	RLLog(@"artist logo: %@", img ? NSStringFromCGSize(img.size) : @"failed");
}

BOOL RLArtistURL(NSURL *url) {
	NSArray<NSString *> *p = url.pathComponents;
	return [url.host isEqualToString:@"api.tidal.com"] && p.count == 4 && [p[1] isEqualToString:@"v2"] && [p[2] isEqualToString:@"artist"] && RLBool(@"artistArt", YES);
}

static NSString *RLTemplate(NSString *tpl, NSString *suffix) {
	NSRange r = [tpl rangeOfString:@"\\{w\\}x\\{h\\}[a-z]{2}\\.(jpg|png|webp)$" options:NSRegularExpressionSearch];
	return r.location == NSNotFound ? nil : [tpl stringByReplacingCharactersInRange:r withString:[@"{w}x{h}" stringByAppendingString:suffix]];
}

static NSString *RLPicture(NSString *aid, NSString *tpl, NSArray *size, NSString *orig) {
	tpl = RLTemplate(RLIs(tpl, NSString.class), @"cc.jpg");
	if (!tpl || aid.longLongValue <= 0) return nil;
	NSArray *wh = RLIs(size, NSArray.class);
	long cap = wh.count == 2 ? MIN([wh[0] longValue], [wh[1] longValue]) : 0;
	unsigned h = 4;
	for (const char *c = tpl.UTF8String; *c; c++) h = h * 31 + (unsigned char)*c;
	NSString *fid = [NSString stringWithFormat:@"%@-%04u-4000-8000-%012lld", kRLMark, h % 10000, aid.longLongValue];
	NSDictionary *f = @{ @"tpl": tpl, @"cap": @(cap), @"orig": orig.length && ![orig hasPrefix:kRLMark] ? orig : @"" };
	@synchronized (gFakes) {
		if (![gFakes[fid] isEqual:f]) {
			gFakes[fid] = f;
			NSMutableDictionary *saved = [RLIs([NSUserDefaults.standardUserDefaults objectForKey:kRLStore], NSDictionary.class) mutableCopy] ?: [NSMutableDictionary dictionary];
			if (saved.count > 400) [saved removeAllObjects];
			saved[fid] = f;
			[NSUserDefaults.standardUserDefaults setObject:saved forKey:kRLStore];
		}
	}
	return fid;
}

static BOOL RLBlank(NSData *d) {
	CGImageRef img = d ? [UIImage imageWithData:d].CGImage : NULL;
	if (!img) return NO;
	uint8_t px[32 * 32 * 4] = {0};
	CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
	CGContextRef ctx = CGBitmapContextCreate(px, 32, 32, 8, 32 * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
	CGContextDrawImage(ctx, CGRectMake(0, 0, 32, 32), img);
	CGContextRelease(ctx);
	CGColorSpaceRelease(cs);
	int lo = 255, hi = 0;
	for (int i = 0; i < 32 * 32; i++) {
		int y = (px[i * 4] * 3 + px[i * 4 + 1] * 6 + px[i * 4 + 2]) / 10;
		lo = MIN(lo, y), hi = MAX(hi, y);
	}
	return hi - lo < 12;
}

static NSString *RLHex(id v) {
	NSString *h = RLIs(v, NSString.class);
	if (h.length != 6 || [h rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"].invertedSet].location != NSNotFound) return nil;
	return [@"#" stringByAppendingString:h.uppercaseString];
}

static double RLLuma(NSString *hex) {
	unsigned v = 0;
	[[NSScanner scannerWithString:[hex substringFromIndex:1]] scanHexInt:&v];
	return (0.2126 * ((v >> 16) & 255) + 0.7152 * ((v >> 8) & 255) + 0.0722 * (v & 255)) / 255;
}

static NSData *RLArtistApply(NSData *data, NSDictionary *art, NSString *aid) {
	NSMutableDictionary *doc = RLIs([NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil], NSMutableDictionary.class);
	NSMutableDictionary *item = RLIs(doc[@"item"], NSMutableDictionary.class);
	NSMutableDictionary *artist = RLIs(item[@"data"], NSMutableDictionary.class) ?: item;
	if (!artist) return nil;
	if ([RLIs(artist[@"picture"], NSString.class) hasPrefix:kRLMark]) return nil;
	NSString *video = RLIs(art[@"video"], NSString.class), *still = RLIs(art[@"videoPreview"], NSString.class);
	BOOL moving = video.length && still.length;
	NSMutableArray *added = [NSMutableArray array];
	NSString *fid = RLPicture(aid, moving ? still : art[@"image"], moving ? nil : art[@"imageSize"], RLIs(artist[@"picture"], NSString.class));
	if (fid) artist[@"picture"] = fid, [added addObject:moving ? @"picture (video still)" : @"picture"];
	NSMutableDictionary *header = RLIs(doc[@"header"], NSMutableDictionary.class);
	NSString *bg = fid ? RLHex(art[@"bgColor"]) : nil, *key = RLHex(art[@"keyColor"]);
	if (bg && RLLuma(bg) > 0.6) bg = nil;
	if (key && RLLuma(key) >= 0.95) key = nil;
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	if (header && (bg || key) && ![RLIs(header[@"backgroundColor"], NSString.class) length]) {
		header[@"backgroundColor"] = bg ?: @"#000000";
		header[@"foregroundColor"] = key ? kRLKeyMark : @"#FFFFFF";
		if (key) info[@"key"] = key;
		[added addObject:[NSString stringWithFormat:@"page %@, button %@", bg ?: @"-", key ?: @"-"]];
	}
	NSString *logo = RLTemplate(RLIs(art[@"logo"], NSString.class), @"bb.png");
	NSArray *ls = RLIs(art[@"logoSize"], NSArray.class);
	if (logo && ls.count == 2 && [ls[0] doubleValue] > 0) {
		info[@"logo"] = logo;
		info[@"aspect"] = @([ls[1] doubleValue] / [ls[0] doubleValue]);
		[added addObject:@"logo"];
	}
	if (moving) info[@"video"] = video, [added addObject:@"video"];
	RLLog(@"artist %@: %@", aid, added.count ? [added componentsJoinedByString:@", "] : @"nothing usable");
	if (info.count) RLArtistBind(info);
	return fid ? [NSJSONSerialization dataWithJSONObject:doc options:0 error:nil] : nil;
}

void RLArtistPatch(NSURL *url, NSData *data, void (^done)(NSData *patched)) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		gArt = [NSCache new];
		gArt.countLimit = 300;
		gLogos = [NSCache new];
		gLogos.countLimit = 20;
		gFakes = [NSMutableDictionary dictionary];
	});
	NSString *aid = url.pathComponents[3];
	NSDictionary *doc = RLIs([NSJSONSerialization JSONObjectWithData:data options:0 error:nil], NSDictionary.class);
	NSDictionary *item = RLIs(doc[@"item"], NSDictionary.class);
	NSDictionary *artist = RLIs(item[@"data"], NSDictionary.class) ?: item;
	NSString *name = RLIs(artist[@"name"], NSString.class);
	if ([RLIs(artist[@"picture"], NSString.class) hasPrefix:kRLMark]) return done(nil);
	if (!name.length) {
		RLLog(@"artist %@: no name in %@", aid, [doc.allKeys componentsJoinedByString:@","]);
		return done(nil);
	}
	id hit = [gArt objectForKey:name];
	if (!hit) {
		NSDictionary *e = RLIs(RLIs([NSUserDefaults.standardUserDefaults objectForKey:kRLArtStore], NSDictionary.class)[name], NSDictionary.class);
		NSDate *at = RLIs(e[@"at"], NSDate.class);
		if (at && -at.timeIntervalSinceNow < 7 * 86400) hit = [e[@"art"] count] ? e[@"art"] : NSNull.null, [gArt setObject:hit forKey:name];
	}
	if (hit) return done(hit == NSNull.null ? nil : RLArtistApply(data, hit, aid));
	NSObject *lock = [NSObject new];
	__block BOOL answered = NO;
	BOOL (^claim)(void) = ^BOOL {
		@synchronized (lock) {
			if (answered) return NO;
			return answered = YES;
		}
	};
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		if (!claim()) return;
		RLLog(@"artist art for %@: server slow, TIDAL's own page this time", name);
		done(nil);
	});
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSData *d;
		NSInteger st = RLGet([@"https://perigee.waterwave.space/api/cover?artist=" stringByAppendingString:RLEnc(name)], nil, 10, &d);
		NSDictionary *art = st == 200 && d ? RLIs(RLIs([NSJSONSerialization JSONObjectWithData:d options:0 error:nil], NSDictionary.class)[@"artistArt"], NSDictionary.class) : nil;
		if (art || st == 404) [gArt setObject:art ?: NSNull.null forKey:name];
		if ((art || st == 404) && [NSPropertyListSerialization propertyList:art ?: @{} isValidForFormat:NSPropertyListBinaryFormat_v1_0]) {
			@synchronized (gFakes) {
				NSMutableDictionary *saved = [RLIs([NSUserDefaults.standardUserDefaults objectForKey:kRLArtStore], NSDictionary.class) mutableCopy] ?: [NSMutableDictionary dictionary];
				if (saved.count > 300) [saved removeAllObjects];
				saved[name] = @{ @"at": NSDate.date, @"art": art ?: @{} };
				[NSUserDefaults.standardUserDefaults setObject:saved forKey:kRLArtStore];
			}
		}
		RLLog(@"artist art for %@: %@", name, art ? [art.allKeys componentsJoinedByString:@", "] : st == 404 ? @"none" : [NSString stringWithFormat:@"HTTP %ld", (long)st]);
		NSString *logo = RLTemplate(RLIs(art[@"logo"], NSString.class), @"bb.png");
		NSArray *ls = RLIs(art[@"logoSize"], NSArray.class);
		if (logo && ls.count == 2 && [ls[0] doubleValue] > 0) {
			NSDictionary *li = @{ @"logo": logo, @"aspect": @([ls[1] doubleValue] / [ls[0] doubleValue]) };
			dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ RLLogoPrefetch(li); });
		}
		BOOL moving = [RLIs(art[@"video"], NSString.class) length] && [RLIs(art[@"videoPreview"], NSString.class) length];
		NSString *tpl = RLTemplate(RLIs(art[moving ? @"videoPreview" : @"image"], NSString.class), @"cc.jpg");
		NSArray *wh = moving ? nil : RLIs(art[@"imageSize"], NSArray.class);
		long w = MIN(1280, wh.count == 2 ? MIN([wh[0] longValue], [wh[1] longValue]) : 1280);
		if (tpl) [[NSURLSession.sharedSession dataTaskWithURL:[NSURL URLWithString:[[tpl stringByReplacingOccurrencesOfString:@"{w}" withString:@(w).stringValue] stringByReplacingOccurrencesOfString:@"{h}" withString:@(w).stringValue]]] resume];
		if (claim()) done(art ? RLArtistApply(data, art, aid) : nil);
	});
}

static NSString *RLPictureURL(NSString *path, NSString **orig) {
	static NSRegularExpression *re;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ re = [NSRegularExpression regularExpressionWithPattern:@"7e719ee0[-/](\\d{4})[-/]4000[-/]8000[-/](\\d{12})" options:0 error:nil]; });
	NSTextCheckingResult *m = [re firstMatchInString:path options:0 range:NSMakeRange(0, path.length)];
	if (!m) return nil;
	NSString *fid = [NSString stringWithFormat:@"%@-%@-4000-8000-%@", kRLMark, [path substringWithRange:[m rangeAtIndex:1]], [path substringWithRange:[m rangeAtIndex:2]]];
	NSDictionary *f;
	@synchronized (gFakes) {
		f = gFakes[fid] ?: RLIs(RLIs([NSUserDefaults.standardUserDefaults objectForKey:kRLStore], NSDictionary.class)[fid], NSDictionary.class);
	}
	if (!f) return nil;
	*orig = [f[@"orig"] length] ? [NSString stringWithFormat:@"https://resources.tidal.com/images/%@/%@", [f[@"orig"] stringByReplacingOccurrencesOfString:@"-" withString:@"/"], path.lastPathComponent] : nil;
	NSTextCheckingResult *wh = [[NSRegularExpression regularExpressionWithPattern:@"(\\d+)x(\\d+)" options:0 error:nil] firstMatchInString:path.lastPathComponent options:0 range:NSMakeRange(0, path.lastPathComponent.length)];
	long want = wh ? [[path.lastPathComponent substringWithRange:[wh rangeAtIndex:1]] integerValue] : 0, cap = [f[@"cap"] longValue];
	long w = MAX(want, 1280);
	if (cap > 0) w = MIN(w, cap);
	return [[f[@"tpl"] stringByReplacingOccurrencesOfString:@"{w}" withString:@(w).stringValue] stringByReplacingOccurrencesOfString:@"{h}" withString:@(w).stringValue];
}

@interface RLArtProtocol : NSURLProtocol
@property (nonatomic) NSURLSessionDataTask *task;
@end

@implementation RLArtProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
	if ([request.URL.path containsString:kRLMark]) return [request.URL.host hasSuffix:@"tidal.com"];
	if (!RLArtistURL(request.URL) || [NSURLProtocol propertyForKey:@"RLArtist" inRequest:request]) return NO;
	if ([request valueForHTTPHeaderField:@"Authorization"]) return YES;
	RLLog(@"artist page request has no Authorization at the protocol layer: %@", [request.allHTTPHeaderFields.allKeys componentsJoinedByString:@","]);
	return NO;
}
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)finish:(NSData *)body type:(NSString *)type status:(NSInteger)status {
	NSHTTPURLResponse *resp = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:status HTTPVersion:@"HTTP/1.1" headerFields:@{ @"Content-Type": type, @"Content-Length": @(body.length).stringValue }];
	[self.client URLProtocol:self didReceiveResponse:resp cacheStoragePolicy:NSURLCacheStorageNotAllowed];
	[self.client URLProtocol:self didLoadData:body];
	[self.client URLProtocolDidFinishLoading:self];
}
- (void)startPage {
	static NSURLSession *session;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration]; });
	NSMutableURLRequest *req = [self.request mutableCopy];
	[NSURLProtocol setProperty:@YES forKey:@"RLArtist" inRequest:req];
	__weak RLArtProtocol *weakSelf = self;
	self.task = [session dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
		RLArtProtocol *me = weakSelf;
		if (!me) return;
		if (e || ![r isKindOfClass:NSHTTPURLResponse.class]) return [me.client URLProtocol:me didFailWithError:e ?: [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorBadServerResponse userInfo:nil]];
		NSHTTPURLResponse *h = (NSHTTPURLResponse *)r;
		void (^send)(NSData *) = ^(NSData *body) {
			NSMutableDictionary *fields = [h.allHeaderFields mutableCopy];
			[fields removeObjectForKey:@"Content-Encoding"];
			[fields removeObjectForKey:@"content-encoding"];
			[fields removeObjectForKey:@"Content-Length"];
			[fields removeObjectForKey:@"content-length"];
			[me.client URLProtocol:me didReceiveResponse:[[NSHTTPURLResponse alloc] initWithURL:me.request.URL statusCode:h.statusCode HTTPVersion:@"HTTP/1.1" headerFields:fields] cacheStoragePolicy:NSURLCacheStorageNotAllowed];
			[me.client URLProtocol:me didLoadData:body ?: NSData.data];
			[me.client URLProtocolDidFinishLoading:me];
		};
		if (h.statusCode != 200 || !d) return send(d);
		RLArtistPatch(me.request.URL, d, ^(NSData *patched) { send(patched ?: d); });
	}];
	[self.task resume];
}
- (void)startLoading {
	NSURL *url = self.request.URL;
	if (![url.path containsString:kRLMark]) return [self startPage];
	NSString *orig, *real = RLPictureURL(url.path, &orig);
	if (!real) {
		RLLog(@"artist picture %@: unknown id", url.path);
		return [self finish:NSData.data type:@"text/plain" status:404];
	}
	__weak RLArtProtocol *weakSelf = self;
	self.task = [NSURLSession.sharedSession dataTaskWithURL:[NSURL URLWithString:real] completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
		RLArtProtocol *me = weakSelf;
		NSInteger st = [r isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)r).statusCode : 0;
		if (st != 200 || e) RLLog(@"artist picture %@: %ld %@", url.lastPathComponent, (long)st, e.localizedDescription ?: @"");
		if (!me) return;
		if (!d || e) return [me.client URLProtocol:me didFailWithError:e ?: [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorBadServerResponse userInfo:nil]];
		if (!orig || !RLBlank(d)) return [me finish:d type:r.MIMEType ?: @"image/jpeg" status:st ?: 200];
		RLLog(@"artist picture %@: Apple image is blank, using TIDAL's", url.lastPathComponent);
		dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
			NSURL *dir = [NSURL URLWithString:orig].URLByDeletingLastPathComponent;
			for (NSString *u in @[ orig, [dir URLByAppendingPathComponent:@"1080x1080.jpg"].absoluteString, [dir URLByAppendingPathComponent:@"750x750.jpg"].absoluteString ]) {
				NSData *t;
				if (RLGet(u, nil, 15, &t) == 200 && t.length) return [me finish:t type:@"image/jpeg" status:200];
			}
			RLLog(@"artist picture %@: TIDAL's own picture failed too", url.lastPathComponent);
			[me finish:d type:@"image/jpeg" status:200];
		});
	}];
	[self.task resume];
}
- (void)stopLoading { [self.task cancel]; }
@end

Class RLArtProtocolClass(void) { return RLArtProtocol.class; }

#pragma mark - Header overlay

static UIViewController *RLFindPage(UIViewController *vc) {
	if (!vc) return nil;
	UIViewController *hit = RLFindPage(vc.presentedViewController);
	if (hit) return hit;
	if ([NSStringFromClass(vc.class) containsString:@"ProfilePageView"] && vc.viewIfLoaded.window) return vc;
	for (UIViewController *c in vc.childViewControllers.reverseObjectEnumerator)
		if ((hit = RLFindPage(c))) return hit;
	return nil;
}

static UIViewController *RLTopPage(void) {
	for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
		if (![sc isKindOfClass:UIWindowScene.class]) continue;
		NSArray *wins = [((UIWindowScene *)sc).windows sortedArrayUsingComparator:^NSComparisonResult(UIWindow *a, UIWindow *b) { return a.windowLevel < b.windowLevel ? NSOrderedDescending : a.windowLevel > b.windowLevel ? NSOrderedAscending : NSOrderedSame; }];
		for (UIWindow *w in wins) {
			if (w.hidden) continue;
			UIViewController *hit = RLFindPage(w.rootViewController);
			if (hit) return hit;
		}
	}
	return nil;
}

@interface RLArtistState : NSObject
@property (nonatomic, weak) CALayer *hero, *name;
@property (nonatomic) UIColor *key;
@property (nonatomic) BOOL painted, keyMissLogged;
@property (nonatomic) CALayer *logo;
@property (nonatomic) AVQueuePlayer *player;
@property (nonatomic) AVPlayerLooper *looper;
@property (nonatomic) NSMutableArray<AVPlayerLayer *> *videos;
@property (nonatomic) NSDate *shown;
@property (nonatomic) CGSize nameSize;
@property (nonatomic) BOOL logged;
@end

@implementation RLArtistState
- (void)stopVideo {
	[_looper disableLooping];
	[_player pause];
	[_videos makeObjectsPerformSelector:@selector(removeFromSuperlayer)];
	_player = nil;
	_looper = nil;
	_videos = nil;
}
- (void)dealloc {
	[self stopVideo];
	[_logo removeFromSuperlayer];
	_name.opacity = 1;
}
@end

@interface RLLogoLayer : CALayer
@end
@implementation RLLogoLayer
@end

static BOOL RLKeyMarked(CGColorRef c) {
	static CGColorSpaceRef srgb;
	if (!srgb) srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
	CGColorRef m = c ? CGColorCreateCopyByMatchingToColorSpace(srgb, kCGRenderingIntentDefault, c, NULL) : NULL;
	if (!m) return NO;
	const CGFloat *v = CGColorGetComponents(m);
	BOOL hit = CGColorGetNumberOfComponents(m) == 4 && v[3] > 0.9 && fabs(v[0] - 1) < 0.0015 && fabs(v[1] - 254 / 255.0) < 0.0015 && fabs(v[2] - 253 / 255.0) < 0.0015;
	CGColorRelease(m);
	return hit;
}

static void RLKeyPaint(CALayer *layer, CGColorRef key, int *hits) {
	for (CALayer *l in layer.sublayers) {
		CGSize z = l.bounds.size;
		if (fabs(z.width - z.height) < 2 && z.width >= 24 && RLKeyMarked(l.backgroundColor)) {
			l.backgroundColor = key;
			(*hits)++;
		}
		RLKeyPaint(l, key, hits);
	}
}

static BOOL RLOurs(CALayer *l) { return [l isKindOfClass:AVPlayerLayer.class] || [l isKindOfClass:RLLogoLayer.class]; }

static void RLHeroScan(CALayer *layer, CALayer *root, CALayer **best, CGFloat *area, NSMutableArray<CALayer *> *all) {
	for (CALayer *l in layer.sublayers) {
		if (l.hidden || l.opacity < 0.01 || RLOurs(l)) continue;
		CGRect r = [l convertRect:l.bounds toLayer:root];
		CGSize W = root.bounds.size;
		if (l.contents && r.size.width >= W.width * 0.9 && CGRectGetMinY(r) <= W.height * 0.15 && r.size.height >= 120 && r.size.height <= W.height * 0.75) {
			[all addObject:l];
			if (r.size.width * r.size.height > *area) {
				*area = r.size.width * r.size.height;
				*best = l;
			}
		}
		RLHeroScan(l, root, best, area, all);
	}
}

static void RLNameScan(CALayer *layer, CALayer *root, CGFloat lo, CGFloat hi, CGSize size, CALayer **best, CGFloat *height, NSMutableArray *seen) {
	CGFloat W = root.bounds.size.width;
	for (CALayer *l in layer.sublayers) {
		if (RLOurs(l) || [NSStringFromClass(l.class) containsString:@"Image"]) continue;
		if (l.hidden || l.opacity < 0.01) continue;
		CGRect r = [l convertRect:l.bounds toLayer:root];
		CGFloat bottom = CGRectGetMaxY(r);
		if (seen && seen.count < 30 && bottom > lo - 20 && CGRectGetMinY(r) < hi + 30 && r.size.width < W * 0.95)
			[seen addObject:[NSString stringWithFormat:@"%@ %@ c%d s%lu", l.class, NSStringFromCGRect(r), l.contents != nil, (unsigned long)l.sublayers.count]];
		if (l.contents && !l.sublayers.count && r.origin.x >= 8 && r.origin.x <= 40 && r.size.height >= 22 && r.size.height <= 90 && r.size.width >= 20 && r.size.width <= W * 0.95 &&
		    bottom >= lo && bottom <= hi && r.size.height > *height && (size.width <= 0 || (fabs(r.size.width - size.width) < 2 && fabs(r.size.height - size.height) < 2))) {
			*height = r.size.height;
			*best = l;
		}
		RLNameScan(l, root, lo, hi, size, best, height, seen);
	}
}

static void RLArtistLogo(NSDictionary *info, RLArtistState *st);

static void RLArtistScan(UIViewController *page, NSDictionary *info, RLArtistState *st) {
	CALayer *root = page.view.layer, *hero = nil;
	CGFloat area = 0;
	NSMutableArray<CALayer *> *heroes = [NSMutableArray array];
	RLHeroScan(root, root, &hero, &area, heroes);
	if (hero) st.hero = hero;
	hero = st.hero;
	NSString *url = info[@"video"];
	if (url && hero) {
		if (!st.player) {
			st.player = [AVQueuePlayer new];
			st.player.muted = YES;
			st.player.allowsExternalPlayback = NO;
			st.player.preventsDisplaySleepDuringVideoPlayback = NO;
			st.player.audiovisualBackgroundPlaybackPolicy = AVPlayerAudiovisualBackgroundPlaybackPolicyPauses;
			st.looper = [AVPlayerLooper playerLooperWithPlayer:st.player templateItem:[AVPlayerItem playerItemWithURL:[NSURL URLWithString:url]]];
			CGFloat px = hero.bounds.size.width * UIScreen.mainScreen.scale;
			for (AVPlayerItem *i in st.looper.loopingPlayerItems) i.preferredMaximumResolution = CGSizeMake(px, px);
			st.videos = [NSMutableArray array];
		}
		[CATransaction begin];
		[CATransaction setDisableActions:YES];
		for (AVPlayerLayer *v in st.videos.copy)
			if (!v.superlayer) [st.videos removeObject:v];
		for (CALayer *h in heroes) {
			AVPlayerLayer *v = nil;
			for (AVPlayerLayer *o in st.videos)
				if (o.superlayer == h) v = o;
			if (!v) {
				v = [AVPlayerLayer playerLayerWithPlayer:st.player];
				v.videoGravity = AVLayerVideoGravityResizeAspectFill;
				[st.videos addObject:v];
			}
			if (h.sublayers.lastObject != v) [h addSublayer:v];
			v.frame = h.bounds;
		}
		[CATransaction commit];
	}
	if (!info[@"logo"]) return;
	CALayer *had = st.name, *up = had;
	while (up && up != root) up = up.superlayer;
	if (up) return RLArtistLogo(info, st);
	CGFloat H = root.bounds.size.height, lo = H * 0.25, hi = H * 0.6;
	if (hero) {
		CGFloat bottom = CGRectGetMaxY([hero convertRect:hero.bounds toLayer:root]);
		lo = bottom - 140, hi = bottom + 30;
	}
	if (st.nameSize.width > 0) lo = -CGFLOAT_MAX, hi = CGFLOAT_MAX;
	CALayer *name = nil;
	CGFloat height = 0;
	BOOL report = !st.logged && -st.shown.timeIntervalSinceNow > 2;
	NSMutableArray *seen = report ? [NSMutableArray array] : nil;
	RLNameScan(root, root, lo, hi, st.nameSize, &name, &height, seen);
	if (!st.logged && (name || report)) {
		st.logged = YES;
		if (name) RLLog(@"artist name layer %@ %@", name.class, NSStringFromCGRect([name convertRect:name.bounds toLayer:root]));
		else RLLog(@"artist name layer not found in %.0f...%.0f:\n%@", lo, hi, [seen componentsJoinedByString:@"\n"]);
	}
	if (!name) return;
	had.opacity = 1;
	st.name = name;
	st.nameSize = [name convertRect:name.bounds toLayer:root].size;
	RLArtistLogo(info, st);
}

static void RLArtistLogo(NSDictionary *info, RLArtistState *st) {
	CALayer *name = st.name;
	if (!st.logo) {
		st.logo = [RLLogoLayer layer];
		st.logo.contentsGravity = kCAGravityResizeAspect;
		st.logo.contentsScale = UIScreen.mainScreen.scale;
		NSString *u = RLLogoURL(info);
		UIImage *img = [gLogos objectForKey:u];
		if (img) st.logo.contents = (id)img.CGImage;
		else {
			__weak CALayer *target = st.logo;
			dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
				RLLogoPrefetch(info);
				dispatch_async(dispatch_get_main_queue(), ^{ target.contents = (id)[(UIImage *)[gLogos objectForKey:u] CGImage]; });
			});
		}
	}
	if (st.logo.superlayer != name.superlayer) [name.superlayer insertSublayer:st.logo above:name];
}

static void RLArtistSync(UIViewController *page, NSDictionary *info, RLArtistState *st) {
	CALayer *name = st.name;
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	if (name && st.logo.superlayer == name.superlayer && st.logo.contents) {
		name.opacity = 0;
		CGRect f = name.frame;
		double aspect = [info[@"aspect"] doubleValue] ?: 0.5;
		CGFloat w = MIN(page.view.bounds.size.width - 2 * MAX(f.origin.x, 0), 300), h = w * aspect;
		if (h > 100) h = 100, w = h / aspect;
		st.logo.frame = CGRectMake(f.origin.x, CGRectGetMaxY(f) - h, w, h);
	}
	for (AVPlayerLayer *v in st.videos) {
		CALayer *h = v.superlayer;
		if (!h) continue;
		v.frame = h.bounds;
		v.cornerRadius = h.cornerRadius;
		v.masksToBounds = YES;
	}
	[CATransaction commit];
}

@interface RLArtistTicker : NSObject
@end

@implementation RLArtistTicker
+ (void)tick:(CADisplayLink *)link {
	NSArray<UIViewController *> *pages = gPages.allObjects;
	if (!pages.count) {
		[gLink invalidate];
		gLink = nil;
		return;
	}
	BOOL active = UIApplication.sharedApplication.applicationState == UIApplicationStateActive, slow = gFrame++ % 30 == 0;
	for (UIViewController *page in pages) {
		NSDictionary *info = objc_getAssociatedObject(page, kRLPageArt);
		RLArtistState *st = objc_getAssociatedObject(page, kRLPageState);
		if (!st) {
			st = [RLArtistState new];
			objc_setAssociatedObject(page, kRLPageState, st, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		}
		if (!page.viewIfLoaded.window) {
			st.shown = nil;
			[st.player pause];
			continue;
		}
		if (!st.shown) st.shown = NSDate.date;
		BOOL ready = st.hero.superlayer && (!info[@"video"] || [st.videos.firstObject superlayer]) && (!info[@"logo"] || (st.name.superlayer && st.logo.superlayer));
		if (slow || (!ready && -st.shown.timeIntervalSinceNow < 3)) RLArtistScan(page, info, st);
		RLArtistSync(page, info, st);
		if (info[@"key"]) {
			if (!st.key) {
				unsigned v = 0;
				[[NSScanner scannerWithString:[info[@"key"] substringFromIndex:1]] scanHexInt:&v];
				st.key = [UIColor colorWithRed:((v >> 16) & 255) / 255.0 green:((v >> 8) & 255) / 255.0 blue:(v & 255) / 255.0 alpha:1];
			}
			int hits = 0;
			[CATransaction begin];
			[CATransaction setDisableActions:YES];
			RLKeyPaint(page.view.layer, st.key.CGColor, &hits);
			[CATransaction commit];
			if (hits && !st.painted) RLLog(@"artist play button painted %@ (%d layers)", info[@"key"], hits);
			st.painted |= hits > 0;
			if (!st.painted && !st.keyMissLogged && -st.shown.timeIntervalSinceNow > 3) {
				st.keyMissLogged = YES;
				NSMutableArray *seen = [NSMutableArray array];
				NSMutableArray *todo = [NSMutableArray arrayWithObject:page.view.layer];
				while (todo.count && seen.count < 12) {
					CALayer *l = todo.firstObject;
					[todo removeObjectAtIndex:0];
					[todo addObjectsFromArray:l.sublayers ?: @[]];
					CGRect r = [l convertRect:l.bounds toLayer:page.view.layer];
					if (fabs(r.size.width - r.size.height) < 2 && r.size.width >= 36 && r.size.width <= 72 && r.origin.y < 700)
						[seen addObject:[NSString stringWithFormat:@"%@ %@ bg %@ contents %d", l.class, NSStringFromCGRect(r), l.backgroundColor ? [UIColor colorWithCGColor:l.backgroundColor] : @"-", l.contents != nil]];
				}
				RLLog(@"artist play button: no layer filled with the marker color; squares: %@", [seen componentsJoinedByString:@" | "]);
			}
		}
		if (!active) [st.player pause];
		else if (st.player && st.player.rate == 0) [st.player play];
	}
}
@end

static void RLArtistBind(NSDictionary *info) {
	dispatch_async(dispatch_get_main_queue(), ^{
		UIViewController *page = RLTopPage();
		if (!page) return RLLog(@"artist art: no profile page on screen");
		if (![objc_getAssociatedObject(page, kRLPageArt) isEqual:info]) objc_setAssociatedObject(page, kRLPageState, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		objc_setAssociatedObject(page, kRLPageArt, info, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		if (!gPages) gPages = [NSHashTable weakObjectsHashTable];
		[gPages addObject:page];
		if (gLink) return;
		gLink = [CADisplayLink displayLinkWithTarget:RLArtistTicker.class selector:@selector(tick:)];
		[gLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
	});
}
