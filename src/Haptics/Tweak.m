// Load after TidalLockLyrics (it must hook setNowPlayingInfo: first); before or after RL/Meanings is fine.
#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreHaptics/CoreHaptics.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <os/log.h>
#import <QuartzCore/QuartzCore.h>
#import <sqlite3.h>
#import "Analyze.h"
#import "Scene.h"

static void HTLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void HTLog(NSString *fmt, ...) {
	va_list args;
	va_start(args, fmt);
	NSString *line = [[NSString alloc] initWithFormat:fmt arguments:args];
	va_end(args);
	os_log(OS_LOG_DEFAULT, "[TidalHaptics] %{public}@", line);
}

static NSString *kISRCKey;

static void (*orig_setInfo)(MPNowPlayingInfoCenter *, SEL, NSDictionary *);
static NSURLSessionDataTask *(*orig_dataTask)(NSURLSession *, SEL, NSURLRequest *, id);

static NSMutableDictionary<NSString *, NSMutableArray<NSArray *> *> *gByTitle;
static NSMutableSet<NSString *> *gAsked;
static NSURLRequest *gTidalReq;
static NSURLSession *gTidalSession;
static NSDictionary *gInfo;
static double gAt;
static NSString *gChecked;
static NSNumber *gAvailable;

static NSString *const kOnKey = @"ht.enabled";
static NSString *const kAppleKey = @"ht.apple";
static NSString *const kFollowKey = @"ht.follow";
static NSString *const kStrengthKey = @"ht.strength";
static NSString *const kHandoffKey = @"ht.handoff";

static BOOL HTOn(void) { return [NSUserDefaults.standardUserDefaults boolForKey:kOnKey]; }
static BOOL HTHasCore(void) {
	static void *core;
	if (!core) core = dlsym(RTLD_DEFAULT, "TTV1Token");
	return core != NULL;
}
static BOOL HTApple(void) { return !HTHasCore() || [NSUserDefaults.standardUserDefaults boolForKey:kAppleKey]; }
static BOOL HTOwn(void) { return HTOn() && !HTApple(); }
typedef NS_ENUM(NSInteger, HTAwayMode) { HTAwayOwn, HTAwayApple, HTAwayOff };
static HTAwayMode HTAway(void) { return [[NSUserDefaults.standardUserDefaults objectForKey:kHandoffKey] ?: @(HTAwayApple) integerValue]; }
static BOOL HTOnScreen(void) { return UIApplication.sharedApplication.applicationState == UIApplicationStateActive; }
static BOOL HTSendISRC(void) { return HTOn() && (HTApple() || (HTAway() == HTAwayApple && !HTOnScreen())); }
static BOOL HTOwnNow(void) { return HTOwn() && (HTOnScreen() || HTAway() == HTAwayOwn); }

NSString *HTL(NSString *en) {
	static NSString *(*core)(NSString *);
	if (!core) core = (NSString *(*)(NSString *))dlsym(RTLD_DEFAULT, "TTLang");
	return core ? core(en) : en;
}

static id HTManager(void) {
	Class c = NSClassFromString(@"MAMusicHapticsManager");
	return c ? ((id (*)(id, SEL))objc_msgSend)(c, sel_registerName("sharedManager")) : nil;
}

static BOOL HTSystemOn(void) {
	id m = HTManager();
	return m && ((BOOL (*)(id, SEL))objc_msgSend)(m, sel_registerName("isActive"));
}

static id HTAs(id v, Class c) { return [v isKindOfClass:c] ? v : nil; }

static NSString *HTKey(NSString *title) {
	return [title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].lowercaseString;
}

static double HTDuration(id v) {
	if (HTAs(v, NSNumber.class)) return [v doubleValue];
	NSString *s = HTAs(v, NSString.class);
	if (![s hasPrefix:@"PT"]) return 0;
	double total = 0, n = 0;
	NSScanner *sc = [NSScanner scannerWithString:[s substringFromIndex:2]];
	while (!sc.isAtEnd && [sc scanDouble:&n]) {
		NSString *unit = nil;
		if (![sc scanCharactersFromSet:[NSCharacterSet characterSetWithCharactersInString:@"HMS"] intoString:&unit]) break;
		total += n * ([unit isEqualToString:@"H"] ? 3600 : [unit isEqualToString:@"M"] ? 60 : 1);
	}
	return total;
}

static void HTWalk(id o, NSMutableArray *out, int depth) {
	if (depth > 12) return;
	if (HTAs(o, NSArray.class)) {
		for (id x in o) HTWalk(x, out, depth + 1);
		return;
	}
	NSDictionary *d = HTAs(o, NSDictionary.class);
	if (!d) return;
	NSDictionary *a = [d[@"type"] isEqual:@"tracks"] ? HTAs(d[@"attributes"], NSDictionary.class) ?: d : d;
	NSString *isrc = HTAs(a[@"isrc"], NSString.class), *title = HTAs(a[@"title"], NSString.class);
	if (isrc.length && title.length) {
		NSNumber *dur = @(HTDuration(a[@"duration"]));
		NSString *tid = d[@"id"] ? [NSString stringWithFormat:@"%@", d[@"id"]] : @"";
		[out addObject:@[ title, isrc, dur, tid ]];
		NSString *version = HTAs(a[@"version"], NSString.class);
		if (version.length) [out addObject:@[ [NSString stringWithFormat:@"%@ (%@)", title, version], isrc, dur, tid ]];
	}
	for (id x in d.allValues) HTWalk(x, out, depth + 1);
}

#pragma mark - Now playing

static NSArray *HTMatch(NSDictionary *info) {
	NSString *title = HTAs(info[MPMediaItemPropertyTitle], NSString.class);
	if (!title.length) return nil;
	double dur = [info[MPMediaItemPropertyPlaybackDuration] doubleValue];
	NSArray *best = nil;
	double bestOff = 3;
	for (NSArray *e in gByTitle[HTKey(title)]) {
		double d = [e[1] doubleValue];
		if (!dur || !d) {
			if (!best) best = e;
			continue;
		}
		if (fabs(d - dur) <= bestOff) {
			bestOff = fabs(d - dur);
			best = e;
		}
	}
	return best;
}

static void HTCheck(NSString *isrc, NSString *title) {
	if ([isrc isEqualToString:gChecked]) return;
	gChecked = isrc;
	gAvailable = nil;
	id m = HTManager();
	if (!m) return HTLog(@"MAMusicHapticsManager missing (iOS 18+ only)");
	BOOL active = HTSystemOn();
	void (^done)(BOOL) = ^(BOOL available) {
		dispatch_async(dispatch_get_main_queue(), ^{
			if ([gChecked isEqualToString:isrc]) gAvailable = @(available);
		});
		HTLog(@"%@ %@: haptic track %@, Music Haptics setting %@", title, isrc, available ? @"available" : @"not available", active ? @"on" : @"off");
	};
	((void (*)(id, SEL, NSString *, id))objc_msgSend)(m, sel_registerName("checkHapticTrackAvailabilityForMediaMatchingCode:completionHandler:"), isrc, done);
}

static NSData *HTGet(NSString *url, NSDictionary *headers, NSInteger *status) {
	NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:15];
	req.allHTTPHeaderFields = headers;
	__block NSData *out;
	__block NSInteger code = 0;
	dispatch_semaphore_t sem = dispatch_semaphore_create(0);
	[[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
		code = [r isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)r).statusCode : 0;
		out = code == 200 ? d : nil;
		dispatch_semaphore_signal(sem);
	}] resume];
	dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
	if (status) *status = code;
	return out;
}

static NSString *HTFirst(NSData *d, NSString *pattern) {
	NSString *s = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
	NSRange r = s ? [s rangeOfString:pattern options:NSRegularExpressionSearch] : NSMakeRange(NSNotFound, 0);
	return r.location == NSNotFound ? nil : [s substringWithRange:r];
}

static NSString *HTAppleToken(BOOL fresh) {
	NSString *t = fresh ? nil : [NSUserDefaults.standardUserDefaults stringForKey:@"ht.amToken"];
	if (t) return t;
	NSDictionary *ua = @{ @"User-Agent": @"Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1" };
	NSString *js = HTFirst(HTGet(@"https://music.apple.com/us/search", ua, NULL), @"/assets/index~[A-Za-z0-9_-]+\\.js");
	t = js ? HTFirst(HTGet([@"https://music.apple.com" stringByAppendingString:js], ua, NULL), @"eyJ0[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+") : nil;
	if (t) [NSUserDefaults.standardUserDefaults setObject:t forKey:@"ht.amToken"];
	else HTLog(@"Apple Music token not found");
	return t;
}

static NSString *HTStorefront(void) {
	for (NSURLQueryItem *i in [NSURLComponents componentsWithURL:gTidalReq.URL resolvingAgainstBaseURL:NO].queryItems)
		if ([i.name isEqualToString:@"countryCode"] && i.value.length == 2) return i.value.lowercaseString;
	NSString *r = NSLocale.currentLocale.countryCode;
	return r.length == 2 ? r.lowercaseString : @"us";
}

static NSString *kStoreKey;
static NSMutableDictionary<NSString *, id> *gAppleIds;

static NSNumber *HTAppleSong(NSString *isrc, double dur, NSString *store) {
	NSString *url = [NSString stringWithFormat:@"https://amp-api.music.apple.com/v1/catalog/%@/songs?filter%%5Bisrc%%5D=%@&extend=hasHaptics", store, isrc];
	NSData *d = nil;
	for (int i = 0; i < 2 && !d; i++) {
		NSString *t = HTAppleToken(i > 0);
		if (!t) return nil;
		NSInteger status = 0;
		d = HTGet(url, @{ @"Authorization": [@"Bearer " stringByAppendingString:t], @"Origin": @"https://music.apple.com" }, &status);
		if (!d && status != 401 && status != 403) return nil;
	}
	for (NSDictionary *s in HTAs(HTAs(d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil, NSDictionary.class)[@"data"], NSArray.class)) {
		NSDictionary *a = HTAs(HTAs(s, NSDictionary.class)[@"attributes"], NSDictionary.class);
		NSString *sid = HTAs(s[@"id"], NSString.class);
		double ms = [HTAs(a[@"durationInMillis"], NSNumber.class) doubleValue];
		if (sid.longLongValue && [HTAs(a[@"hasHaptics"], NSNumber.class) boolValue] && [HTAs(a[@"isrc"], NSString.class) caseInsensitiveCompare:isrc] == NSOrderedSame && (!dur || !ms || fabs(ms / 1000 - dur) <= 2))
			return @(sid.longLongValue);
	}
	return nil;
}

static void HTLearn(NSArray<NSArray *> *found);

static void HTAskApple(NSString *isrc, double dur, NSString *title) {
	gAppleIds[isrc] = @"";
	NSString *store = HTStorefront();
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
		NSNumber *song = HTAppleSong(isrc, dur, store);
		HTLog(@"%@ %@: Apple song with haptics in %@: %@", title, isrc, store, song ?: @"none, sending the ISRC");
		dispatch_async(dispatch_get_main_queue(), ^{
			gAppleIds[isrc] = song ?: NSNull.null;
			HTLearn(@[]);
		});
	});
}

static NSDictionary *HTWithISRC(NSDictionary *info) {
	if (!kISRCKey || info[kISRCKey] || (kStoreKey && info[kStoreKey]) || !HTSendISRC()) return info;
	NSArray *m = HTMatch(info);
	NSString *isrc = [m[0] uppercaseString];
	if (!isrc) return info;
	double dur = [info[MPMediaItemPropertyPlaybackDuration] doubleValue] ?: [m[1] doubleValue];
	id song = kStoreKey ? gAppleIds[isrc] : NSNull.null;
	if (!song) HTAskApple(isrc, dur, info[MPMediaItemPropertyTitle]);
	if (![song isKindOfClass:NSNumber.class] && song != NSNull.null) return info;
	NSMutableDictionary *d = [info mutableCopy];
	if (song == NSNull.null) {
		HTCheck(isrc, info[MPMediaItemPropertyTitle]);
		d[kISRCKey] = isrc;
	} else {
		gChecked = isrc;
		gAvailable = @YES;
		d[kStoreKey] = song;
	}
	return d;
}
static void HTResend(NSDictionary *info);

static void hook_setInfo(MPNowPlayingInfoCenter *self, SEL _cmd, NSDictionary *info) {
	if (!NSThread.isMainThread) {
		orig_setInfo(self, _cmd, info);
		NSDictionary *copy = [info copy];
		double at = CACurrentMediaTime();
		dispatch_async(dispatch_get_main_queue(), ^{
			// a newer info may have been set on the main thread meanwhile
			if (at < gAt) return;
			gInfo = copy;
			gAt = at;
			HTLearn(@[]);
		});
		return;
	}
	gInfo = info ? HTWithISRC(info) : nil;
	gAt = CACurrentMediaTime();
	orig_setInfo(self, _cmd, gInfo);
}

static void HTLearn(NSArray<NSArray *> *found) {
	for (NSArray *f in found) {
		NSString *key = HTKey(f[0]);
		NSMutableArray *list = gByTitle[key] ?: (gByTitle[key] = [NSMutableArray array]);
		NSArray *e = @[ f[1], f[2], f[3] ];
		NSUInteger i = [list indexOfObjectPassingTest:^BOOL(NSArray *x, NSUInteger n, BOOL *stop) { return [x[0] isEqual:e[0]] && [x[1] isEqual:e[1]]; }];
		if (i == NSNotFound) [list addObject:e];
		else if (![list[i][2] length]) list[i] = e;
	}
	if (!gInfo || !kISRCKey || gInfo[kISRCKey] || (kStoreKey && gInfo[kStoreKey])) return;
	NSDictionary *with = HTWithISRC(gInfo);
	if (with != gInfo) HTResend(with);
}

static void HTResend(NSDictionary *info) {
	NSMutableDictionary *d = [info mutableCopy];
	double now = CACurrentMediaTime();
	if (d[MPNowPlayingInfoPropertyElapsedPlaybackTime])
		d[MPNowPlayingInfoPropertyElapsedPlaybackTime] = @([d[MPNowPlayingInfoPropertyElapsedPlaybackTime] doubleValue] + [(d[MPNowPlayingInfoPropertyPlaybackRate] ?: @1) doubleValue] * (now - gAt));
	gInfo = d;
	gAt = now;
	orig_setInfo(MPNowPlayingInfoCenter.defaultCenter, @selector(setNowPlayingInfo:), d);
}

#pragma mark - TIDAL's replies

static NSString *HTPlaybackTrack(NSURL *url) {
	NSArray<NSString *> *p = url.pathComponents;
	for (NSUInteger i = 0; i + 1 < p.count; i++) {
		if ([p[i] isEqualToString:@"trackManifests"] && [url.query containsString:@"usage=PLAYBACK"]) return p[i + 1];
		if (i + 2 < p.count && [p[i] isEqualToString:@"tracks"] && [p[i + 2] hasPrefix:@"playbackinfo"]) return p[i + 1];
	}
	return nil;
}

static void HTAsk(NSString *tid) {
	if (!gTidalReq || [gAsked containsObject:tid]) return;
	[gAsked addObject:tid];
	NSURLComponents *c = [NSURLComponents componentsWithURL:gTidalReq.URL resolvingAgainstBaseURL:NO];
	NSMutableArray *q = [NSMutableArray array];
	for (NSURLQueryItem *i in c.queryItems)
		if ([i.name isEqualToString:@"countryCode"]) [q addObject:i];
	c.path = [@"/v2/tracks/" stringByAppendingString:tid];
	c.queryItems = q;
	NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:c.URL];
	req.allHTTPHeaderFields = gTidalReq.allHTTPHeaderFields;
	[[gTidalSession ?: NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
		if (e) HTLog(@"track %@: %@", tid, e.localizedDescription);
	}] resume];
}

static NSURLSessionDataTask *hook_dataTask(NSURLSession *self, SEL _cmd, NSURLRequest *req, void (^done)(NSData *, NSURLResponse *, NSError *)) {
	NSURL *url = req.URL;
	if (!done || ![url.host hasSuffix:@"tidal.com"]) return orig_dataTask(self, _cmd, req, done);
	NSString *playing = HTPlaybackTrack(url);
	BOOL openapi = [url.host hasSuffix:@"openapi.tidal.com"] && [req valueForHTTPHeaderField:@"Authorization"];
	if (playing || openapi) {
		NSURLRequest *r = [req copy];
		dispatch_async(dispatch_get_main_queue(), ^{
			if (openapi) {
				gTidalReq = r;
				gTidalSession = self;
			}
			if (playing) HTAsk(playing);
		});
	}
	return orig_dataTask(self, _cmd, req, ^(NSData *data, NSURLResponse *resp, NSError *err) {
		if (data.length && data.length < 8 << 20 && [resp isKindOfClass:NSHTTPURLResponse.class] && ((NSHTTPURLResponse *)resp).statusCode == 200) {
			id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
			NSMutableArray *found = [NSMutableArray array];
			if (json) HTWalk(json, found, 0);
			if (found.count) dispatch_async(dispatch_get_main_queue(), ^{ HTLearn(found); });
		}
		done(data, resp, err);
	});
}

#pragma mark - Song analysis

enum { HTIdle, HTLoading, HTReady, HTFailed };
static const double kRate = 22050;
static const double kLead = 0.02;
static NSHashTable<AVPlayer *> *gPlayers;
static CHHapticEngine *gEngine;
static id<CHHapticAdvancedPatternPlayer> gRumble;
static NSMutableArray<id<CHHapticPatternPlayer>> *gLive;
static dispatch_source_t gTimer;
static NSString *gTrack;
static NSData *gTaps, *gLevels;
static double gSlot, gFailedAt, gUntil = -1, gSentTo = -1, gSentFrom, gSentAt;
static NSUInteger gNext;
static NSInteger gLoad;

static NSURLSession *HTSession(void) {
	static NSURLSession *s;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ s = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration]; });
	return s;
}

@interface HTMPD : NSObject <NSXMLParserDelegate>
@property (nonatomic) NSDictionary<NSString *, NSString *> *tmpl;
@property (nonatomic) NSUInteger count;
@end

@implementation HTMPD
- (void)parser:(NSXMLParser *)p didStartElement:(NSString *)e namespaceURI:(NSString *)ns qualifiedName:(NSString *)q attributes:(NSDictionary<NSString *, NSString *> *)a {
	if ([e isEqualToString:@"SegmentTemplate"]) _tmpl = a;
	else if ([e isEqualToString:@"S"] && _tmpl) _count += 1 + MAX(0, a[@"r"].integerValue);
}
- (void)parser:(NSXMLParser *)p didEndElement:(NSString *)e namespaceURI:(NSString *)ns qualifiedName:(NSString *)q {
	if ([e isEqualToString:@"SegmentTemplate"]) [p abortParsing];
}
@end

static NSArray<NSURL *> *HTDashParts(NSData *mpd) {
	HTMPD *m = [HTMPD new];
	NSXMLParser *p = [[NSXMLParser alloc] initWithData:mpd];
	p.delegate = m;
	[p parse];
	NSString *init = m.tmpl[@"initialization"], *media = m.tmpl[@"media"];
	NSURL *first = init ? [NSURL URLWithString:init] : nil;
	if (!first || !media || !m.count) return nil;
	NSMutableArray<NSURL *> *parts = [NSMutableArray arrayWithObject:first];
	NSInteger n = m.tmpl[@"startNumber"] ? m.tmpl[@"startNumber"].integerValue : 1;
	for (NSUInteger i = 0; i < m.count; i++) {
		NSURL *u = [NSURL URLWithString:[media stringByReplacingOccurrencesOfString:@"$Number$" withString:@(n + i).stringValue]];
		if (!u) return nil;
		[parts addObject:u];
	}
	return parts;
}

static void HTDownload(NSString *track, NSArray<NSURL *> *parts, void (^done)(NSURL *file)) {
	NSMutableArray *chunks = [NSMutableArray array];
	for (NSUInteger i = 0; i < parts.count; i++) [chunks addObject:NSNull.null];
	dispatch_group_t g = dispatch_group_create();
	for (NSUInteger i = 0; i < parts.count; i++) {
		dispatch_group_enter(g);
		[[HTSession() dataTaskWithURL:parts[i] completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
			if (d && ((NSHTTPURLResponse *)r).statusCode == 200) @synchronized (chunks) { chunks[i] = d; }
			dispatch_group_leave(g);
		}] resume];
	}
	dispatch_group_notify(g, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
		NSMutableData *all = [NSMutableData data];
		for (id c in chunks) {
			if (c == NSNull.null) {
				HTLog(@"%@: download failed (%lu parts)", track, (unsigned long)parts.count);
				return done(nil);
			}
			[all appendData:c];
		}
		NSString *ext = parts.count > 1 ? @"m4a" : parts[0].pathExtension.length ? parts[0].pathExtension : @"mp4";
		NSURL *dest = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:ext]]];
		done([all writeToURL:dest atomically:NO] ? dest : nil);
	});
}

static void HTFetch(NSString *track, void (^done)(NSURL *file)) {
	void (*token)(void (^)(NSString *)) = dlsym(RTLD_DEFAULT, "TTV1Token");
	if (!token) return done(nil);
	token(^(NSString *t) {
		if (!t) return done(nil);
		NSString *url = [NSString stringWithFormat:@"https://api.tidal.com/v1/tracks/%@/playbackinfo?audioquality=LOW&playbackmode=STREAM&assetpresentation=FULL", track];
		NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
		[req setValue:[@"Bearer " stringByAppendingString:t] forHTTPHeaderField:@"Authorization"];
		[[HTSession() dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
			NSDictionary *info = HTAs(d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil, NSDictionary.class);
			NSString *b64 = HTAs(info[@"manifest"], NSString.class), *type = HTAs(info[@"manifestMimeType"], NSString.class);
			NSData *raw = b64 ? [[NSData alloc] initWithBase64EncodedString:b64 options:0] : nil;
			NSArray<NSURL *> *parts = nil;
			if ([type isEqualToString:@"application/dash+xml"] && raw) parts = HTDashParts(raw);
			else if ([type isEqualToString:@"application/vnd.tidal.bts"]) {
				NSDictionary *m = HTAs(raw ? [NSJSONSerialization JSONObjectWithData:raw options:0 error:nil] : nil, NSDictionary.class);
				NSString *enc = HTAs(m[@"encryptionType"], NSString.class), *file = HTAs([HTAs(m[@"urls"], NSArray.class) firstObject], NSString.class);
				NSURL *src = file && (!enc || [enc isEqualToString:@"NONE"]) ? [NSURL URLWithString:file] : nil;
				if (src) parts = @[ src ];
			}
			if (!parts.count) {
				HTLog(@"%@: no plain audio (%ld %@ %@)", track, (long)((NSHTTPURLResponse *)r).statusCode, type, e.localizedDescription ?: @"");
				return done(nil);
			}
			HTDownload(track, parts, done);
		}] resume];
	});
}

static NSData *HTDecode(NSURL *file) {
	AVURLAsset *asset = [AVURLAsset URLAssetWithURL:file options:nil];
	__block AVAssetTrack *track;
	dispatch_semaphore_t sem = dispatch_semaphore_create(0);
	[asset loadTracksWithMediaType:AVMediaTypeAudio completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *e) {
		track = tracks.firstObject;
		dispatch_semaphore_signal(sem);
	}];
	dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
	if (!track) return nil;
	AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:nil];
	AVAssetReaderTrackOutput *out = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:@{
		AVFormatIDKey: @(kAudioFormatLinearPCM), AVLinearPCMBitDepthKey: @32, AVLinearPCMIsFloatKey: @YES, AVLinearPCMIsBigEndianKey: @NO,
		AVLinearPCMIsNonInterleaved: @NO, AVSampleRateKey: @(kRate), AVNumberOfChannelsKey: @1,
	}];
	if (!reader || ![reader canAddOutput:out]) return nil;
	[reader addOutput:out];
	if (![reader startReading]) return nil;
	NSMutableData *pcm = [NSMutableData data];
	CMSampleBufferRef sb;
	while ((sb = [out copyNextSampleBuffer])) {
		CMBlockBufferRef bb = CMSampleBufferGetDataBuffer(sb);
		size_t len = bb ? CMBlockBufferGetDataLength(bb) : 0, at = pcm.length;
		pcm.length += len;
		if (len) CMBlockBufferCopyDataBytes(bb, 0, len, (char *)pcm.mutableBytes + at);
		CFRelease(sb);
		if (pcm.length > 20 * 60 * kRate * sizeof(float)) {
			[reader cancelReading];
			break;
		}
	}
	if (reader.status == AVAssetReaderStatusFailed) HTLog(@"decode failed: %@", reader.error);
	return reader.status == AVAssetReaderStatusFailed ? nil : pcm;
}

static NSDictionary *HTAnalyzeFile(NSURL *file) {
	NSData *pcm = HTDecode(file);
	if (!pcm) return nil;
	HTResult r = HTAnalyze(pcm.bytes, pcm.length / sizeof(float), kRate);
	NSDictionary *d = @{ @"taps": [NSData dataWithBytes:r.taps length:r.count * sizeof(HTTap)], @"levels": [NSData dataWithBytes:r.levels length:r.slots * sizeof(float)], @"slot": @(r.slot) };
	free(r.taps);
	free(r.levels);
	return d;
}

static NSURL *HTCache(NSString *track) {
	NSURL *dir = [[NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"TidalHaptics"];
	[NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
	return [dir URLByAppendingPathComponent:[track stringByAppendingString:@".10.plist"]];
}

static void HTUse(NSString *track, NSDictionary *d) {
	if (![track isEqualToString:gTrack]) return;
	gTaps = HTAs(d[@"taps"], NSData.class);
	gLevels = HTAs(d[@"levels"], NSData.class);
	gSlot = [d[@"slot"] doubleValue];
	gLoad = HTReady;
	NSUInteger on = 0, slots = gLevels.length / sizeof(float);
	for (NSUInteger i = 0; i < slots; i++) on += ((const float *)gLevels.bytes)[i] > 0.02f;
	HTLog(@"%@: %lu taps, rumble %lu%% of the song", track, (unsigned long)(gTaps.length / sizeof(HTTap)), (unsigned long)(slots ? on * 100 / slots : 0));
	gUntil = -1;
}

static NSString *gRunning;

static NSURL *HTOffline(NSString *track) {
	NSString *db = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"Offliner/offline.sqlite"];
	sqlite3 *h = NULL;
	sqlite3_stmt *st;
	NSData *b = nil;
	if (sqlite3_open_v2(db.fileSystemRepresentation, &h, SQLITE_OPEN_READONLY, NULL) == SQLITE_OK &&
	    (sqlite3_busy_timeout(h, 2000), sqlite3_prepare_v2(h, "SELECT media_bookmark FROM offline_item WHERE resource_type = 'tracks' AND resource_id = ?", -1, &st, NULL)) == SQLITE_OK) {
		sqlite3_bind_text(st, 1, track.UTF8String, -1, SQLITE_TRANSIENT);
		if (sqlite3_step(st) == SQLITE_ROW && sqlite3_column_type(st, 0) == SQLITE_BLOB) b = [NSData dataWithBytes:sqlite3_column_blob(st, 0) length:sqlite3_column_bytes(st, 0)];
		sqlite3_finalize(st);
	}
	sqlite3_close(h);
	NSURL *u = b ? [NSURL URLByResolvingBookmarkData:b options:NSURLBookmarkResolutionWithoutUI relativeToURL:nil bookmarkDataIsStale:NULL error:nil] : nil;
	return u.isFileURL && [NSFileManager.defaultManager fileExistsAtPath:u.path] ? u : nil;
}

static void HTRun(NSString *track) {
	gRunning = track;
	void (^finish)(NSDictionary *) = ^(NSDictionary *d) {
		if (d) [d writeToURL:HTCache(track) error:nil];
		if (!d) HTLog(@"%@: no audio", track);
		dispatch_async(dispatch_get_main_queue(), ^{
			if ([gRunning isEqualToString:track]) gRunning = nil;
			if (d) return HTUse(track, d);
			if (![track isEqualToString:gTrack]) return;
			gLoad = HTFailed;
			gFailedAt = CACurrentMediaTime();
		});
	};
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
		NSURL *local = HTOffline(track);
		NSDictionary *d = local ? HTAnalyzeFile(local) : nil;
		if (local) HTLog(@"%@: downloaded file %@", track, d ? @"analysed" : @"unreadable");
		if (d) return finish(d);
		HTFetch(track, ^(NSURL *file) {
			dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
				NSDictionary *d = file ? HTAnalyzeFile(file) : nil;
				if (file) [NSFileManager.defaultManager removeItemAtURL:file error:nil];
				finish(d);
			});
		});
	});
}

static void HTLoad(NSString *track) {
	gTrack = track;
	gTaps = gLevels = nil;
	gUntil = -1;
	NSDictionary *cached = [NSDictionary dictionaryWithContentsOfURL:HTCache(track)];
	if (cached) return HTUse(track, cached);
	gLoad = HTLoading;
	if (![track isEqualToString:gRunning]) HTRun(track);
}

static void HTAhead(void) {
	static NSString *(*next)(void);
	static NSString *last;
	static double at;
	if (gRunning || CACurrentMediaTime() - at < 5) return;
	at = CACurrentMediaTime();
	if (!next) next = dlsym(RTLD_DEFAULT, "TTAudioNext");
	NSString *track = next ? next() : nil;
	if (!track || [track isEqualToString:last]) return;
	last = track;
	if (![NSFileManager.defaultManager fileExistsAtPath:HTCache(track).path]) {
		HTLog(@"%@: next song, analysing ahead", track);
		HTRun(track);
	}
}

static BOOL HTEngine(void) {
	if (gEngine) return YES;
	if (!CHHapticEngine.capabilitiesForHardware.supportsHaptics) return NO;
	NSError *e;
	CHHapticEngine *engine = [[CHHapticEngine alloc] initAndReturnError:&e];
	engine.playsHapticsOnly = YES;
	engine.autoShutdownEnabled = YES;
	engine.resetHandler = ^{
		dispatch_async(dispatch_get_main_queue(), ^{
			NSError *e;
			gRumble = nil;
			[gLive removeAllObjects];
			[gEngine startAndReturnError:&e];
		});
	};
	engine.stoppedHandler = ^(CHHapticEngineStoppedReason reason) {
		HTLog(@"engine stopped, reason %ld", (long)reason);
		dispatch_async(dispatch_get_main_queue(), ^{
			gRumble = nil;
			[gLive removeAllObjects];
		});
	};
	if (![engine startAndReturnError:&e]) {
		HTLog(@"no haptic engine: %@", e);
		return NO;
	}
	gEngine = engine;
	return YES;
}

// CoreHaptics raises instead of failing when error is nil (engine stopped in the background = app killed)
static BOOL HTPlay(id<CHHapticPatternPlayer> p) {
	NSError *e;
	return p && ([p startAtTime:CHHapticTimeImmediate error:&e] || ([gEngine startAndReturnError:&e] && [p startAtTime:CHHapticTimeImmediate error:&e]));
}

static NSDictionary *HTAhap(NSString *type, double at, double duration, float power, float sharpness) {
	NSMutableDictionary *e = [@{ @"Time": @(at), @"EventType": type,
	                             @"EventParameters": @[ @{ @"ParameterID": @"HapticIntensity", @"ParameterValue": @(power) },
	                                                    @{ @"ParameterID": @"HapticSharpness", @"ParameterValue": @(sharpness) } ] } mutableCopy];
	if (duration > 0) e[@"EventDuration"] = @(duration);
	return @{ @"Event": e };
}

// system sound vibration with a "Pattern" key is played by audiomxd as AHAP, also for apps in the background;
// it plays one pattern at a time (a second one fails 'busy'), so each one replaces the last
static void HTVibrate(NSArray *pattern) {
	static void (*vibe)(UInt32, UInt32, NSDictionary *);
	static void (*stop)(UInt32);
	if (!vibe) vibe = (void (*)(UInt32, UInt32, NSDictionary *))dlsym(RTLD_DEFAULT, "AudioServicesPlaySystemSoundWithVibration");
	if (!stop) stop = (void (*)(UInt32))dlsym(RTLD_DEFAULT, "AudioServicesStopSystemSound");
	if (stop) stop(4095);
	if (vibe && pattern.count) vibe(4095, 0, @{ @"Version": @1, @"Pattern": pattern, @"Intensity": @1 });
}

static void HTVibeStop(void) {
	if (gSentTo < 0) return;
	gSentTo = -1;
	HTVibrate(nil);
}

static CHHapticEventParameter *HTParam(CHHapticEventParameterID ident, float v) { return [[CHHapticEventParameter alloc] initWithParameterID:ident value:v]; }

static void HTRumble(NSArray<CHHapticParameterCurveControlPoint *> *points) {
	NSError *e;
	if ([[points valueForKeyPath:@"@max.value"] floatValue] < 0.02f) {
		[gRumble stopAtTime:CHHapticTimeImmediate error:&e];
		gRumble = nil;
		return;
	}
	if (!gRumble) {
		CHHapticEvent *ev = [[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticContinuous
		                                                 parameters:@[ HTParam(CHHapticEventParameterIDHapticIntensity, 1), HTParam(CHHapticEventParameterIDHapticSharpness, 0.1) ]
		                                               relativeTime:0
		                                                   duration:30];
		CHHapticPattern *pattern = [[CHHapticPattern alloc] initWithEvents:@[ ev ] parameters:@[] error:&e];
		id<CHHapticAdvancedPatternPlayer> p = pattern ? [gEngine createAdvancedPlayerWithPattern:pattern error:&e] : nil;
		p.loopEnabled = YES;
		if (!HTPlay(p)) return;
		gRumble = p;
	}
	static BOOL curvesFail;
	if (!curvesFail && points.count > 1) {
		CHHapticParameterCurve *curve = [[CHHapticParameterCurve alloc] initWithParameterID:CHHapticDynamicParameterIDHapticIntensityControl controlPoints:points relativeTime:0];
		if ([gRumble scheduleParameterCurve:curve atTime:CHHapticTimeImmediate error:&e]) return;
		curvesFail = YES;
		HTLog(@"rumble curve refused, sending levels instead: %@", e);
	}
	float level = points.count ? points[0].value : 0;
	if (![gRumble sendParameters:@[ [[CHHapticDynamicParameter alloc] initWithParameterID:CHHapticDynamicParameterIDHapticIntensityControl value:level relativeTime:0] ] atTime:CHHapticTimeImmediate error:&e])
		HTLog(@"rumble level refused: %@", e);
}

static void HTOffScreen(double now, double rate, double k, NSInteger follow) {
	// each swap costs audiomxd a few ms (sometimes ~80 ms) before the new pattern starts, so swap rarely
	if (gSentTo >= 0 && now < gSentTo - 0.5 && fabs(now - gSentFrom - (CACurrentMediaTime() - gSentAt) * rate) < 0.1) return;
	double until = now + 4;
	NSMutableArray<NSDictionary *> *pattern = [NSMutableArray array];
	const HTTap *taps = gTaps.bytes;
	NSUInteger count = gTaps.length / sizeof(HTTap), lo = 0, hi = count;
	while (lo < hi) {
		NSUInteger mid = (lo + hi) / 2;
		if (taps[mid].time < now - 0.08) lo = mid + 1;
		else hi = mid;
	}
	for (NSUInteger i = lo; i < count && taps[i].time < until; i++) {
		HTTap t = taps[i];
		if (follow == 2 && t.kind == HTSnare) continue;
		float power = fmin(1, t.strength * k * (t.kind == HTKick ? 1 : 0.8));
		double at = (t.time - now) / rate, end = at + (t.kind == HTKick ? 0.08 : 0.05);
		if (at >= 0) [pattern addObject:HTAhap(@"HapticTransient", at, 0, power, t.sharpness)];
		if (power >= 0.5f && end > 0) [pattern addObject:HTAhap(@"HapticContinuous", MAX(0, at), end - MAX(0, at), power * 0.8f, t.kind == HTKick ? 0 : 0.5f)];
	}
	const float *levels = gLevels.bytes;
	NSUInteger slots = gLevels.length / sizeof(float);
	if (follow != 1 && gSlot > 0 && now >= 0)
		for (NSUInteger i = (NSUInteger)(now / gSlot), n = 0; n < 128 && i * gSlot < until; i++, n++) {
			double a = MAX(i * gSlot, now), b = MIN((i + 1) * gSlot, until);
			float level = i < slots ? fmin(1, levels[i] * k * 0.6) : 0;
			if (b > a && level >= 0.02f) [pattern addObject:HTAhap(@"HapticContinuous", (a - now) / rate, (b - a) / rate, level, 0.1f)];
		}
	static BOOL said;
	if (!said) HTLog(@"off screen: haptics through system sound vibration");
	said = YES;
	HTVibrate(pattern);
	gSentTo = until;
	gSentFrom = now;
	gSentAt = CACurrentMediaTime();
}

static AVPlayer *HTPlayer(void) {
	for (AVPlayer *p in gPlayers)
		if (p.rate > 0 && !p.muted && !p.currentItem.presentationSize.width) return p;
	return nil;
}

static void HTStop(void) {
	HTVibeStop();
	if (gTimer) dispatch_source_cancel(gTimer);
	gTimer = nil;
	gUntil = -1;
	NSError *e;
	[gRumble stopAtTime:CHHapticTimeImmediate error:&e];
	gRumble = nil;
	for (id<CHHapticPatternPlayer> p in gLive) [p stopAtTime:CHHapticTimeImmediate error:&e];
	[gLive removeAllObjects];
}

static double HTKaraokeDelay(void) {
	static double (*delay)(void);
	static dispatch_once_t once;
	dispatch_once(&once, ^{ delay = (double (*)(void))dlsym(RTLD_DEFAULT, "KRDelay"); });
	return delay ? delay() : 0;
}

static void HTTick(void) {
	AVPlayer *p = HTPlayer();
	if (!p || !HTOwnNow()) return HTStop();
	static __weak AVPlayer *followed;
	if (p != followed) HTLog(@"following %@ %p at %.2f s", p.class, p, CMTimeGetSeconds(p.currentTime));
	followed = p;
	NSString *track = HTMatch(gInfo)[2];
	if ([track length] && (![track isEqualToString:gTrack] || (gLoad == HTFailed && CACurrentMediaTime() - gFailedAt > 30))) HTLoad(track);
	if (gLoad == HTReady && [track isEqualToString:gTrack]) HTAhead();
	double now = CMTimeGetSeconds(p.currentTime) + kLead - HTKaraokeDelay(), rate = p.rate;
	if (!gTaps || ![track isEqualToString:gTrack] || p.timeControlStatus != AVPlayerTimeControlStatusPlaying || !isfinite(now)) {
		gUntil = -1;
		HTVibeStop();
		return HTRumble(nil);
	}
	const HTTap *taps = gTaps.bytes;
	NSUInteger count = gTaps.length / sizeof(HTTap);
	if (gUntil < 0 || now > gUntil || gUntil - now > 0.3)
		for (gNext = 0; gNext < count && taps[gNext].time < now; gNext++);
	double end = now + 0.15, k = [[NSUserDefaults.standardUserDefaults objectForKey:kStrengthKey] ?: @1 doubleValue];
	NSInteger follow = [NSUserDefaults.standardUserDefaults integerForKey:kFollowKey];
	// iOS mutes CoreHaptics for backgrounded apps without an error (audiomxd AVHapticServer)
	if (!HTOnScreen()) {
		gUntil = -1;
		HTOffScreen(now, rate, k, follow);
		return HTRumble(nil);
	}
	HTVibeStop();
	NSMutableArray<CHHapticEvent *> *events = [NSMutableArray array];
	for (; gNext < count && taps[gNext].time < end; gNext++) {
		HTTap t = taps[gNext];
		if (follow == 2 && t.kind == HTSnare) continue;
		float power = fmin(1, t.strength * k * (t.kind == HTKick ? 1 : 0.8));
		double in = MAX(0, (t.time - now) / rate);
		HSAddHit(CACurrentMediaTime() + in, power, t.kind);
		[events addObject:[[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticTransient
		                                                parameters:@[ HTParam(CHHapticEventParameterIDHapticIntensity, power),
		                                                              HTParam(CHHapticEventParameterIDHapticSharpness, t.sharpness) ]
		                                              relativeTime:in]];
		if (power >= 0.5f)
			[events addObject:[[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticContinuous
			                                                parameters:@[ HTParam(CHHapticEventParameterIDHapticIntensity, power * 0.8f),
			                                                              HTParam(CHHapticEventParameterIDHapticSharpness, t.kind == HTKick ? 0 : 0.5f) ]
			                                              relativeTime:in
			                                                  duration:t.kind == HTKick ? 0.08 : 0.05]];
	}
	gUntil = end;
	if (events.count) {
		NSError *e;
		CHHapticPattern *pattern = [[CHHapticPattern alloc] initWithEvents:events parameters:@[] error:&e];
		id<CHHapticPatternPlayer> player = pattern ? [gEngine createPlayerWithPattern:pattern error:&e] : nil;
		if (HTPlay(player)) [gLive addObject:player];
		if (gLive.count > 8) [gLive removeObjectAtIndex:0];
	}
	NSMutableArray<CHHapticParameterCurveControlPoint *> *curve = [NSMutableArray array];
	const float *levels = gLevels.bytes;
	NSUInteger slots = gLevels.length / sizeof(float);
	if (follow != 1 && gSlot > 0 && now >= 0)
		for (NSUInteger i = (NSUInteger)(now / gSlot), first = i; curve.count < 16 && (i == first || i * gSlot < end + gSlot); i++)
			[curve addObject:[[CHHapticParameterCurveControlPoint alloc] initWithRelativeTime:i == first ? 0 : (i * gSlot - now) / rate
			                                                                            value:i < slots ? fmin(1, levels[i] * k * 0.6) : 0]];
	HSSetLevel(CACurrentMediaTime(), curve.firstObject.value);
	HTRumble(curve);
}

static void HTWake(void) {
	if (gTimer || !HTOwnNow() || !HTPlayer() || !HTEngine()) return;
	AVAudioSession *session = AVAudioSession.sharedInstance;
	HTLog(@"playing along: %@, output latency %.0f ms", session.currentRoute.outputs.firstObject.portType, session.outputLatency * 1000);
	gTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
	dispatch_source_set_timer(gTimer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 20, NSEC_PER_MSEC * 5);
	dispatch_source_set_event_handler(gTimer, ^{ HTTick(); });
	dispatch_resume(gTimer);
}

#pragma mark - Switch in TIDAL's Settings

static void HTApply(void) {
	HTWake();
	if (!gInfo || !kISRCKey) return;
	if (HTSendISRC()) return HTLearn(@[]);
	if (!gInfo[kISRCKey] && !(kStoreKey && gInfo[kStoreKey])) return;
	NSMutableDictionary *d = [gInfo mutableCopy];
	[d removeObjectForKey:kISRCKey];
	if (kStoreKey) [d removeObjectForKey:kStoreKey];
	HTResend(d);
}

static void HTSetOn(BOOL on) {
	[NSUserDefaults.standardUserDefaults setBool:on forKey:kOnKey];
	HTLog(@"switched %@", on ? @"on" : @"off");
	HTApply();
}

static NSString *HTAppleStatus(void) {
	if (!kISRCKey) return HTL(@"Needs iOS 18");
	if (!HTOn()) return nil;
	if (!gInfo) return HTL(@"Nothing playing");
	if (!gInfo[kISRCKey] && !(kStoreKey && gInfo[kStoreKey]))
		return [gAppleIds[[HTMatch(gInfo)[0] uppercaseString] ?: @""] isEqual:@""] ? HTL(@"This song: checking…") : HTL(@"This song: not identified (no ISRC)");
	if (!gAvailable) return HTL(@"This song: checking…");
	return gAvailable.boolValue ? HTL(@"This song: haptics available")
	                            : HTL(@"This song: Apple has no haptics for it");
}

static NSString *HTOwnStatus(void) {
	NSString *(*user)(void) = dlsym(RTLD_DEFAULT, "TTV1User");
	if (!CHHapticEngine.capabilitiesForHardware.supportsHaptics) return HTL(@"This iPhone can't play haptics.");
	if (!user || !user()) return HTL(@"Needs the secondary login to get the song's audio.");
	if (!HTOn()) return nil;
	NSString *track = HTMatch(gInfo)[2];
	NSString *now = !gInfo ? HTL(@"Nothing playing")
	                : ![track length] ? HTL(@"This song: not identified")
	                : ![track isEqualToString:gTrack] ? HTL(@"This song: analysed when it plays")
	                : gLoad == HTLoading ? HTL(@"This song: analysing…")
	                : gLoad == HTFailed ? HTL(@"This song: couldn't get its audio")
	                : [NSString stringWithFormat:HTL(@"This song: %lu taps"), (unsigned long)(gTaps.length / sizeof(HTTap))];
	return HTAway() == HTAwayApple ? [now stringByAppendingString:HTL(@"\nOff screen: Apple haptic tracks take over.")]
	     : HTAway() == HTAwayOff   ? [now stringByAppendingString:HTL(@"\nPlays while TIDAL is on screen.")]
	                               : now;
}

static NSString *HTStatus(void) {
	if (HTHasCore()) return HTApple() ? HTAppleStatus() : HTOwnStatus();
	NSString *note = HTL(@"Song analysis needs TidalCore; using Apple haptic tracks.");
	NSString *status = HTAppleStatus();
	return status ? [NSString stringWithFormat:@"%@\n%@", status, note] : note;
}

static UIMenu *HTMenu(void) {
	UIAction *toggle = [UIAction actionWithTitle:HTL(@"Music Haptics") image:nil identifier:nil handler:^(UIAction *a) { HTSetOn(!HTOn()); }];
	toggle.state = HTOn() ? UIMenuElementStateOn : UIMenuElementStateOff;
	toggle.subtitle = HTStatus();
	return [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[ toggle ]];
}

static void HTAddSettingsEntry(UIViewController *vc) {
	UINavigationItem *ni = vc.navigationItem;
	for (UIBarButtonItem *i in ni.rightBarButtonItems)
		if ([i.accessibilityIdentifier isEqualToString:@"ht.settings"]) return;
	UIDeferredMenuElement *fresh = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^done)(NSArray<UIMenuElement *> *)) { done(@[ HTMenu() ]); }];
	UIBarButtonItem *b = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"iphone.radiowaves.left.and.right"] menu:[UIMenu menuWithChildren:@[ fresh ]]];
	b.accessibilityIdentifier = @"ht.settings";
	b.accessibilityLabel = HTL(@"Music Haptics");
	ni.rightBarButtonItems = [ni.rightBarButtonItems ?: @[] arrayByAddingObject:b];
	if (vc.navigationController && !vc.navigationController.navigationBarHidden) return;

	dispatch_async(dispatch_get_main_queue(), ^{
		UITableView *table = nil;
		NSMutableArray<UIView *> *todo = [NSMutableArray arrayWithObject:vc.viewIfLoaded ?: [UIView new]];
		while (todo.count && !table) {
			UIView *v = todo.firstObject;
			[todo removeObjectAtIndex:0];
			if ([v isKindOfClass:UITableView.class]) table = (UITableView *)v;
			else [todo addObjectsFromArray:v.subviews];
		}
		if (!table || table.tableHeaderView) return;
		UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, table.bounds.size.width, 60)];
		header.accessibilityIdentifier = @"ht.settings";
		UILabel *label = [UILabel new];
		label.text = HTL(@"Music Haptics");
		label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
		label.frame = CGRectMake(20, 10, header.bounds.size.width - 110, 40);
		label.autoresizingMask = UIViewAutoresizingFlexibleWidth;
		UISwitch *sw = [UISwitch new];
		sw.on = HTOn();
		sw.frame = CGRectMake(header.bounds.size.width - 20 - sw.bounds.size.width, (60 - sw.bounds.size.height) / 2, sw.bounds.size.width, sw.bounds.size.height);
		sw.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
		[sw addAction:[UIAction actionWithHandler:^(UIAction *a) { HTSetOn(((UISwitch *)a.sender).on); }] forControlEvents:UIControlEventValueChanged];
		[header addSubview:label];
		[header addSubview:sw];
		table.tableHeaderView = header;
	});
}

@interface HTSettings : NSObject
@end
@implementation HTSettings
+ (NSArray *)ttSections {
	BOOL (^own)(void) = ^BOOL { return !HTApple(); };
	NSString *(*user)(void) = dlsym(RTLD_DEFAULT, "TTV1User");
	void (*login)(void) = dlsym(RTLD_DEFAULT, "TTV1Login");
	return @[ @{ @"items": @[
		@{ @"type": @"switch", @"key": kOnKey, @"default": @NO, @"title": HTL(@"Music Haptics"), @"set": ^(id v) { HTSetOn([v boolValue]); } },
		@{ @"type": @"choice", @"key": kAppleKey, @"default": @NO, @"title": HTL(@"Source"),
		   @"options": @[ @[ @NO, HTL(@"Song Analysis") ], @[ @YES, HTL(@"Apple Haptic Tracks") ] ], @"set": ^(id v) { HTApply(); } },
		@{ @"type": @"choice", @"key": kFollowKey, @"default": @0, @"title": HTL(@"Follows"), @"visible": own,
		   @"options": @[ @[ @0, HTL(@"Everything") ], @[ @1, HTL(@"Beat") ], @[ @2, HTL(@"Bass") ] ] },
		@{ @"type": @"slider", @"key": kStrengthKey, @"default": @1, @"title": HTL(@"Strength"), @"visible": own,
		   @"min": @0, @"max": @2, @"step": @0.05, @"neutral": @1, @"icons": @[ @"iphone", @"iphone.radiowaves.left.and.right" ], @"format": ^NSString *(double v) { return [NSString stringWithFormat:@"%.0f%%", v * 100]; } },
		@{ @"type": @"choice", @"key": kHandoffKey, @"default": @(HTAwayApple), @"title": HTL(@"Off Screen"), @"visible": own,
		   @"options": @[ @[ @(HTAwayOwn), HTL(@"Song Analysis") ], @[ @(HTAwayApple), HTL(@"Apple Haptic Tracks") ], @[ @(HTAwayOff), HTL(@"Off") ] ], @"set": ^(id v) { HTApply(); } },
		@{ @"type": @"action", @"title": HTL(@"Vibrations Preview"), @"visible": own, @"set": ^{ HTShowPreview(); } },
		@{ @"type": @"action", @"title": HTL(@"Secondary Login"), @"set": ^{ if (login) login(); },
		   @"visible": ^BOOL { return own() && login && user && !user(); } },
	],
	             @"footer": ^NSString * { return HTStatus(); } } ];
}
@end

static void (*orig_viewDidAppear)(UIViewController *, SEL, BOOL);
static void hook_viewDidAppear(UIViewController *self, SEL _cmd, BOOL animated) {
	orig_viewDidAppear(self, _cmd, animated);
	if ([self isKindOfClass:objc_getClass("_TtC4WiMP13SettingsScene")] && !NSClassFromString(@"TTCore")) HTAddSettingsEntry(self);
}

__attribute__((constructor)) static void HTInit(void) {
	if (NSClassFromString(@"TTCore") && ![NSUserDefaults.standardUserDefaults boolForKey:@"tt.TidalHaptics.enabled"]) return HTLog(@"turned off in TidalCore's settings");
	NSString *const *k = (NSString *const *)dlsym(RTLD_DEFAULT, "MPNowPlayingInfoPropertyInternationalStandardRecordingCode");
	kISRCKey = k ? *k : nil;
	NSString *const *sk = (NSString *const *)dlsym(RTLD_DEFAULT, "MPNowPlayingInfoPropertyiTunesStoreIdentifier");
	kStoreKey = sk ? *sk : nil;
	gAppleIds = [NSMutableDictionary dictionary];
	gByTitle = [NSMutableDictionary dictionary];
	gAsked = [NSMutableSet set];
	gPlayers = [NSHashTable weakObjectsHashTable];
	gLive = [NSMutableArray array];
	[NSNotificationCenter.defaultCenter addObserverForName:AVPlayerRateDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
		AVPlayer *p = HTAs(n.object, AVPlayer.class);
		dispatch_async(dispatch_get_main_queue(), ^{
			if (p) [gPlayers addObject:p];
			HTWake();
		});
	}];
	for (NSNotificationName name in @[ UIApplicationDidBecomeActiveNotification, UIApplicationWillResignActiveNotification, UIApplicationDidEnterBackgroundNotification ])
		[NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { HTApply(); }];

	Method set = class_getInstanceMethod(MPNowPlayingInfoCenter.class, @selector(setNowPlayingInfo:));
	if (!set) return HTLog(@"setNowPlayingInfo: missing, off");
	orig_setInfo = (void *)method_setImplementation(set, (IMP)hook_setInfo);

	Class s = NSClassFromString(@"__NSURLSessionLocal") ?: NSURLSession.class;
	SEL sel = @selector(dataTaskWithRequest:completionHandler:);
	Method m = class_getInstanceMethod(s, sel);
	if (m && class_addMethod(s, sel, (IMP)hook_dataTask, method_getTypeEncoding(m))) orig_dataTask = (void *)method_getImplementation(m);
	else if (m) orig_dataTask = (void *)method_setImplementation(m, (IMP)hook_dataTask);

	Method appear = class_getInstanceMethod(UIViewController.class, @selector(viewDidAppear:));
	orig_viewDidAppear = (void *)method_setImplementation(appear, (IMP)hook_viewDidAppear);

	HTLog(@"loaded, switch %@; Info.plist MusicHapticsSupported = %@", HTOn() ? @"on" : @"off", [NSBundle.mainBundle objectForInfoDictionaryKey:@"MusicHapticsSupported"]);
}
