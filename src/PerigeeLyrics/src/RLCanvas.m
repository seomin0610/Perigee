#import "RL.h"
#import <AVFoundation/AVFoundation.h>
#import <CommonCrypto/CommonDigest.h>
#import <unistd.h>

static NSCache *gCanvases;
static NSString *gTitle, *gArtist, *gKey, *gURL, *gPlaying;
static double gDuration;
static NSUInteger gSeq;
static AVQueuePlayer *gPlayer;
static AVPlayerLooper *gLooper;
static AVPlayerLayer *gLayer;
static CAGradientLayer *gShade;
static NSMapTable<CALayer *, NSNumber *> *gHidden;
static __weak CALayer *gCover;
static UIColor *gTint;

static id RLAs(id v, Class c) { return [v isKindOfClass:c] ? v : nil; }

static id RLJSONGet(NSString *url, NSDictionary *headers, BOOL *answered) {
	NSData *d;
	NSInteger st = RLGet(url, headers, 10, &d);
	if (st != 200 || !d) { *answered = NO; return nil; }
	return [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
}

static NSString *RLCanvasLookup(NSString *title, NSString *artist, double duration, NSArray *seen, BOOL *answered) {
	NSString *key = RLSpicyKey();
	if (![key hasPrefix:@"sl_pk_"]) return nil;
	NSMutableString *q = [NSMutableString stringWithFormat:@"title=%@&artist=%@&limit=5", RLEnc(title), RLEnc(artist)];
	if (duration > 0) [q appendFormat:@"&duration=%lld", llround(duration)];
	id found = RLJSONGet([@"https://api.spicylyrics.org/v1/tracks/search?" stringByAppendingString:q], @{ @"Authorization": [@"Bearer " stringByAppendingString:key] }, answered);
	NSArray *results = RLAs(RLAs(RLAs(found, NSDictionary.class)[@"Body"], NSDictionary.class)[@"results"], NSArray.class);
	NSString *isrc = seen[1], *tid = seen[3];
	NSDictionary *hit = nil;
	for (NSDictionary *r in results) {
		NSDictionary *ids = RLAs(RLAs(r, NSDictionary.class)[@"ids"], NSDictionary.class);
		if ((isrc.length && [[ids[@"isrc"] description] isEqualToString:isrc]) || (tid.length && [[ids[@"tidal"] description] isEqualToString:tid])) { hit = r; break; }
	}
	for (NSDictionary *r in hit ? @[] : results) {
		if (![RLAs(r, NSDictionary.class)[@"tier"] isEqual:@"exact"]) continue;
		if (duration > 0 && fabs([RLAs(r[@"duration"], NSNumber.class) doubleValue] - duration) > 2) continue;
		hit = r;
		break;
	}
	NSString *sid = RLAs(RLAs(hit[@"ids"], NSDictionary.class)[@"spotify"], NSString.class) ?: RLAs(hit[@"id"], NSString.class);
	if (!sid.length) return nil;
	id canvas = RLJSONGet([@"https://perigee.waterwave.space/api/canvas/" stringByAppendingString:RLEnc(sid)], nil, answered);
	NSString *url = RLAs(RLAs(canvas, NSDictionary.class)[@"canvas_url"], NSString.class);
	return [url hasPrefix:@"https://"] ? url : nil;
}

static void RLCanvasShowCover(void) {
	for (CALayer *l in gHidden.keyEnumerator.allObjects) l.opacity = [[gHidden objectForKey:l] floatValue];
	[gHidden removeAllObjects];
	gCover = nil;
}

static void RLCanvasHide(CALayer *l) {
	if (!gHidden) gHidden = [NSMapTable weakToStrongObjectsMapTable];
	if (![gHidden objectForKey:l]) [gHidden setObject:@(l.opacity) forKey:l];
	if (l.opacity != 0) l.opacity = 0;
}

static void RLCanvasHideRect(CALayer *layer, CALayer *root, CGRect want, int depth) {
	for (CALayer *l in layer.sublayers) {
		CGRect r = [l convertRect:l.bounds toLayer:root];
		if (fabs(CGRectGetMinX(r) - CGRectGetMinX(want)) < 4 && fabs(CGRectGetMinY(r) - CGRectGetMinY(want)) < 4 && fabs(r.size.width - want.size.width) < 8 && fabs(r.size.height - want.size.height) < 8) RLCanvasHide(l);
		else if (depth < 16) RLCanvasHideRect(l, root, want, depth + 1);
	}
}

static void RLCanvasHideVideos(CALayer *layer, int depth) {
	for (CALayer *l in layer.sublayers) {
		if ([l isKindOfClass:AVPlayerLayer.class]) RLCanvasHide(l);
		else if (depth < 14) RLCanvasHideVideos(l, depth + 1);
	}
}

static void RLCanvasStop(void) {
	[gLooper disableLooping];
	[gPlayer pause];
	[gLayer removeFromSuperlayer];
	gPlayer = nil;
	gLooper = nil;
	gLayer = nil;
	gShade = nil;
	gPlaying = gURL = nil;
	RLCanvasShowCover();
}

static NSString *RLCanvasFile(NSString *key) {
	static NSString *dir;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		dir = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"PerigeeCanvas"];
		[NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
		RLPruneDisk(dir, 100);
	});
	NSData *k = [key dataUsingEncoding:NSUTF8StringEncoding];
	unsigned char h[CC_SHA256_DIGEST_LENGTH];
	CC_SHA256(k.bytes, (CC_LONG)k.length, h);
	NSMutableString *name = [NSMutableString string];
	for (int i = 0; i < 16; i++) [name appendFormat:@"%02x", h[i]];
	return [[dir stringByAppendingPathComponent:name] stringByAppendingPathExtension:@"mp4"];
}

static void RLCanvasDownload(NSString *url, NSString *file, NSUInteger seq, NSString *title) {
	[[NSURLSession.sharedSession downloadTaskWithURL:[NSURL URLWithString:url] completionHandler:^(NSURL *tmp, NSURLResponse *r, NSError *e) {
		NSFileManager *fm = NSFileManager.defaultManager;
		BOOL ok = tmp && [r isKindOfClass:NSHTTPURLResponse.class] && ((NSHTTPURLResponse *)r).statusCode == 200 && ([fm moveItemAtURL:tmp toURL:[NSURL fileURLWithPath:file] error:nil] || [fm fileExistsAtPath:file]);
		dispatch_async(dispatch_get_main_queue(), ^{
			if (!ok) RLLog(@"canvas download for %@ failed: %@", title, e.localizedDescription ?: @"bad reply");
			else if (seq == gSeq) gURL = [NSURL fileURLWithPath:file].absoluteString;
		});
	}] resume];
}

static void RLCanvasResolve(NSUInteger seq, NSString *key, NSString *title, NSString *artist, double duration, NSString *file) {
	NSArray *seen = RLSeen(title, duration);
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
		BOOL answered = YES;
		NSString *url = RLCanvasLookup(title, artist, duration, seen, &answered);
		dispatch_async(dispatch_get_main_queue(), ^{
			if (answered) [gCanvases setObject:url ?: NSNull.null forKey:key];
			RLLog(@"canvas for %@ (ISRC %@): %@", title, seen[1] ?: @"unknown", url ? @"found" : answered ? @"none" : @"lookup failed");
			if (url && seq == gSeq) RLCanvasDownload(url, file, seq, title);
		});
	});
}

void RLCanvasTrack(NSString *title, NSString *artist, double duration) {
	gTitle = title, gArtist = artist, gDuration = duration;
	if (!RLBool(@"canvas", YES)) { RLCanvasStop(); gKey = nil; return; }
	NSString *key = [NSString stringWithFormat:@"%@\n%@", artist, title];
	if ([key isEqualToString:gKey]) return;
	RLCanvasStop();
	gKey = key;
	NSUInteger seq = ++gSeq;
	NSString *kept = [RLOfflineDir(title, artist, duration) stringByAppendingPathComponent:@"canvas.mp4"];
	NSString *file = kept && [NSFileManager.defaultManager fileExistsAtPath:kept] ? kept : RLCanvasFile(key);
	if ([NSFileManager.defaultManager fileExistsAtPath:file]) {
		[NSFileManager.defaultManager setAttributes:@{ NSFileModificationDate: NSDate.date } ofItemAtPath:file error:nil];
		gURL = [NSURL fileURLWithPath:file].absoluteString;
		return;
	}
	if (!gCanvases) gCanvases = [NSCache new], gCanvases.countLimit = 300;
	id cached = [gCanvases objectForKey:key];
	if (cached) {
		if (cached != NSNull.null) RLCanvasDownload(cached, file, seq, title);
		return;
	}
	RLCanvasResolve(seq, key, title, artist, duration, file);
}

BOOL RLCanvasKeep(NSString *title, NSString *artist, double duration, NSArray *seen, NSString *file) {
	NSFileManager *fm = NSFileManager.defaultManager;
	NSString *cached = RLCanvasFile([NSString stringWithFormat:@"%@\n%@", artist, title]);
	if ([fm fileExistsAtPath:file]) return YES;
	if ([fm fileExistsAtPath:cached] && (!link(cached.fileSystemRepresentation, file.fileSystemRepresentation) || [fm copyItemAtPath:cached toPath:file error:nil])) {
		RLLog(@"offline canvas for %@: saved from cache", title);
		return YES;
	}
	BOOL answered = YES;
	NSString *url = RLCanvasLookup(title, artist, duration, seen, &answered);
	NSData *d;
	if (url) answered = RLGet(url, nil, 60, &d) == 200 && [d writeToFile:file atomically:YES];
	RLLog(@"offline canvas for %@: %@", title, url ? (answered ? @"saved" : @"download failed") : answered ? @"none" : @"lookup failed");
	return answered;
}

void RLCanvasReload(void) {
	if (gKey) [gCanvases removeObjectForKey:gKey];
	RLCanvasSetting();
}

void RLCanvasSetting(void) {
	gKey = nil;
	if (gTitle) RLCanvasTrack(gTitle, gArtist, gDuration);
	else RLCanvasStop();
}

BOOL RLCanvasCovering(void) { return gHidden.count > 0; }

BOOL RLCanvasShowing(void) { return gLayer.superlayer && gLayer.opacity >= 1; }

UIColor *RLCanvasTint(void) { return gTint ?: UIColor.blackColor; }

static UIColor *RLTintFrom(UIColor *avg) {
	CGFloat h, s, b, a;
	if (![avg getHue:&h saturation:&s brightness:&b alpha:&a]) return UIColor.blackColor;
	return [UIColor colorWithHue:h saturation:MIN(s, 0.8) brightness:0.16 alpha:1];
}

static NSArray *RLShadeColors(void) {
	NSMutableArray *out = [NSMutableArray array];
	for (NSNumber *a in @[ @0.45, @0.15, @0.15, @0.6, @0.85 ])
		[out addObject:(id)[RLCanvasTint() colorWithAlphaComponent:a.doubleValue].CGColor];
	return out;
}

static void RLCanvasDump(CALayer *layer, CALayer *root, int depth, int *budget) {
	for (CALayer *l in layer.sublayers) {
		if (*budget <= 0) return;
		CGRect r = [l convertRect:l.bounds toLayer:root];
		if (r.size.width >= 120 && r.size.height >= 120 && r.size.width < root.bounds.size.width * 0.98) {
			(*budget)--;
			NSString *what = l.contents ? (__bridge_transfer NSString *)CFCopyTypeIDDescription(CFGetTypeID((__bridge CFTypeRef)l.contents)) : @"-";
			RLLog(@"canvas layer d%d %@ %@ %@ c:%@ op%.2f%@", depth, l.class, l.delegate ? NSStringFromClass([(NSObject *)l.delegate class]) : @"-", NSStringFromCGRect(r), what, l.opacity, l.hidden ? @" hidden" : @"");
		}
		if (depth < 16) RLCanvasDump(l, root, depth + 1, budget);
	}
}

void RLCanvasSync(RLBackdrop *backdrop, UIView *player, BOOL lyrics) {
	gTint = backdrop.avgColor ? RLTintFrom(backdrop.avgColor) : nil;
	if (!backdrop.window || !player || !gURL) {
		[gPlayer pause];
		[gLayer removeFromSuperlayer];
		RLCanvasShowCover();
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
		gLayer = [AVPlayerLayer playerLayerWithPlayer:gPlayer];
		gLayer.videoGravity = AVLayerVideoGravityResizeAspectFill;
		gLayer.opacity = 0;
		gShade = [CAGradientLayer layer];
		gShade.locations = @[ @0, @0.2, @0.5, @0.75, @1 ];
		gShade.colors = RLShadeColors();
		[gLayer addSublayer:gShade];
		gPlaying = gURL;
		RLLog(@"canvas on %@", NSStringFromCGRect(backdrop.bounds));
	}
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	if (gLayer.superlayer != backdrop.layer) [backdrop.layer addSublayer:gLayer];
	gLayer.frame = backdrop.layer.bounds;
	gShade.frame = gLayer.bounds;
	float want = lyrics ? 0 : 1;
	if (gLayer.opacity != want && gLayer.readyForDisplay) {
		CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
		fade.fromValue = @(gLayer.presentationLayer ? gLayer.presentationLayer.opacity : gLayer.opacity);
		fade.duration = 0.4;
		[gLayer addAnimation:fade forKey:@"fade"];
		gLayer.opacity = want;
	}
	[CATransaction commit];
	NSArray *shade = RLShadeColors();
	if (![gShade.colors isEqualToArray:shade]) gShade.colors = shade;
	if (lyrics || !RLLoopMayPlay()) [gPlayer pause];
	else if (gPlayer.rate == 0 && gPlayer.currentItem.status == AVPlayerItemStatusReadyToPlay) [gPlayer play];
	if (lyrics || gLayer.opacity < 1) { RLCanvasShowCover(); return; }
	if (!gCover.superlayer) {
		CALayer *c = RLCoverLayer(player);
		gCover = [c convertRect:c.bounds toLayer:player.layer].size.width >= player.bounds.size.width * 0.5 ? c : nil;
		static int dumps;
		if (gCover) RLLog(@"canvas: cover %@ %@", gCover.class, NSStringFromCGRect([gCover convertRect:gCover.bounds toLayer:player.layer]));
		else if (dumps++ < 1) {
			int budget = 40;
			RLLog(@"canvas: no cover layer found, dumping player");
			RLCanvasDump(player.layer, player.layer, 0, &budget);
		}
	}
	if (gCover) {
		RLCanvasHide(gCover);
		RLCanvasHideRect(player.layer, player.layer, [gCover convertRect:gCover.bounds toLayer:player.layer], 0);
	}
	RLCanvasHideVideos(player.layer, 0);
}
