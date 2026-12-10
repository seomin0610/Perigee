#import "RL.h"
#import <sqlite3.h>
#import <sys/stat.h>

static NSMutableDictionary<NSString *, NSDictionary *> *gKept;
static dispatch_queue_t gSaveQ, gTrQ;

static id RLAs(id v, Class c) { return [v isKindOfClass:c] ? v : nil; }

static NSString *RLKeptRoot(void) {
	return [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"PerigeeOffline"];
}

static NSString *RLKeptDir(NSString *tid) { return [RLKeptRoot() stringByAppendingPathComponent:tid]; }

static NSString *RLCoversDir(void) { return [RLKeptRoot() stringByAppendingPathComponent:@"covers"]; }

static NSMutableDictionary *RLKept(void) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		gKept = [NSMutableDictionary dictionary];
		gSaveQ = dispatch_queue_create("rl.offline", DISPATCH_QUEUE_SERIAL);
		gTrQ = dispatch_queue_create("rl.offline.tr", DISPATCH_QUEUE_SERIAL);
		[NSFileManager.defaultManager createDirectoryAtPath:RLCoversDir() withIntermediateDirectories:YES attributes:nil error:nil];
		for (NSString *tid in [NSFileManager.defaultManager contentsOfDirectoryAtPath:RLKeptRoot() error:nil]) {
			NSDictionary *i = [NSDictionary dictionaryWithContentsOfFile:[RLKeptDir(tid) stringByAppendingPathComponent:@"info.plist"]];
			if (i) gKept[tid] = i;
		}
	});
	return gKept;
}

static void RLKeptSet(NSString *tid, NSDictionary *info) {
	NSMutableDictionary *kept = RLKept();
	[info writeToFile:[RLKeptDir(tid) stringByAppendingPathComponent:@"info.plist"] atomically:YES];
	@synchronized (kept) { kept[tid] = info; }
}

NSDictionary *RLOfflineTrack(NSString *trackId) {
	NSMutableDictionary *kept = RLKept();
	@synchronized (kept) { return trackId ? kept[trackId] : nil; }
}

// offline titles come without the version and the artist may be all of them joined, so names match loosely like RLSeen
NSString *RLOfflineDir(NSString *title, NSString *artist, double duration) {
	NSString *want = RLLineKey(title ?: @"");
	if (!want.length) return nil;
	NSMutableDictionary *kept = RLKept();
	@synchronized (kept) {
		for (int loose = 0; loose < 2; loose++)
			for (NSString *tid in kept) {
				NSDictionary *i = kept[tid];
				NSString *got = i[@"key"], *first = i[@"artist"];
				double d = [i[@"duration"] doubleValue];
				BOOL name = loose ? [got containsString:want] || [want containsString:got] : [got isEqualToString:want];
				BOOL who = !artist.length || !first.length || [artist containsString:first] || [i[@"artists"] containsString:artist];
				if (name && who && !(duration > 0 && d > 0 && fabs(d - duration) > 3)) return RLKeptDir(tid);
			}
	}
	return nil;
}

static void RLKeptTranslate(NSString *tid) {
	NSDictionary *info = RLOfflineTrack(tid);
	NSString *lang = RLTrLang();
	if (!info || !RLBool(@"tr", NO) || [info[@"tr"] isEqual:lang]) return;
	if (!RLTranslateKeep(info[@"title"], info[@"artist"], tid, [RLKeptDir(tid) stringByAppendingPathComponent:@"tr"])) return;
	NSMutableDictionary *now = [RLOfflineTrack(tid) mutableCopy];
	if (!now) return;
	now[@"tr"] = lang;
	RLKeptSet(tid, now);
}

static void RLKeptSave(NSString *tid) {
	NSDictionary *info = RLOfflineTrack(tid);
	if (!info || [info[@"done"] boolValue]) return;
	NSString *dir = RLKeptDir(tid), *title = info[@"title"], *artist = info[@"artist"], *isrc = [info[@"isrc"] length] ? info[@"isrc"] : nil;
	double duration = [info[@"duration"] doubleValue];
	dispatch_semaphore_t sem = dispatch_semaphore_create(0);
	RLFetchKeep(title, artist, isrc, duration, [dir stringByAppendingPathComponent:@"lyrics"], ^{ dispatch_semaphore_signal(sem); });
	BOOL done = !dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC));
	if (RLBool(@"canvas", YES)) done &= RLCanvasKeep(title, artist, duration, @[ info[@"key"], isrc ?: @"", @(duration), tid ], [dir stringByAppendingPathComponent:@"canvas.mp4"]);
	if (RLBool(@"animCover", YES)) done &= RLCoverKeep(info[@"album"], artist, title, [dir stringByAppendingPathComponent:@"cover.mp4"], RLCoversDir());
	NSMutableDictionary *now = [RLOfflineTrack(tid) mutableCopy];
	if (!now) return;
	now[@"done"] = @(done);
	RLKeptSet(tid, now);
	dispatch_async(gTrQ, ^{ RLKeptTranslate(tid); });
	RLLog(@"offline save %@ (%@): %@", title, tid, done ? @"done" : @"retry on next launch");
}

static NSDictionary *RLIncAttrs(NSDictionary *inc, id ref) {
	NSDictionary *r = RLAs(ref, NSDictionary.class);
	return RLAs(RLAs(inc[[NSString stringWithFormat:@"%@:%@", r[@"type"], r[@"id"]]], NSDictionary.class)[@"attributes"], NSDictionary.class);
}

static void RLKeptAdd(NSString *tid, NSDictionary *track, NSDictionary *inc) {
	NSDictionary *a = RLAs(track[@"attributes"], NSDictionary.class), *rel = RLAs(track[@"relationships"], NSDictionary.class);
	NSString *title = RLAs(a[@"title"], NSString.class), *version = RLAs(a[@"version"], NSString.class);
	if (!title.length) return;
	if (version.length) title = [NSString stringWithFormat:@"%@ (%@)", title, version];
	NSMutableArray *names = [NSMutableArray array];
	for (id r in RLAs(RLAs(rel[@"artists"], NSDictionary.class)[@"data"], NSArray.class)) {
		NSString *n = RLAs(RLIncAttrs(inc, r)[@"name"], NSString.class);
		if (n) [names addObject:n];
	}
	NSString *album = RLAs(RLIncAttrs(inc, [RLAs(RLAs(rel[@"albums"], NSDictionary.class)[@"data"], NSArray.class) firstObject])[@"title"], NSString.class);
	NSDictionary *doc = @{ @"data": @{ @"id": tid, @"type": @"tracks", @"attributes": a }, @"links": @{ @"self": [@"/tracks/" stringByAppendingString:tid] } };
	NSDictionary *info = @{
		@"title": title, @"key": RLLineKey(title), @"artist": names.firstObject ?: @"", @"artists": [names componentsJoinedByString:@", "], @"album": album ?: @"",
		@"isrc": RLAs(a[@"isrc"], NSString.class) ?: @"", @"duration": @(RLISODuration(RLAs(a[@"duration"], NSString.class))), @"saved": NSDate.date,
		@"doc": [NSJSONSerialization dataWithJSONObject:doc options:0 error:nil] ?: NSData.data,
	};
	[NSFileManager.defaultManager createDirectoryAtPath:RLKeptDir(tid) withIntermediateDirectories:YES attributes:nil error:nil];
	RLKeptSet(tid, info);
	dispatch_async(gSaveQ, ^{ RLKeptSave(tid); });
}

static NSSet<NSString *> *RLStoreTracks(void) {
	NSString *db = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"Offliner/offline.sqlite"];
	sqlite3 *h = NULL;
	sqlite3_stmt *st;
	if (sqlite3_open_v2(db.fileSystemRepresentation, &h, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK ||
	    (sqlite3_busy_timeout(h, 2000), sqlite3_prepare_v2(h, "SELECT resource_id FROM offline_item WHERE resource_type = 'tracks'", -1, &st, NULL)) != SQLITE_OK) {
		sqlite3_close(h);
		return nil;
	}
	NSMutableSet *ids = [NSMutableSet set];
	int rc;
	while ((rc = sqlite3_step(st)) == SQLITE_ROW) {
		const unsigned char *s = sqlite3_column_text(st, 0);
		if (s) [ids addObject:@((const char *)s)];
	}
	sqlite3_finalize(st);
	sqlite3_close(h);
	return rc == SQLITE_DONE ? ids : nil;
}

static void RLKeptPrune(void) {
	NSSet *live = RLStoreTracks();
	if (!live) return RLLog(@"offline prune: can't read TIDAL's store");
	NSMutableDictionary *kept = RLKept();
	NSFileManager *fm = NSFileManager.defaultManager;
	NSDictionary *all;
	@synchronized (kept) { all = [kept copy]; }
	NSUInteger removed = 0;
	for (NSString *tid in all) {
		NSDictionary *i = all[tid];
		BOOL stored = [i[@"stored"] boolValue], here = [live containsObject:tid];
		if (here && !stored) {
			NSMutableDictionary *m = [i mutableCopy];
			m[@"stored"] = @YES;
			RLKeptSet(tid, m);
		}
		if (here && ![i[@"done"] boolValue]) dispatch_async(gSaveQ, ^{ RLKeptSave(tid); });
		else if (here && ![i[@"tr"] isEqual:RLTrLang()]) dispatch_async(gTrQ, ^{ RLKeptTranslate(tid); });
		if (here || (!stored && -[i[@"saved"] timeIntervalSinceNow] < 7 * 86400)) continue;
		[fm removeItemAtPath:RLKeptDir(tid) error:nil];
		@synchronized (kept) { [kept removeObjectForKey:tid]; }
		removed++;
	}
	// covers are shared by an album's tracks through hard links; one left with no track link is unused
	for (NSString *f in [fm contentsOfDirectoryAtPath:RLCoversDir() error:nil]) {
		NSString *p = [RLCoversDir() stringByAppendingPathComponent:f];
		struct stat s;
		if (!lstat(p.fileSystemRepresentation, &s) && s.st_nlink < 2) [fm removeItemAtPath:p error:nil];
	}
	RLLog(@"offline prune: %lu kept, %lu removed, store %lu", (unsigned long)(all.count - removed), (unsigned long)removed, (unsigned long)live.count);
}

static void RLKeptPruneSoon(NSArray<NSString *> *gone) {
	RLKept();
	dispatch_async(gSaveQ, ^{
		for (NSString *tid in gone) {
			NSMutableDictionary *m = [RLOfflineTrack(tid) mutableCopy];
			if (!m || [m[@"stored"] boolValue]) continue;
			m[@"stored"] = @YES;
			RLKeptSet(tid, m);
		}
	});
	for (NSNumber *s in @[ @5, @60 ]) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, s.intValue * NSEC_PER_SEC), gSaveQ, ^{ RLKeptPrune(); });
}

void RLOfflineTasks(NSData *data) {
	NSDictionary *doc = RLAs(data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil, NSDictionary.class);
	NSMutableDictionary *inc = [NSMutableDictionary dictionary];
	for (NSDictionary *o in RLAs(doc[@"included"], NSArray.class))
		if (RLAs(o, NSDictionary.class)) inc[[NSString stringWithFormat:@"%@:%@", o[@"type"], o[@"id"]]] = o;
	BOOL removed = NO;
	NSMutableArray *gone = [NSMutableArray array];
	for (NSDictionary *task in RLAs(doc[@"data"], NSArray.class)) {
		if (!RLAs(task, NSDictionary.class)) continue;
		NSDictionary *item = RLAs(RLAs(RLAs(task[@"relationships"], NSDictionary.class)[@"item"], NSDictionary.class)[@"data"], NSDictionary.class);
		NSString *tid = [item[@"type"] isEqual:@"tracks"] ? RLAs(item[@"id"], NSString.class) : nil;
		if ([RLAs(task[@"attributes"], NSDictionary.class)[@"action"] isEqual:@"REMOVE"]) {
			removed = YES;
			if (tid) [gone addObject:tid];
			continue;
		}
		NSDictionary *track = tid ? RLAs(inc[[@"tracks:" stringByAppendingString:tid]], NSDictionary.class) : nil;
		if (track && !RLOfflineTrack(tid)) RLKeptAdd(tid, track, inc);
	}
	if (removed) RLKeptPruneSoon(gone);
}

__attribute__((constructor)) static void RLOfflineInit(void) {
	if (!RLCoreOff()) RLKeptPruneSoon(nil);
}
