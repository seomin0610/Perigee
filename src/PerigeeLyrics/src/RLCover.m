#import "RL.h"
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <unistd.h>

static NSCache *gCovers;
static NSMutableArray<NSArray *> *gISRCs;
static NSString *gTitle, *gArtist, *gAlbum, *gKey, *gURL, *gPlaying;
static double gDuration;
static CGFloat gPx;
static NSUInteger gSeq;
static AVQueuePlayer *gPlayer;
static AVPlayerLooper *gLooper;
static AVPlayerLayer *gLayer;

static id RLAs(id v, Class c) { return [v isKindOfClass:c] ? v : nil; }

NSArray *RLSeen(NSString *title, double duration) {
	NSString *want = RLLineKey(title ?: @"");
	if (!want.length) return nil;
	for (int loose = 0; loose < 2; loose++)
		for (NSArray *e in gISRCs.reverseObjectEnumerator) {
			NSString *got = e[0];
			double d = [e[2] doubleValue];
			BOOL name = loose ? [got containsString:want] || [want containsString:got] : [got isEqualToString:want];
			if (name && !(duration > 0 && d > 0 && fabs(d - duration) > 3)) return e;
		}
	return nil;
}

static NSString *RLCoverLookup(NSString *query, BOOL *answered, NSString **bg) {
	NSData *d;
	NSInteger st = RLGet([@"https://perigee.waterwave.space/api/cover?" stringByAppendingString:query], nil, 10, &d);
	*answered &= st == 200 || st == 404;
	NSDictionary *j = st == 200 && d ? RLAs([NSJSONSerialization JSONObjectWithData:d options:0 error:nil], NSDictionary.class) : nil;
	NSString *url = RLAs(RLAs(j[@"animatedCover"], NSDictionary.class)[@"square"], NSString.class);
	if (bg) *bg = RLAs(j[@"bgColor"], NSString.class);
	return url.length ? url : nil;
}

static void RLCoverResolve(NSUInteger seq) {
	NSString *key = gKey, *title = gTitle;
	NSString *artist = [gArtist componentsSeparatedByString:@", "].firstObject ?: @"";
	NSString *q = gAlbum.length ? [NSString stringWithFormat:@"album=%@&artist=%@", RLEnc(gAlbum), RLEnc(artist)] : [NSString stringWithFormat:@"title=%@&artist=%@", RLEnc(gTitle), RLEnc(artist)];
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
		BOOL answered = YES;
		NSString *url = RLCoverLookup(q, &answered, NULL);
		dispatch_async(dispatch_get_main_queue(), ^{
			if (answered) [gCovers setObject:url ?: NSNull.null forKey:key];
			RLLog(@"animated cover for %@: %@", title, url ? @"found" : answered ? @"none" : @"lookup failed");
			if (seq == gSeq) gURL = url;
		});
	});
}

static void RLCoverStop(void) {
	[gLooper disableLooping];
	[gPlayer pause];
	[gLayer removeFromSuperlayer];
	gPlayer = nil;
	gLooper = nil;
	gLayer = nil;
	gPlaying = gURL = nil;
}

void RLTrackSeen(NSString *title, NSString *isrc, double duration, NSString *trackId) {
	if (!title.length || !isrc.length) return;
	dispatch_async(dispatch_get_main_queue(), ^{
		if (!gISRCs) gISRCs = [NSMutableArray array];
		[gISRCs addObject:@[ RLLineKey(title), isrc, @(duration), trackId ?: @"" ]];
		if (gISRCs.count > 50) [gISRCs removeObjectAtIndex:0];
	});
}

void RLCoverTrack(NSString *title, NSString *artist, NSString *album, double duration) {
	gTitle = title, gArtist = artist, gAlbum = album, gDuration = duration;
	if (!RLBool(@"animCover", YES)) { RLCoverStop(); gKey = nil; return; }
	NSString *key = [NSString stringWithFormat:@"%@\n%@", artist, album.length ? album : [@"\n" stringByAppendingString:title]];
	if ([key isEqualToString:gKey]) return;
	RLCoverStop();
	gKey = key;
	NSUInteger seq = ++gSeq;
	NSString *kept = [RLOfflineDir(title, artist, duration) stringByAppendingPathComponent:@"cover.mp4"];
	if (kept && [NSFileManager.defaultManager fileExistsAtPath:kept]) { gURL = [NSURL fileURLWithPath:kept].absoluteString; return; }
	if (!gCovers) gCovers = [NSCache new], gCovers.countLimit = 200;
	id hit = [gCovers objectForKey:key];
	if (hit) { gURL = hit == NSNull.null ? nil : hit; return; }
	RLCoverResolve(seq);
}

static NSArray<NSString *> *RLLines(NSURL *u) {
	NSData *d;
	NSString *text = RLGet(u.absoluteString, nil, 15, &d) == 200 && d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
	return [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
}

static double RLAttr(NSString *line, NSString *name) {
	NSRange r = [line rangeOfString:[NSString stringWithFormat:@"[:,]%@=", name] options:NSRegularExpressionSearch];
	return r.location == NSNotFound ? 0 : [line substringFromIndex:NSMaxRange(r)].doubleValue;
}

// Apple's motion art is fMP4 HLS, mostly one file with byte ranges: init + parts of one variant play as a plain file
static BOOL RLHLSSave(NSString *url, NSString *file) {
	NSURL *master = [NSURL URLWithString:url], *variant;
	double bw = 0, w = 0, bestBw = 0, bestW = 0;
	BOOL stream = NO;
	for (NSString *line in RLLines(master)) {
		if ([line hasPrefix:@"#EXT-X-STREAM-INF:"]) { bw = RLAttr(line, @"BANDWIDTH"), w = RLAttr(line, @"RESOLUTION"), stream = YES; continue; }
		if (!stream || !line.length || [line hasPrefix:@"#"]) continue;
		stream = NO;
		BOOL better = !variant || (w >= 960 ? bestW < 960 || bw < bestBw : bestW < 960 && w > bestW);
		if (better) variant = [NSURL URLWithString:line relativeToURL:master], bestBw = bw, bestW = w;
	}
	NSMutableArray<NSURL *> *parts = [NSMutableArray array];
	for (NSString *line in variant ? RLLines(variant) : nil) {
		NSString *uri = line;
		if ([line hasPrefix:@"#EXT-X-MAP:"]) {
			NSRange r = [line rangeOfString:@"URI=\"[^\"]+" options:NSRegularExpressionSearch];
			uri = r.location == NSNotFound ? nil : [line substringWithRange:NSMakeRange(r.location + 5, r.length - 5)];
		} else if (!line.length || [line hasPrefix:@"#"]) continue;
		NSURL *u = uri ? [NSURL URLWithString:uri relativeToURL:variant].absoluteURL : nil;
		if (u && ![parts containsObject:u]) [parts addObject:u];
	}
	NSMutableData *all = [NSMutableData data];
	for (NSURL *u in parts) {
		NSData *d;
		if (RLGet(u.absoluteString, nil, 60, &d) != 200 || !d) return NO;
		[all appendData:d];
	}
	return all.length && [all writeToFile:file atomically:YES];
}

BOOL RLCoverKeep(NSString *album, NSString *artist, NSString *title, NSString *file, NSString *covers) {
	NSFileManager *fm = NSFileManager.defaultManager;
	if ([fm fileExistsAtPath:file]) return YES;
	BOOL answered = YES;
	NSString *q = album.length ? [NSString stringWithFormat:@"album=%@&artist=%@", RLEnc(album), RLEnc(artist)] : [NSString stringWithFormat:@"title=%@&artist=%@", RLEnc(title), RLEnc(artist)];
	NSString *url = RLCoverLookup(q, &answered, NULL);
	if (!url) {
		RLLog(@"offline cover for %@: %@", title, answered ? @"none" : @"lookup failed");
		return answered;
	}
	NSString *shared = [[covers stringByAppendingPathComponent:[NSURL URLWithString:url].lastPathComponent.stringByDeletingPathExtension] stringByAppendingPathExtension:@"mp4"];
	BOOL ok = ([fm fileExistsAtPath:shared] || RLHLSSave(url, shared)) && (!link(shared.fileSystemRepresentation, file.fileSystemRepresentation) || [fm fileExistsAtPath:file]);
	RLLog(@"offline cover for %@: %@", title, ok ? @"saved" : @"download failed");
	return ok;
}

void RLCoverSetting(void) {
	gKey = nil;
	if (gTitle) RLCoverTrack(gTitle, gArtist, gAlbum, gDuration);
	else RLCoverStop();
}

static void RLCoverScan(CALayer *layer, CALayer *root, CALayer **best, CGFloat *size, BOOL *video) {
	for (CALayer *l in layer.sublayers) {
		if (l == gLayer || l.hidden || l.opacity < 0.01 || [l.delegate isKindOfClass:RLLyricsView.class]) continue;
		if ([l isKindOfClass:AVPlayerLayer.class]) { *video = YES; continue; }
		CGRect r = [l convertRect:l.bounds toLayer:root];
		if (l.contents && r.size.width >= 40 && r.size.width < root.bounds.size.width * 0.95 &&
		    fabs(r.size.width - r.size.height) < 2 && r.size.width > *size && CGRectContainsPoint(root.bounds, CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)))) {
			*size = r.size.width;
			*best = l;
		}
		RLCoverScan(l, root, best, size, video);
	}
}

CALayer *RLCoverLayer(UIView *player) {
	CALayer *cover = nil;
	CGFloat size = 0;
	BOOL video = NO;
	if (player) RLCoverScan(player.layer, player.layer, &cover, &size, &video);
	return cover;
}

// a playing muted AVPlayer still takes TIDAL's audio session: iOS shows TIDAL as playing and other apps get interrupted
BOOL RLLoopMayPlay(void) { return UIApplication.sharedApplication.applicationState == UIApplicationStateActive && RLStore.shared.playing; }

void RLCoverSync(UIView *player) {
	CALayer *cover = nil;
	CGFloat size = 0;
	BOOL video = NO;
	if (player && gURL) RLCoverScan(player.layer, player.layer, &cover, &size, &video);
	if (!cover || video) {
		[gPlayer pause];
		[gLayer removeFromSuperlayer];
		return;
	}
	if (![gPlaying isEqualToString:gURL]) {
		[gLooper disableLooping];
		[gPlayer pause];
		[gLayer removeFromSuperlayer];
		gPlayer = [AVQueuePlayer new];
		gPlayer.muted = YES;
		gPlayer.allowsExternalPlayback = NO;
		gPlayer.preventsDisplaySleepDuringVideoPlayback = NO;
		gPlayer.audiovisualBackgroundPlaybackPolicy = AVPlayerAudiovisualBackgroundPlaybackPolicyPauses;
		gLooper = [AVPlayerLooper playerLooperWithPlayer:gPlayer templateItem:[AVPlayerItem playerItemWithURL:[NSURL URLWithString:gURL]]];
		gPx = 0;
		gLayer = [AVPlayerLayer playerLayerWithPlayer:gPlayer];
		gLayer.videoGravity = AVLayerVideoGravityResizeAspectFill;
		gLayer.opacity = 0;
		gPlaying = gURL;
		RLLog(@"animated cover on %@ %.0fpt", cover.class, size);
	}
	CGFloat px = size * UIScreen.mainScreen.scale;
	if (px > gPx) {
		gPx = px;
		for (AVPlayerItem *i in gLooper.loopingPlayerItems) i.preferredMaximumResolution = CGSizeMake(px, px);
	}
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	if (gLayer.superlayer != cover) [cover addSublayer:gLayer];
	gLayer.frame = cover.bounds;
	gLayer.cornerRadius = cover.cornerRadius;
	gLayer.cornerCurve = cover.cornerCurve;
	gLayer.masksToBounds = YES;
	if (gLayer.opacity < 1 && gLayer.readyForDisplay) {
		CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
		fade.fromValue = @0;
		fade.duration = 0.3;
		[gLayer addAnimation:fade forKey:@"fade"];
		gLayer.opacity = 1;
	}
	[CATransaction commit];
	if (!RLLoopMayPlay()) [gPlayer pause];
	else if (gPlayer.rate == 0 && gPlayer.currentItem.status == AVPlayerItemStatusReadyToPlay) [gPlayer play];
}

#pragma mark - Album page header

static NSURLRequest *gTidalReq;
static Class gAlbumScene;
static const void *kRLAlbumKey = &kRLAlbumKey;

void RLTidalSeen(NSURLRequest *req) {
	NSURLRequest *r = [req copy];
	dispatch_async(dispatch_get_main_queue(), ^{ gTidalReq = r; });
}

@interface RLAlbumVideo : UIView
@end
@implementation RLAlbumVideo
+ (Class)layerClass { return AVPlayerLayer.class; }
- (void)resume {
	AVPlayer *p = ((AVPlayerLayer *)self.layer).player;
	if (self.window) [p play];
	else [p pause];
}
- (void)didMoveToWindow {
	[super didMoveToWindow];
	[self resume];
}
- (void)layoutSubviews {
	[super layoutSubviews];
	CGFloat px = self.bounds.size.width * UIScreen.mainScreen.scale;
	for (AVPlayerItem *i in ((AVQueuePlayer *)((AVPlayerLayer *)self.layer).player).items)
		if (px > i.preferredMaximumResolution.width) i.preferredMaximumResolution = CGSizeMake(px, px);
}
@end

static NSString *RLAlbumInfo(NSURLRequest *tpl, NSNumber *aid, NSString **artist) {
	NSURLComponents *c = [NSURLComponents componentsWithURL:tpl.URL resolvingAgainstBaseURL:NO];
	NSMutableArray *q = [NSMutableArray arrayWithObject:[NSURLQueryItem queryItemWithName:@"include" value:@"artists"]];
	for (NSURLQueryItem *i in c.queryItems)
		if ([i.name isEqualToString:@"countryCode"]) [q addObject:i];
	c.path = [@"/v2/albums/" stringByAppendingString:aid.stringValue];
	c.queryItems = q;
	NSData *d;
	NSInteger st = RLGet(c.URL.absoluteString, tpl.allHTTPHeaderFields, 10, &d);
	NSDictionary *json = st == 200 && d ? RLAs([NSJSONSerialization JSONObjectWithData:d options:0 error:nil], NSDictionary.class) : nil;
	NSDictionary *album = RLAs(json[@"data"], NSDictionary.class);
	NSArray *refs = RLAs(RLAs(RLAs(album[@"relationships"], NSDictionary.class)[@"artists"], NSDictionary.class)[@"data"], NSArray.class);
	NSString *first = RLAs(RLAs(refs.firstObject, NSDictionary.class)[@"id"], NSString.class);
	for (NSDictionary *inc in RLAs(json[@"included"], NSArray.class))
		if ([RLAs(inc, NSDictionary.class)[@"type"] isEqual:@"artists"] && (!*artist || [inc[@"id"] isEqual:first]))
			*artist = RLAs(RLAs(inc[@"attributes"], NSDictionary.class)[@"name"], NSString.class) ?: *artist;
	if (!json) RLLog(@"album %@ info: HTTP %ld", aid, (long)st);
	return RLAs(RLAs(album[@"attributes"], NSDictionary.class)[@"title"], NSString.class);
}

static AVPlayerLayer *RLVideoLayer(CALayer *l) {
	if ([l isKindOfClass:AVPlayerLayer.class] && ((AVPlayerLayer *)l).player.currentItem) return (AVPlayerLayer *)l;
	for (CALayer *s in l.sublayers) {
		AVPlayerLayer *p = RLVideoLayer(s);
		if (p) return p;
	}
	return nil;
}

static void RLAlbumPlay(UIView *cell, NSString *key, NSString *url, UIView *cover, UIView *back) {
	if (!cover) return;
	AVQueuePlayer *player = [AVQueuePlayer new];
	player.muted = YES;
	player.allowsExternalPlayback = NO;
	player.preventsDisplaySleepDuringVideoPlayback = NO;
	player.audiovisualBackgroundPlaybackPolicy = AVPlayerAudiovisualBackgroundPlaybackPolicyPauses;
	AVPlayerLooper *looper = [AVPlayerLooper playerLooperWithPlayer:player templateItem:[AVPlayerItem playerItemWithURL:[NSURL URLWithString:url]]];
	CGFloat px = cover.bounds.size.width * UIScreen.mainScreen.scale;
	for (AVPlayerItem *i in looper.loopingPlayerItems) i.preferredMaximumResolution = CGSizeMake(px, px);
	NSMutableArray *views = [NSMutableArray array];
	for (UIView *host in back ? @[ cover, back ] : @[ cover ]) {
		RLAlbumVideo *v = [[RLAlbumVideo alloc] initWithFrame:host.bounds];
		v.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
		v.userInteractionEnabled = NO;
		v.layer.cornerRadius = host.layer.cornerRadius;
		v.layer.cornerCurve = host.layer.cornerCurve;
		v.layer.masksToBounds = YES;
		((AVPlayerLayer *)v.layer).videoGravity = AVLayerVideoGravityResizeAspectFill;
		((AVPlayerLayer *)v.layer).player = player;
		[NSNotificationCenter.defaultCenter addObserver:v selector:@selector(resume) name:UIApplicationDidBecomeActiveNotification object:nil];
		[host addSubview:v];
		[views addObject:v];
	}
	objc_setAssociatedObject(cell, kRLAlbumKey, @[ key, looper, views ], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	RLLog(@"album header: animated cover on");
}

static NSInteger RLHead(NSURL *u) {
	NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:u];
	req.HTTPMethod = @"HEAD";
	dispatch_semaphore_t done = dispatch_semaphore_create(0);
	__block NSInteger st = 0;
	[[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
		st = [r isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)r).statusCode : 0;
		dispatch_semaphore_signal(done);
	}] resume];
	dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
	return st;
}

static void RLAlbumAttach(UIView *cell, NSString *key, NSString *url) {
	UIView *own = [cell valueForKey:@"animatedCoverView"];
	AVPlayerLayer *tl = own && !own.hidden ? RLVideoLayer(own.layer) : nil;
	if (!tl) return RLAlbumPlay(cell, key, url, [cell valueForKey:@"coverImageView"], [cell valueForKey:@"backgroundImageView"]);
	AVURLAsset *asset = (AVURLAsset *)tl.player.currentItem.asset;
	NSURL *tidal = [asset isKindOfClass:AVURLAsset.class] ? asset.URL : nil;
	objc_setAssociatedObject(cell, kRLAlbumKey, @[ key ], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	__weak UIView *weakCell = cell, *weakOwn = own;
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
		double apple = 0, mine = tidal.lastPathComponent.doubleValue;
		for (NSString *line in RLLines([NSURL URLWithString:url]))
			if ([line hasPrefix:@"#EXT-X-STREAM-INF:"]) apple = MAX(apple, RLAttr(line, @"RESOLUTION"));
		if (tidal && mine < 1280 && apple > mine && RLHead([tidal.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"1280x1280.mp4"]) == 200) mine = 1280;
		dispatch_async(dispatch_get_main_queue(), ^{
			RLLog(@"album header: Apple %.0fpx vs TIDAL %.0fpx, using %@", apple, mine, apple > mine ? @"Apple" : @"TIDAL");
			UIView *c = weakCell, *o = weakOwn;
			NSArray *now = c ? objc_getAssociatedObject(c, kRLAlbumKey) : nil;
			if (apple <= mine || !o || now.count != 1 || ![now[0] isEqual:key]) return;
			AVPlayerLayer *l = RLVideoLayer(o.layer);
			[l.player pause];
			l.player = nil;
			RLAlbumPlay(c, key, url, o, [c valueForKey:@"animatedBackgroundCoverView"]);
		});
	});
}

static NSString *RLAlbumFile(void) {
	return [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"PerigeeAlbumCovers.plist"];
}

static NSMutableDictionary *RLAlbumStore(void) {
	static NSMutableDictionary *store;
	if (!store) store = [NSMutableDictionary dictionaryWithContentsOfFile:RLAlbumFile()] ?: [NSMutableDictionary dictionary];
	return store;
}

static NSDictionary *RLAlbumSaved(NSNumber *aid) {
	NSDictionary *e = RLAs(RLAlbumStore()[aid.stringValue], NSDictionary.class);
	double age = NSDate.date.timeIntervalSince1970 - [e[@"t"] doubleValue];
	return e && age < (e[@"url"] || e[@"bg"] ? 14 : 3) * 86400 ? e : nil;
}

static void RLAlbumSave(NSNumber *aid, NSDictionary *found) {
	NSMutableDictionary *store = RLAlbumStore(), *e = [found mutableCopy];
	e[@"t"] = @(NSDate.date.timeIntervalSince1970);
	if (store.count > 3000) [store removeAllObjects];
	store[aid.stringValue] = e;
	NSDictionary *copy = [store copy];
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [copy writeToFile:RLAlbumFile() atomically:YES]; });
}

static void RLAlbumColor(UIView *cell, NSString *bg) {
	if (bg.length) [NSNotificationCenter.defaultCenter postNotificationName:@"PerigeeAlbumColor" object:cell userInfo:@{ @"bg" : bg }];
}

static void RLAlbumHeader(UIView *cell) {
	if (!cell.window) return;
	UIResponder *r = cell;
	while (r && ![r isKindOfClass:gAlbumScene] && ![r respondsToSelector:@selector(albumId)]) r = r.nextResponder;
	NSNumber *aid = r ? RLAs([r valueForKey:@"albumId"], NSNumber.class) : nil;
	if (!aid && !objc_getAssociatedObject(cell, kRLAlbumKey)) {
		NSMutableArray *chain = [NSMutableArray array];
		for (UIResponder *x = cell.nextResponder; x && chain.count < 12; x = x.nextResponder) [chain addObject:NSStringFromClass(x.class)];
		RLLog(@"album header: no album id, chain %@", [chain componentsJoinedByString:@" > "]);
	}
	BOOL anim = RLBool(@"animCover", YES);
	NSString *key = aid ? [NSString stringWithFormat:@"album:%@%@", aid, anim ? @"" : @":still"] : nil;
	NSArray *had = objc_getAssociatedObject(cell, kRLAlbumKey);
	if (key ? [had.firstObject isEqual:key] : !had) return;
	if (had.count == 3)
		for (UIView *v in had[2]) [v removeFromSuperview];
	objc_setAssociatedObject(cell, kRLAlbumKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	if (!key) return;
	NSDictionary *hit = RLAlbumSaved(aid);
	if (hit) {
		RLAlbumColor(cell, hit[@"bg"]);
		if (anim && hit[@"url"]) RLAlbumAttach(cell, key, hit[@"url"]);
		return;
	}
	NSURLRequest *tpl = gTidalReq;
	if (!tpl) return RLLog(@"album header: no TIDAL request seen yet");
	objc_setAssociatedObject(cell, kRLAlbumKey, @[ key ], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	__weak UIView *weakCell = cell;
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
		NSString *artist;
		NSString *album = RLAlbumInfo(tpl, aid, &artist);
		BOOL answered = album.length > 0;
		NSString *bg;
		NSString *url = answered ? RLCoverLookup([NSString stringWithFormat:@"album=%@&artist=%@&colors=1", RLEnc(album), RLEnc(artist ?: @"")], &answered, &bg) : nil;
		dispatch_async(dispatch_get_main_queue(), ^{
			NSMutableDictionary *found = [NSMutableDictionary dictionary];
			found[@"url"] = url, found[@"bg"] = bg;
			if (answered) RLAlbumSave(aid, found);
			RLLog(@"album header cover for %@: %@", album ?: aid, url ? @"found" : answered ? @"none" : @"lookup failed");
			UIView *c = weakCell;
			NSArray *now = c ? objc_getAssociatedObject(c, kRLAlbumKey) : nil;
			if (!c || now.count != 1 || ![now[0] isEqual:key]) return;
			RLAlbumColor(c, bg);
			if (anim && url) RLAlbumAttach(c, key, url);
		});
	});
}

static void (*orig_headerWindow)(UIView *, SEL);
static void hook_headerWindow(UIView *self, SEL _cmd) {
	orig_headerWindow(self, _cmd);
	RLAlbumHeader(self);
}

__attribute__((constructor)) static void RLAlbumInit(void) {
	if (RLCoreOff()) return;
	Class cell = objc_getClass("_TtC4WiMP29AlbumHeaderCollectionViewCell");
	gAlbumScene = objc_getClass("_TtC4WiMP10AlbumScene");
	SEL sel = @selector(didMoveToWindow);
	Method m = cell ? class_getInstanceMethod(cell, sel) : NULL;
	if (!m || !gAlbumScene) return RLLog(@"album header classes missing");
	if (class_addMethod(cell, sel, (IMP)hook_headerWindow, method_getTypeEncoding(m))) orig_headerWindow = (void *)method_getImplementation(m);
	else orig_headerWindow = (void *)method_setImplementation(m, (IMP)hook_headerWindow);
}
