#import "../PerigeeLyrics/src/RL.h"

@protocol WORealm
+ (id)defaultConfiguration;
+ (id)realmWithConfiguration:(id)config error:(NSError **)error;
- (NSURL *)fileURL;
- (id)allObjects:(NSString *)className;
- (BOOL)refresh;
- (id)schema;
- (NSArray *)objectSchema;
- (Class)objectClass;
- (NSString *)className;
@end

static NSMutableDictionary<NSString *, NSDictionary *> *gKept;
static NSMutableSet<NSString *> *gTried;
static dispatch_queue_t gSaveQ, gTrQ;
static NSUInteger gSeen = NSNotFound;

static id WOAs(id v, Class c) { return [v isKindOfClass:c] ? v : nil; }

static NSString *WORoot(void) {
	return [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"PerigeeOffline"];
}

static NSString *WODir(NSString *tid) { return [WORoot() stringByAppendingPathComponent:tid]; }

static NSMutableDictionary *WOKept(void) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		gKept = [NSMutableDictionary dictionary];
		gTried = [NSMutableSet set];
		gSaveQ = dispatch_queue_create("wl.offline", DISPATCH_QUEUE_SERIAL);
		gTrQ = dispatch_queue_create("wl.offline.tr", DISPATCH_QUEUE_SERIAL);
		for (NSString *tid in [NSFileManager.defaultManager contentsOfDirectoryAtPath:WORoot() error:nil]) {
			NSDictionary *i = [NSDictionary dictionaryWithContentsOfFile:[WODir(tid) stringByAppendingPathComponent:@"info.plist"]];
			if (i) gKept[tid] = i;
		}
	});
	return gKept;
}

static NSDictionary *WOGet(NSString *tid) {
	NSMutableDictionary *kept = WOKept();
	@synchronized (kept) { return kept[tid]; }
}

static void WOSet(NSString *tid, NSDictionary *info) {
	NSMutableDictionary *kept = WOKept();
	[info writeToFile:[WODir(tid) stringByAppendingPathComponent:@"info.plist"] atomically:YES];
	@synchronized (kept) { kept[tid] = info; }
}

NSString *RLOfflineDir(NSString *title, NSString *artist, double duration) {
	NSString *want = RLLineKey(title ?: @"");
	if (!want.length) return nil;
	NSMutableDictionary *kept = WOKept();
	@synchronized (kept) {
		for (int loose = 0; loose < 2; loose++)
			for (NSString *tid in kept) {
				NSDictionary *i = kept[tid];
				NSString *got = i[@"key"], *first = i[@"artist"];
				double d = [i[@"duration"] doubleValue];
				BOOL name = loose ? [got containsString:want] || [want containsString:got] : [got isEqualToString:want];
				BOOL who = !artist.length || !first.length || [artist containsString:first] || [i[@"artists"] containsString:artist];
				if (name && who && !(duration > 0 && d > 0 && fabs(d - duration) > 3)) return WODir(tid);
			}
	}
	return nil;
}

static void WOTrack(NSData *payload, NSMutableDictionary *live) {
	NSDictionary *t = WOAs(payload ? [NSJSONSerialization JSONObjectWithData:payload options:0 error:nil] : nil, NSDictionary.class);
	NSString *tid = WOAs(t[@"uuid"], NSString.class), *title = WOAs(t[@"title"], NSString.class);
	if (!tid.length || !title.length || [tid rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location != NSNotFound) return;
	NSMutableArray *names = [NSMutableArray array];
	for (id a in WOAs(t[@"artists"], NSArray.class)) {
		NSString *n = WOAs(WOAs(a, NSDictionary.class)[@"name"], NSString.class);
		if (n.length) [names addObject:n];
	}
	live[tid] = @{ @"title": title, @"key": RLLineKey(title), @"artist": names.firstObject ?: @"", @"artists": [names componentsJoinedByString:@", "],
		           @"album": WOAs(t[@"albumTitle"], NSString.class) ?: @"", @"duration": WOAs(t[@"durationInSeconds"], NSNumber.class) ?: @0 };
}

static BOOL WOFromDefaults(NSMutableDictionary *live, NSUInteger *size) {
	id v = [NSUserDefaults.standardUserDefaults objectForKey:@"tidal_offline_media_items"];
	if (!v) return YES;
	NSArray *items = WOAs(WOAs(v, NSData.class) ? [NSJSONSerialization JSONObjectWithData:v options:0 error:nil] : nil, NSArray.class);
	if (!items) return NO;
	*size += [v length];
	for (id i in items) {
		NSDictionary *item = WOAs(i, NSDictionary.class);
		NSString *payload = WOAs(item[@"payload"], NSString.class);
		if ([WOAs(item[@"uuid"], NSString.class) hasPrefix:@"track_"] && payload) WOTrack([[NSData alloc] initWithBase64EncodedString:payload options:0], live);
	}
	return YES;
}

// Exactly the app's default configuration: any other (readOnly, schema) would break TIDAL's own open of the same file
static BOOL WOFromRealm(NSMutableDictionary *live, NSUInteger *size) {
	Class<WORealm> realmClass = (Class<WORealm>)NSClassFromString(@"RLMRealm"), configClass = (Class<WORealm>)NSClassFromString(@"RLMRealmConfiguration");
	Class item = NSClassFromString(@"_TtC10OfflineKit16OfflineMediaItem");
	if (!realmClass || !configClass || !item) return NO;
	id<WORealm> config = [configClass defaultConfiguration];
	NSString *path = config.fileURL.path;
	if (!path || ![NSFileManager.defaultManager fileExistsAtPath:path]) return YES;
	NSError *error;
	id<WORealm> realm = [realmClass realmWithConfiguration:config error:&error];
	if (!realm) {
		RLLog(@"offline: realm %@", error.localizedDescription);
		return NO;
	}
	[realm refresh];
	NSString *name;
	for (id<WORealm> schema in [realm.schema objectSchema])
		if (schema.objectClass == item) name = schema.className;
	if (!name) return YES;
	for (id o in [realm allObjects:name]) {
		(*size)++;
		if ([[o valueForKey:@"internalType"] isEqual:@"track"]) WOTrack(WOAs([o valueForKey:@"payload"], NSData.class), live);
	}
	return YES;
}

static void WOTranslate(NSString *tid) {
	NSDictionary *info = WOGet(tid);
	NSString *lang = RLTrLang();
	if (!info || !RLBool(@"tr", NO) || [info[@"tr"] isEqual:lang]) return;
	if (!RLTranslateKeep(info[@"title"], info[@"artist"], tid, [WODir(tid) stringByAppendingPathComponent:@"tr"])) return;
	NSMutableDictionary *now = [WOGet(tid) mutableCopy];
	if (!now) return;
	now[@"tr"] = lang;
	WOSet(tid, now);
}

static void WOSave(NSString *tid) {
	NSDictionary *info = WOGet(tid);
	if (!info || [info[@"done"] boolValue]) return;
	NSString *dir = WODir(tid), *title = info[@"title"];
	dispatch_semaphore_t sem = dispatch_semaphore_create(0);
	RLFetchKeep(title, info[@"artist"], nil, [info[@"duration"] doubleValue], [dir stringByAppendingPathComponent:@"lyrics"], ^{ dispatch_semaphore_signal(sem); });
	BOOL settled = !dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC)), have = NO;
	for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) have |= [f hasPrefix:@"lyrics."];
	NSMutableDictionary *now = [WOGet(tid) mutableCopy];
	if (!now) return;
	now[@"tries"] = @([now[@"tries"] intValue] + 1);
	now[@"done"] = @(settled && (have || [now[@"tries"] intValue] >= 3));
	WOSet(tid, now);
	RLLog(@"offline save %@ (%@): %@", title, tid, have ? @"kept" : [now[@"done"] boolValue] ? @"no lyrics" : @"retry on next launch");
	dispatch_async(gTrQ, ^{ WOTranslate(tid); });
}

static void WOScan(BOOL force) {
	NSMutableDictionary *live = [NSMutableDictionary dictionary];
	NSUInteger size = 0;
	BOOL ok = WOFromDefaults(live, &size);
	if (![[NSUserDefaults.standardUserDefaults stringForKey:@"tidal_offline_storage_type"] isEqualToString:@"userDefaults"]) ok &= WOFromRealm(live, &size);
	if (!force && ok && size == gSeen) return;
	if (ok) gSeen = size;
	NSMutableDictionary *kept = WOKept();
	NSDictionary *all;
	@synchronized (kept) { all = [kept copy]; }
	NSUInteger added = 0, removed = 0;
	for (NSString *tid in live) {
		if ([gTried containsObject:tid]) continue;
		NSDictionary *i = all[tid];
		if (!i) {
			[NSFileManager.defaultManager createDirectoryAtPath:WODir(tid) withIntermediateDirectories:YES attributes:nil error:nil];
			NSMutableDictionary *m = [live[tid] mutableCopy];
			m[@"saved"] = NSDate.date;
			WOSet(tid, m);
			added++;
		}
		[gTried addObject:tid];
		if (![i[@"done"] boolValue]) dispatch_async(gSaveQ, ^{ WOSave(tid); });
		else if (![i[@"tr"] isEqual:RLTrLang()]) dispatch_async(gTrQ, ^{ WOTranslate(tid); });
	}
	for (NSString *tid in all) {
		if (!ok || live[tid]) continue;
		[NSFileManager.defaultManager removeItemAtPath:WODir(tid) error:nil];
		@synchronized (kept) { [kept removeObjectForKey:tid]; }
		[gTried removeObject:tid];
		removed++;
	}
	RLLog(@"offline scan: %lu downloaded, %lu new, %lu removed%@", (unsigned long)live.count, (unsigned long)added, (unsigned long)removed, ok ? @"" : @", store unreadable");
}

static void WOScanSoon(NSTimeInterval delay, BOOL force) {
	WOKept();
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), gSaveQ, ^{
		@autoreleasepool { WOScan(force); }
	});
}

__attribute__((constructor)) static void WOInit(void) {
	WOScanSoon(8, YES);
	for (NSString *n in @[ @"UIApplicationDidBecomeActiveNotification", @"WKApplicationDidBecomeActiveNotification" ])
		[NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:nil usingBlock:^(NSNotification *note) { WOScanSoon(2, NO); }];
	__block BOOL pending = NO;
	[NSNotificationCenter.defaultCenter addObserverForName:NSUserDefaultsDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
		dispatch_async(dispatch_get_main_queue(), ^{
			if (pending) return;
			pending = YES;
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
				pending = NO;
				WOScanSoon(0, NO);
			});
		});
	}];
	static dispatch_source_t timer;
	timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gSaveQ);
	dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC), 60 * NSEC_PER_SEC, 10 * NSEC_PER_SEC);
	dispatch_source_set_event_handler(timer, ^{
		@autoreleasepool { WOScan(NO); }
	});
	dispatch_resume(timer);
}
