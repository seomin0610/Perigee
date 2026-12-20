// Must hook setNowPlayingInfo: before RL/Meanings so they see the untouched info; turns itself off otherwise.
#import "LL.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <notify.h>

static const NSTimeInterval kTick = 0.25;
static const double kBreak = 4;
static const NSUInteger kMaxChars = 30;

@interface LLLine : NSObject
@property (nonatomic) double start, end;
@property (nonatomic, copy) NSArray<NSString *> *words;
@property (nonatomic, copy) NSArray<NSNumber *> *starts;
@property (nonatomic) id src;
@end
@implementation LLLine
@end

static void (*orig_setInfo)(MPNowPlayingInfoCenter *, SEL, NSDictionary *);
static NSDictionary *(*orig_getInfo)(MPNowPlayingInfoCenter *, SEL);

static NSObject *gLock;
static NSDictionary *gInfo;
static double gAt;
static NSString *gShown;
static NSTimer *gTimer;

#pragma mark - Lyrics

static NSArray<LLLine *> *LLFromRL(NSString *title) {
	static __weak NSArray *seen;
	static NSArray<LLLine *> *converted;
	Class c = NSClassFromString(@"RLStore");
	if (!c || ![c respondsToSelector:@selector(shared)]) return @[];
	id store = [c performSelector:@selector(shared)];
	if (![[store valueForKey:@"title"] isEqual:title]) return nil;
	NSInteger status = [[store valueForKey:@"status"] integerValue];
	if (status == 1) return nil;
	NSArray *lines = status == 2 ? [store valueForKey:@"lines"] : nil;
	if (!lines.count) return @[];
	if (lines == seen) return converted;

	NSMutableArray<LLLine *> *out = [NSMutableArray array];
	for (id l in lines) {
		LLLine *line = [LLLine new];
		line.src = l;
		line.start = [[l valueForKey:@"start"] doubleValue];
		line.end = [[l valueForKey:@"end"] doubleValue];
		NSMutableArray *words = [NSMutableArray array], *starts = [NSMutableArray array];
		NSMutableString *word = nil;
		for (id syl in [l valueForKey:@"main"]) {
			NSString *text = [syl valueForKey:@"text"];
			if (!word) {
				word = [NSMutableString string];
				[starts addObject:[syl valueForKey:@"start"]];
			}
			[word appendString:text ?: @""];
			if ([text hasSuffix:@" "]) {
				[words addObject:word];
				word = nil;
			}
		}
		if (word) [words addObject:word];
		line.words = words;
		line.starts = starts;
		[out addObject:line];
	}
	seen = lines;
	converted = out;
	return out;
}

static NSURLSessionDataTask *(*orig_dataTask)(NSURLSession *, SEL, NSURLRequest *, id);
NSMutableDictionary<NSString *, NSArray<NSString *> *> *gTidalTitles;
static NSMutableSet<NSString *> *gTidalAsked;
NSURLRequest *gTidalReq;
static NSURLSession *gTidalSession;

static NSArray<NSDictionary *> *LLReadTidal(NSURL *url, NSData *data) {
	NSDictionary *json = LLAs([NSJSONSerialization JSONObjectWithData:data options:0 error:nil], NSDictionary.class);
	if (!json) return nil;
	NSMutableArray *objs = [NSMutableArray array];
	id d = json[@"data"];
	if (LLAs(d, NSDictionary.class)) [objs addObject:d];
	if (LLAs(d, NSArray.class)) [objs addObjectsFromArray:d];
	[objs addObjectsFromArray:LLAs(json[@"included"], NSArray.class) ?: @[]];

	NSMutableDictionary *titles = [NSMutableDictionary dictionary], *lrcs = [NSMutableDictionary dictionary], *lyricsById = [NSMutableDictionary dictionary];
	for (NSDictionary *o in objs) {
		NSDictionary *a = LLAs(LLAs(o, NSDictionary.class)[@"attributes"], NSDictionary.class);
		NSString *oid = LLAs(o[@"id"], NSString.class);
		if (!oid) continue;
		if ([o[@"type"] isEqual:@"lyrics"]) lyricsById[oid] = LLAs(a[@"lrcText"], NSString.class) ?: @"";
		NSString *title = LLAs(a[@"title"], NSString.class), *version = LLAs(a[@"version"], NSString.class);
		if ([o[@"type"] isEqual:@"tracks"] && title) titles[oid] = @[ title, version.length ? [NSString stringWithFormat:@"%@ (%@)", title, version] : title ];
	}
	for (NSDictionary *o in objs) {
		if (![LLAs(o, NSDictionary.class)[@"type"] isEqual:@"tracks"] || !LLAs(o[@"id"], NSString.class)) continue;
		NSArray *rel = LLAs(LLAs(LLAs(o[@"relationships"], NSDictionary.class)[@"lyrics"], NSDictionary.class)[@"data"], NSArray.class);
		if (!rel) continue;
		NSString *lid = LLAs(LLAs(rel.firstObject, NSDictionary.class)[@"id"], NSString.class);
		lrcs[o[@"id"]] = (lid ? lyricsById[lid] : nil) ?: @"";
	}
	NSArray<NSString *> *p = url.pathComponents;
	NSUInteger n = p.count;
	if (n >= 4 && [p[n - 1] isEqualToString:@"lyrics"] && [p[n - 2] isEqualToString:@"relationships"] && [p[n - 4] isEqualToString:@"tracks"])
		lrcs[p[n - 3]] = [lyricsById.allValues.firstObject length] ? lyricsById.allValues.firstObject : @"";
	return @[ titles, lrcs ];
}

NSMutableURLRequest *LLTidalRequest(NSString *path, NSArray<NSURLQueryItem *> *query) {
	NSURLComponents *c = [NSURLComponents componentsWithURL:gTidalReq.URL resolvingAgainstBaseURL:NO];
	NSMutableArray *q = [query mutableCopy];
	for (NSURLQueryItem *i in c.queryItems)
		if ([i.name isEqualToString:@"countryCode"]) [q addObject:i];
	c.path = path;
	c.queryItems = q;
	NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:c.URL];
	req.allHTTPHeaderFields = gTidalReq.allHTTPHeaderFields;
	return req;
}

static void LLAskTitle(NSString *tid) {
	if (!gTidalReq || [gTidalAsked containsObject:[@"t" stringByAppendingString:tid]]) return;
	[gTidalAsked addObject:[@"t" stringByAppendingString:tid]];
	[[gTidalSession ?: NSURLSession.sharedSession dataTaskWithRequest:LLTidalRequest([@"/v2/tracks/" stringByAppendingString:tid], @[]) completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {}] resume];
}

static void LLNoteTidal(NSArray<NSDictionary *> *found) {
	[gTidalTitles addEntriesFromDictionary:found[0]];
	for (NSString *tid in found[1])
		if (!gTidalTitles[tid]) LLAskTitle(tid);
}

static NSURLSessionDataTask *hook_dataTask(NSURLSession *self, SEL _cmd, NSURLRequest *req, void (^done)(NSData *, NSURLResponse *, NSError *)) {
	NSURL *url = req.URL;
	if (!done || ![url.host hasSuffix:@"openapi.tidal.com"]) return orig_dataTask(self, _cmd, req, done);
	if ([req valueForHTTPHeaderField:@"Authorization"]) {
		NSURLRequest *r = [req copy];
		dispatch_async(dispatch_get_main_queue(), ^{
			gTidalReq = r;
			gTidalSession = self;
		});
	}
	return orig_dataTask(self, _cmd, req, ^(NSData *data, NSURLResponse *resp, NSError *err) {
		if (data && [resp isKindOfClass:NSHTTPURLResponse.class] && ((NSHTTPURLResponse *)resp).statusCode == 200) {
			NSArray *found = LLReadTidal(url, data);
			if (found) dispatch_async(dispatch_get_main_queue(), ^{ LLNoteTidal(found); });
		}
		done(data, resp, err);
	});
}

static NSArray<LLLine *> *LLLines(NSDictionary *info) {
	NSString *title = info[MPMediaItemPropertyTitle], *artist = info[MPMediaItemPropertyArtist];
	return title.length && artist.length ? LLFromRL(title) : nil;
}

#pragma mark - The line

static NSString *LLJoin(NSArray<NSString *> *words) {
	return [[words componentsJoinedByString:@""] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}

static NSString *LLPiece(LLLine *line, double t) {
	NSUInteger length = LLJoin(line.words).length;
	NSUInteger count = MAX((length + kMaxChars - 1) / kMaxChars, 1);
	NSUInteger target = (length + count - 1) / count;
	NSString *shown = nil;
	NSMutableArray *piece = [NSMutableArray array];
	NSUInteger pieceLen = 0, pieces = 0;
	for (NSUInteger i = 0; i <= line.words.count; i++) {
		NSString *w = i < line.words.count ? line.words[i] : nil;
		BOOL cut = !w || (pieceLen && (pieceLen + w.length > kMaxChars + 1 || (pieceLen >= target && pieces + 1 < count)));
		if (cut && piece.count) {
			if (!shown || [line.starts[i - piece.count] doubleValue] <= t) shown = LLJoin(piece);
			[piece removeAllObjects];
			pieceLen = 0;
			pieces++;
		}
		if (w) {
			[piece addObject:w];
			pieceLen += w.length;
		}
	}
	return shown.length ? shown : nil;
}

static double LLElapsed(NSDictionary *info, double at, double now) {
	return [info[MPNowPlayingInfoPropertyElapsedPlaybackTime] doubleValue] + [(info[MPNowPlayingInfoPropertyPlaybackRate] ?: @1) doubleValue] * (now - at);
}

static NSString *LLLineAt(NSDictionary *info, double t) {
	NSNumber *rate = info[MPNowPlayingInfoPropertyPlaybackRate];
	if (!LLOn(@"lyrics") || (rate && !rate.doubleValue)) return nil;
	NSArray<LLLine *> *lines = LLLines(info);
	NSInteger i = -1;
	for (NSInteger j = 0; j < (NSInteger)lines.count && lines[j].start <= t; j++) i = j;
	if (i < 0) return nil;
	LLLine *line = lines[i];
	BOOL nextFar = i + 1 == (NSInteger)lines.count || lines[i + 1].start - t > kBreak;
	if (t > line.end + kBreak && nextFar) return nil;
	return LLPiece(line, t);
}

static int gLockToken = NOTIFY_TOKEN_INVALID;

// the Dynamic Island flips its artwork on every card, and it only shows while unlocked
static BOOL LLLocked(void) {
	uint64_t state = 0;
	if (gLockToken != NOTIFY_TOKEN_INVALID) notify_get_state(gLockToken, &state);
	return state || !UIApplication.sharedApplication.protectedDataAvailable;
}

static int gBlankToken = NOTIFY_TOKEN_INVALID;

BOOL LLScreenOff(void) {
	uint64_t state = 0;
	if (gBlankToken != NOTIFY_TOKEN_INVALID) notify_get_state(gBlankToken, &state);
	return state != 0;
}

static BOOL LLFull(void) { return LLOn(@"lyrics") && LLOn(@"full") && LLTallKey() && LLLocked(); }

static id LLCardAt(NSDictionary *info, double t) {
	NSMutableArray<LLLine *> *lines = [NSMutableArray array];
	for (LLLine *l in LLLines(info))
		if (LLJoin(l.words).length) [lines addObject:l];
	NSInteger n = lines.count, i = -1, brk = -1;
	if (!n) return nil;
	double sungTo = 0, from = 0;
	for (NSInteger j = 0; j < n; j++) {
		if (lines[j].start <= t) i = j;
		if (brk < 0 && t >= sungTo && t < lines[j].start && lines[j].start - sungTo >= 5) brk = j, from = sungTo;
		sungTo = MAX(sungTo, lines[j].end);
	}
	NSString *(^text)(NSInteger) = ^NSString *(NSInteger k) { return k >= 0 && k < n ? LLJoin(lines[k].words) : @""; };
	NSString *(^tr)(NSInteger) = ^NSString *(NSInteger k) {
		id src = lines[k].src;
		if (!LLOn(@"tr") || ![src respondsToSelector:NSSelectorFromString(@"trText")]) return nil;
		NSString *s = [[src valueForKey:@"trText"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
		return s.length ? s : nil;
	};
	double now = CACurrentMediaTime();
	if (i + 1 < n) LLCard(info, text(i + 1), tr(i + 1), text(i + 2), -1, now + lines[i + 1].start - t, NO);
	if (brk >= 0) return LLCard(info, nil, nil, text(brk), MIN((NSInteger)((t - from) * 6 / (lines[brk].start - from)), 6), now, YES);
	if (i < 0 || (i == n - 1 && t > lines[i].end + 2.5)) return nil;
	return LLCard(info, text(i), tr(i), text(i + 1), -1, now, YES);
}

static NSDictionary *LLOut(NSDictionary *info, NSString *line, NSDictionary *art, id card, double t) {
	NSMutableDictionary *d = [info mutableCopy];
	d[MPNowPlayingInfoPropertyElapsedPlaybackTime] = @(t);
	if (line) d[MPMediaItemPropertyArtist] = line;
	[d addEntriesFromDictionary:art];
	LLCardInto(d, card);
	return d;
}

#pragma mark - Hooks

static __weak NSDictionary *gShownArt;
static id gShownCard;

// TIDAL only targets likeCommand on CarPlay, so on iPhone the lock screen star is ours
static void LLStar(void) {
	MPFeedbackCommand *c = MPRemoteCommandCenter.sharedCommandCenter.likeCommand;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		c.localizedTitle = c.localizedShortTitle = LLL(@"Full-Screen Lyrics");
		[c addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
			[NSUserDefaults.standardUserDefaults setBool:!LLOn(@"full") forKey:@"ll.full"];
			LLLog(@"star: full %d", LLOn(@"full"));
			LLSend(YES);
			return MPRemoteCommandHandlerStatusSuccess;
		}];
	});
	BOOL shown = LLOn(@"lyrics") && LLTallKey(), active = LLOn(@"full");
	if (c.enabled != shown) c.enabled = shown;
	if (c.active != active) c.active = active;
}

void LLSend(BOOL force) {
	LLStar();
	NSDictionary *info;
	double at;
	@synchronized (gLock) {
		info = gInfo;
		at = gAt;
	}
	if (!info[MPNowPlayingInfoPropertyElapsedPlaybackTime]) return;
	static double (*delay)(void);
	static dispatch_once_t once;
	dispatch_once(&once, ^{ delay = (double (*)(void))dlsym(RTLD_DEFAULT, "KRDelay"); });
	double t = LLElapsed(info, at, CACurrentMediaTime()), heard = t - (delay ? delay() : 0);
	BOOL full = LLFull();
	id card = full ? LLCardAt(info, heard) : nil;
	NSString *line = full ? nil : LLLineAt(info, heard);
	NSDictionary *art = LLArtFor(info);
	if (!force && art == gShownArt && card == gShownCard && (line == gShown || [line isEqualToString:gShown])) return;
	gShown = line;
	gShownArt = art;
	gShownCard = card;
	// straight to MediaPlayer: RL/Meanings wrap us and must not see the line as the artist
	orig_setInfo(MPNowPlayingInfoCenter.defaultCenter, @selector(setNowPlayingInfo:), LLOut(info, line, art, card, t));
}

static void LLTick(void) { LLSend(NO); }

static void LLSetTicking(BOOL on) {
	if (on == (gTimer != nil)) return;
	[gTimer invalidate];
	gTimer = nil;
	if (!on) return;
	gTimer = [NSTimer timerWithTimeInterval:kTick repeats:YES block:^(NSTimer *t) { LLTick(); }];
	[NSRunLoop.mainRunLoop addTimer:gTimer forMode:NSRunLoopCommonModes];
}

static void hook_setInfo(MPNowPlayingInfoCenter *self, SEL _cmd, NSDictionary *info) {
	double now = CACurrentMediaTime();
	@synchronized (gLock) {
		gInfo = [info copy];
		gAt = now;
	}
	NSNumber *rate = info[MPNowPlayingInfoPropertyPlaybackRate];
	BOOL playing = info[MPNowPlayingInfoPropertyElapsedPlaybackTime] && (!rate || rate.doubleValue > 0);
	if (!NSThread.isMainThread || !info[MPNowPlayingInfoPropertyElapsedPlaybackTime]) {
		dispatch_async(dispatch_get_main_queue(), ^{
			gShown = nil;
			gShownArt = nil;
			gShownCard = nil;
			LLSetTicking(playing);
			LLTick();
		});
		orig_setInfo(self, _cmd, info);
		return;
	}
	LLSetTicking(playing);
	LLSend(YES);
}

static NSDictionary *hook_getInfo(MPNowPlayingInfoCenter *self, SEL _cmd) {
	@synchronized (gLock) {
		if (gInfo) return gInfo;
	}
	return orig_getInfo(self, _cmd);
}

__attribute__((constructor)) static void LLInit(void) {
	if (NSClassFromString(@"TTCore") && ![NSUserDefaults.standardUserDefaults boolForKey:@"tt.TidalLockLyrics.enabled"]) return LLLog(@"turned off in TidalCore's settings");
	gLock = [NSObject new];
	Class c = MPNowPlayingInfoCenter.class;
	Method set = class_getInstanceMethod(c, @selector(setNowPlayingInfo:));
	Method get = class_getInstanceMethod(c, @selector(nowPlayingInfo));
	if (!set || !get) return LLLog(@"MPNowPlayingInfoCenter methods missing, off");

	Dl_info dl;
	if (!dladdr((void *)method_getImplementation(set), &dl) || !strstr(dl.dli_fname, "MediaPlayer"))
		return LLLog(@"setNowPlayingInfo: already hooked by %s — inject TidalLockLyrics before other tweaks. Off.", dl.dli_fname ?: "?");

	orig_setInfo = (void *)method_setImplementation(set, (IMP)hook_setInfo);
	orig_getInfo = (void *)method_setImplementation(get, (IMP)hook_getInfo);

	gTidalTitles = [NSMutableDictionary dictionary];
	gTidalAsked = [NSMutableSet set];
	Class s = NSClassFromString(@"__NSURLSessionLocal") ?: NSURLSession.class;
	SEL sel = @selector(dataTaskWithRequest:completionHandler:);
	Method m = class_getInstanceMethod(s, sel);
	if (m && class_addMethod(s, sel, (IMP)hook_dataTask, method_getTypeEncoding(m))) orig_dataTask = (void *)method_getImplementation(m);
	else if (m) orig_dataTask = (void *)method_setImplementation(m, (IMP)hook_dataTask);
	notify_register_dispatch("com.apple.springboard.lockstate", &gLockToken, dispatch_get_main_queue(), ^(int token) {
		LLLog(@"lock state %d", LLLocked());
		LLSend(YES);
	});
	notify_register_dispatch("com.apple.springboard.hasBlankedScreen", &gBlankToken, dispatch_get_main_queue(), ^(int token) {
		LLLog(@"screen %@", LLScreenOff() ? @"off" : @"on");
		if (!LLScreenOff()) LLSend(YES);
	});
	for (NSString *n in @[ UIApplicationProtectedDataWillBecomeUnavailable, UIApplicationProtectedDataDidBecomeAvailable ])
		[NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
			LLLog(@"%@, locked %d", note.name, LLLocked());
			LLSend(YES);
		}];
	LLSettingsInit();
	LLLog(@"loaded");
}
