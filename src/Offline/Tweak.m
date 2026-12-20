#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <BackgroundTasks/BackgroundTasks.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <os/log.h>
#import <sqlite3.h>

static void OFLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void OFLog(NSString *fmt, ...) {
	va_list args;
	va_start(args, fmt);
	NSString *line = [[NSString alloc] initWithFormat:fmt arguments:args];
	va_end(args);
	os_log(OS_LOG_DEFAULT, "[TidalOffline] %{public}@", line);
}

static NSString *const kHandled = @"tt.offline.handled";
static NSString *const kV1 = @"tt.offline.v1";
static NSString *const kModePrefix = @"tt.offline.mode.";
static NSString *const kNames = @"tt.offline.names";
static NSString *const kInstall = @"tt.offline.installation";
static NSString *gAuth;
static NSMutableDictionary<NSString *, NSString *> *gTrackCollection;
static NSMutableSet<NSString *> *gWriting;
static NSMutableDictionary<NSString *, NSArray<NSURL *> *> *gDirect;
static char kJob, kProgress;

static NSString *OFL(NSString *en) {
	static NSString *(*core)(NSString *);
	if (!core) core = (NSString *(*)(NSString *))dlsym(RTLD_DEFAULT, "TTLang");
	return core ? core(en) : en;
}
static id OFAs(id v, Class c) { return [v isKindOfClass:c] ? v : nil; }

static NSURLSession *OFSession(void) {
	static NSURLSession *s;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ s = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration]; });
	return s;
}

static BOOL OFRemove(NSURLRequest *r) { return [r.HTTPMethod isEqualToString:@"DELETE"]; }

static BOOL OFInventory(NSURLRequest *r) {
	return ([r.HTTPMethod isEqualToString:@"POST"] || OFRemove(r)) && [r.URL.host hasSuffix:@"tidal.com"] && [r.URL.path hasSuffix:@"/relationships/offlineInventory"];
}

static NSString *OFManifestTrack(NSURLRequest *r) {
	NSURL *u = r.URL;
	if (![r.HTTPMethod isEqualToString:@"GET"] || ![u.host hasSuffix:@"tidal.com"] || ![u.path.stringByDeletingLastPathComponent hasSuffix:@"/trackManifests"] ||
	    ![u.query containsString:@"usage=DOWNLOAD"])
		return nil;
	NSString *track = u.lastPathComponent;
	return track.length && [track rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound ? track : nil;
}

static BOOL OFTasksRequest(NSURLRequest *r) {
	return [r.HTTPMethod isEqualToString:@"GET"] && [r.URL.host hasSuffix:@"tidal.com"] && [r.URL.path hasSuffix:@"/offlineTasks"];
}

static NSString *OFKey(id type, id ident) {
	NSString *t = OFAs(type, NSString.class), *i = OFAs(ident, NSString.class);
	return t && i ? [NSString stringWithFormat:@"%@:%@", t, i] : nil;
}

static id OFMode(NSString *key) {
	return key ? [NSUserDefaults.standardUserDefaults objectForKey:[kModePrefix stringByAppendingString:key]] : nil;
}

static void OFSetMode(NSString *key, BOOL v1) {
	if (key) [NSUserDefaults.standardUserDefaults setBool:v1 forKey:[kModePrefix stringByAppendingString:key]];
}

static BOOL OFHasCore(void) {
	static void *core;
	if (!core) core = dlsym(RTLD_DEFAULT, "TTV1Token");
	return core != NULL;
}

static BOOL OFUseV1(NSString *track) {
	if (!OFHasCore()) return NO;
	NSString *key;
	@synchronized (gTrackCollection) { key = gTrackCollection[track]; }
	id mode = OFMode(key ?: OFKey(@"tracks", track));
	return mode ? [mode boolValue] : [NSUserDefaults.standardUserDefaults boolForKey:kV1];
}

static NSString *OFInventoryKey(NSData *body) {
	NSDictionary *doc = OFAs(body ? [NSJSONSerialization JSONObjectWithData:body options:0 error:nil] : nil, NSDictionary.class);
	NSDictionary *item = OFAs([OFAs(doc[@"data"], NSArray.class) firstObject], NSDictionary.class);
	return OFKey(item[@"type"], item[@"id"]);
}

static sqlite3 *OFOpenStore(int flags) {
	NSURL *db = [[NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"Offliner/offline.sqlite"];
	sqlite3 *h;
	if (sqlite3_open_v2(db.path.fileSystemRepresentation, &h, flags, NULL) == SQLITE_OK) {
		sqlite3_busy_timeout(h, 2000);
		return h;
	}
	sqlite3_close(h);
	return NULL;
}

static BOOL OFStored(sqlite3 *h, NSString *key, UIImage **art) {
	NSRange colon = [key rangeOfString:@":"];
	sqlite3_stmt *st;
	*art = nil;
	if (!h || colon.location == NSNotFound || sqlite3_prepare_v2(h, "SELECT artwork_bookmark FROM offline_item WHERE resource_type = ? AND resource_id = ?", -1, &st, NULL) != SQLITE_OK) return YES;
	NSString *type = [key substringToIndex:colon.location];
	sqlite3_bind_text(st, 1, type.UTF8String, -1, SQLITE_TRANSIENT);
	sqlite3_bind_text(st, 2, [type isEqualToString:@"userCollectionTracks"] ? "me" : [key substringFromIndex:NSMaxRange(colon)].UTF8String, -1, SQLITE_TRANSIENT);
	BOOL found = sqlite3_step(st) == SQLITE_ROW;
	NSData *bookmark = found && sqlite3_column_type(st, 0) == SQLITE_BLOB ? [NSData dataWithBytes:sqlite3_column_blob(st, 0) length:sqlite3_column_bytes(st, 0)] : nil;
	sqlite3_finalize(st);
	NSURL *file = bookmark ? [NSURL URLByResolvingBookmarkData:bookmark options:0 relativeToURL:nil bookmarkDataIsStale:NULL error:nil] : nil;
	if (file) *art = [[UIImage imageWithContentsOfFile:file.path] imageByPreparingThumbnailOfSize:CGSizeMake(120, 120)];
	return found;
}

static NSString *OFFolder(void) {
	return [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"TidalOffline"];
}

static NSSet<NSString *> *OFStoreFiles(void) {
	sqlite3 *h = OFOpenStore(SQLITE_OPEN_READONLY);
	sqlite3_stmt *st;
	if (!h || sqlite3_prepare_v2(h, "SELECT media_bookmark FROM offline_item WHERE media_bookmark IS NOT NULL", -1, &st, NULL) != SQLITE_OK) {
		sqlite3_close(h);
		return nil;
	}
	NSMutableSet *files = [NSMutableSet set];
	int rc;
	while ((rc = sqlite3_step(st)) == SQLITE_ROW) {
		NSData *b = [NSData dataWithBytes:sqlite3_column_blob(st, 0) length:sqlite3_column_bytes(st, 0)];
		NSString *name = [[NSURL resourceValuesForKeys:@[ NSURLPathKey ] fromBookmarkData:b][NSURLPathKey] lastPathComponent];
		if (!name) {
			rc = SQLITE_ERROR;
			break;
		}
		[files addObject:name];
	}
	sqlite3_finalize(st);
	sqlite3_close(h);
	return rc == SQLITE_DONE ? files : nil;
}

// Offliner adds the row minutes after handoff: without the 10 min grace a fresh download gets deleted
static void OFCleanup(void) {
	@synchronized (gWriting) {
		NSSet *live = OFStoreFiles();
		if (!live) return OFLog(@"cleanup: can't read store");
		NSFileManager *fm = NSFileManager.defaultManager;
		NSArray *all = [fm contentsOfDirectoryAtPath:OFFolder() error:nil];
		NSUInteger removed = 0;
		for (NSString *f in all) {
			NSString *p = [OFFolder() stringByAppendingPathComponent:f];
			NSDictionary *a = [fm attributesOfItemAtPath:p error:nil];
			if ([live containsObject:f] || [gWriting containsObject:f] || ![a.fileType isEqual:NSFileTypeRegular] || -a.fileModificationDate.timeIntervalSinceNow < 600) continue;
			removed += [fm removeItemAtPath:p error:nil];
		}
		OFLog(@"cleanup: removed %lu, store %lu, folder %lu", (unsigned long)removed, (unsigned long)live.count, (unsigned long)all.count);
	}
}

static void OFCleanupSoon(void) {
	for (NSNumber *s in @[ @5, @60 ])
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, s.intValue * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ OFCleanup(); });
}

static void OFLearnTasks(NSData *data) {
	NSDictionary *doc = OFAs(data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil, NSDictionary.class);
	NSMutableDictionary *seen = [NSMutableDictionary dictionary];
	for (NSDictionary *inc in OFAs(doc[@"included"], NSArray.class)) {
		NSDictionary *a = OFAs(OFAs(inc, NSDictionary.class)[@"attributes"], NSDictionary.class);
		NSString *key = OFKey(inc[@"type"], inc[@"id"]), *name = OFAs(a[@"name"], NSString.class) ?: OFAs(a[@"title"], NSString.class);
		if (key && name) seen[key] = name;
	}
	NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
	NSMutableDictionary *names = [[d dictionaryForKey:kNames] mutableCopy] ?: [NSMutableDictionary dictionary];
	for (NSDictionary *task in OFAs(doc[@"data"], NSArray.class)) {
		NSDictionary *rel = OFAs(OFAs(task, NSDictionary.class)[@"relationships"], NSDictionary.class);
		NSDictionary *item = OFAs(OFAs(rel[@"item"], NSDictionary.class)[@"data"], NSDictionary.class);
		NSDictionary *coll = OFAs(OFAs(rel[@"collection"], NSDictionary.class)[@"data"], NSDictionary.class);
		if ([OFAs(OFAs(task, NSDictionary.class)[@"attributes"], NSDictionary.class)[@"action"] isEqual:@"REMOVE"]) {
			OFCleanupSoon();
			continue;
		}
		NSString *track = [item[@"type"] isEqual:@"tracks"] ? OFAs(item[@"id"], NSString.class) : nil;
		if (!track) continue;
		NSString *key = OFKey(coll[@"type"], coll[@"id"]) ?: OFKey(@"tracks", track);
		@synchronized (gTrackCollection) { gTrackCollection[track] = key; }
		if (!OFMode(key)) OFSetMode(key, [d boolForKey:kV1]);
		if (seen[key]) names[key] = seen[key];
	}
	[d setObject:names forKey:kNames];
}

static NSString *OFQuality(NSURL *u) {
	NSMutableArray *formats = [NSMutableArray array];
	for (NSURLQueryItem *q in [NSURLComponents componentsWithURL:u resolvingAgainstBaseURL:NO].queryItems)
		if ([q.name hasPrefix:@"formats"] && q.value) [formats addObjectsFromArray:[q.value componentsSeparatedByString:@","]];
	for (NSArray *p in @[ @[ @"FLAC_HIRES", @"HI_RES_LOSSLESS" ], @[ @"FLAC", @"LOSSLESS" ], @[ @"AACLC", @"HIGH" ] ])
		if ([formats containsObject:p[0]]) return p[1];
	return @"LOW";
}

static NSData *OFBody(NSURLRequest *r) {
	if (r.HTTPBody || !r.HTTPBodyStream) return r.HTTPBody;
	NSMutableData *d = [NSMutableData data];
	NSInputStream *s = r.HTTPBodyStream;
	uint8_t buf[4096];
	NSInteger n;
	[s open];
	while ((n = [s read:buf maxLength:sizeof buf]) > 0) [d appendBytes:buf length:n];
	[s close];
	return d;
}

#pragma mark - v1 manifest

@interface OFMPD : NSObject <NSXMLParserDelegate>
@property (nonatomic) NSDictionary<NSString *, NSString *> *tmpl;
@property (nonatomic) NSMutableArray<NSNumber *> *durations;
@end

@implementation OFMPD
- (void)parser:(NSXMLParser *)p didStartElement:(NSString *)e namespaceURI:(NSString *)ns qualifiedName:(NSString *)q attributes:(NSDictionary<NSString *, NSString *> *)a {
	if ([e isEqualToString:@"SegmentTemplate"]) _tmpl = a;
	else if ([e isEqualToString:@"S"] && _tmpl)
		for (NSInteger i = 0; i <= MAX(0, a[@"r"].integerValue); i++) [_durations addObject:@(a[@"d"].doubleValue)];
}
- (void)parser:(NSXMLParser *)p didEndElement:(NSString *)e namespaceURI:(NSString *)ns qualifiedName:(NSString *)q {
	if ([e isEqualToString:@"SegmentTemplate"]) [p abortParsing];
}
@end

static NSString *OFHLS(NSData *mpd, NSMutableArray<NSURL *> *parts) {
	OFMPD *m = [OFMPD new];
	m.durations = [NSMutableArray array];
	NSXMLParser *p = [[NSXMLParser alloc] initWithData:mpd];
	p.delegate = m;
	[p parse];
	NSString *init = m.tmpl[@"initialization"], *media = m.tmpl[@"media"];
	if (!init || !media || !m.durations.count || ![NSURL URLWithString:init]) return nil;
	[parts addObject:[NSURL URLWithString:init]];
	double scale = m.tmpl[@"timescale"].doubleValue ?: 1;
	NSInteger n = m.tmpl[@"startNumber"] ? m.tmpl[@"startNumber"].integerValue : 1;
	double longest = [[m.durations valueForKeyPath:@"@max.doubleValue"] doubleValue] / scale;
	NSMutableString *s = [NSMutableString stringWithFormat:@"#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:%d\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-MEDIA-SEQUENCE:0\n"
	                                                       @"#EXT-X-INDEPENDENT-SEGMENTS\n#EXT-X-MAP:URI=\"%@\"\n",
	                                                       (int)ceil(longest), init];
	for (NSNumber *d in m.durations) {
		NSString *segment = [media stringByReplacingOccurrencesOfString:@"$Number$" withString:@(n++).stringValue];
		if (![NSURL URLWithString:segment]) return nil;
		[parts addObject:[NSURL URLWithString:segment]];
		[s appendFormat:@"#EXTINF:%.6f,\n%@\n", d.doubleValue / scale, segment];
	}
	[s appendString:@"#EXT-X-ENDLIST\n"];
	return s;
}

static NSDictionary *OFGain(id gain, id peak) {
	return OFAs(gain, NSNumber.class) && OFAs(peak, NSNumber.class) ? @{ @"replayGain": gain, @"peakAmplitude": peak } : nil;
}

static NSData *OFManifest(NSString *track, NSData *data) {
	NSDictionary *info = OFAs(data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil, NSDictionary.class);
	NSString *b64 = OFAs(info[@"manifest"], NSString.class), *type = OFAs(info[@"manifestMimeType"], NSString.class), *uri;
	NSData *raw = b64 ? [[NSData alloc] initWithBase64EncodedString:b64 options:0] : nil;
	if ([type isEqualToString:@"application/vnd.tidal.bts"] || [type isEqualToString:@"application/vnd.tidal.emu"]) {
		NSDictionary *m = OFAs(raw ? [NSJSONSerialization JSONObjectWithData:raw options:0 error:nil] : nil, NSDictionary.class);
		NSString *enc = OFAs(m[@"encryptionType"], NSString.class);
		uri = enc && ![enc isEqualToString:@"NONE"] ? nil : OFAs([OFAs(m[@"urls"], NSArray.class) firstObject], NSString.class);
		NSURL *file = uri ? [NSURL URLWithString:uri] : nil;
		if (file && [type hasSuffix:@"bts"]) @synchronized (gDirect) { gDirect[uri] = @[ file ]; }
	} else if ([type isEqualToString:@"application/dash+xml"]) {
		NSMutableArray<NSURL *> *parts = [NSMutableArray array];
		NSString *m3u8 = raw ? OFHLS(raw, parts) : nil;
		if (m3u8) {
			uri = [@"data:application/vnd.apple.mpegurl;base64," stringByAppendingString:[[m3u8 dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0]];
			@synchronized (gDirect) { gDirect[uri] = parts; }
		}
	}
	if (!uri) {
		NSString *text = (raw ?: data) ? [[NSString alloc] initWithData:raw ?: data encoding:NSUTF8StringEncoding] : nil;
		OFLog(@"v1 %@ unusable: %@ %@ %@", track, info[@"audioQuality"], type, text.length > 800 ? [text substringToIndex:800] : text);
		return nil;
	}

	NSMutableDictionary *attrs = [NSMutableDictionary dictionaryWithObject:uri forKey:@"uri"];
	NSDictionary *formats = @{ @"HI_RES_LOSSLESS": @"FLAC_HIRES", @"LOSSLESS": @"FLAC", @"HIGH": @"AACLC", @"LOW": @"HEAACV1" };
	NSString *format = formats[OFAs(info[@"audioQuality"], NSString.class) ?: @""];
	if (format) attrs[@"formats"] = @[ format ];
	attrs[@"trackPresentation"] = OFAs(info[@"assetPresentation"], NSString.class);
	attrs[@"hash"] = OFAs(info[@"manifestHash"], NSString.class);
	attrs[@"trackAudioNormalizationData"] = OFGain(info[@"trackReplayGain"], info[@"trackPeakAmplitude"]);
	attrs[@"albumAudioNormalizationData"] = OFGain(info[@"albumReplayGain"], info[@"albumPeakAmplitude"]);
	OFLog(@"v1 %@: %@ %@", track, info[@"audioQuality"], type);
	return [NSJSONSerialization dataWithJSONObject:@{ @"data": @{ @"id": track, @"type": @"trackManifests", @"attributes": attrs },
	                                                  @"links": @{ @"self": [@"/trackManifests/" stringByAppendingString:track] } }
	                                       options:0
	                                         error:nil];
}

#pragma mark - Choice

static UIWindow *OFAlertWindow(void) {
	UIWindowScene *scene;
	for (UIScene *s in UIApplication.sharedApplication.connectedScenes)
		if (s.activationState == UISceneActivationStateForegroundActive && [s isKindOfClass:UIWindowScene.class]) scene = (UIWindowScene *)s;
	if (!scene) return nil;
	UIWindow *w = [[UIWindow alloc] initWithWindowScene:scene];
	w.windowLevel = UIWindowLevelAlert;
	w.rootViewController = [UIViewController new];
	w.hidden = NO;
	return w;
}

static void OFNoCoreNotice(void) {
	NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
	if ([d boolForKey:@"tt.offline.noCoreShown"]) return;
	dispatch_async(dispatch_get_main_queue(), ^{
		UIWindow *w = OFAlertWindow();
		if (!w) return;
		[d setBool:YES forKey:@"tt.offline.noCoreShown"];
		UIAlertController *ac = [UIAlertController alertControllerWithTitle:OFL(@"v1 downloads need TidalCore")
		                                                            message:OFL(@"TidalCore holds the secondary login. Without it, downloads use TIDAL's own way (v2).")
		                                                     preferredStyle:UIAlertControllerStyleAlert];
		[ac addAction:[UIAlertAction actionWithTitle:OFL(@"OK") style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) { w.hidden = YES; }]];
		[w.rootViewController presentViewController:ac animated:YES completion:nil];
	});
}

static void OFAsk(void (^go)(BOOL v1)) {
	dispatch_async(dispatch_get_main_queue(), ^{
		UIWindow *w = OFAlertWindow();
		if (!w) return go([NSUserDefaults.standardUserDefaults boolForKey:kV1]);
		UIAlertController *ac = [UIAlertController alertControllerWithTitle:OFL(@"Download from")
		                                                            message:OFL(@"v1 gets the file itself, without DRM (needs the secondary login). v2 is TIDAL's own download.")
		                                                     preferredStyle:UIAlertControllerStyleAlert];
		for (NSNumber *v1 in @[ @YES, @NO ])
			[ac addAction:[UIAlertAction actionWithTitle:v1.boolValue ? @"v1 (playbackinfo)" : @"v2 (trackManifests)"
			                                       style:UIAlertActionStyleDefault
			                                     handler:^(UIAlertAction *a) {
				                                     w.hidden = YES;
				                                     [NSUserDefaults.standardUserDefaults setBool:v1.boolValue forKey:kV1];
				                                     go(v1.boolValue);
			                                     }]];
		[w.rootViewController presentViewController:ac animated:YES completion:nil];
	});
}

#pragma mark - v1 login

static void OFToken(void (^done)(NSString *token)) {
	void (*token)(void (^)(NSString *)) = dlsym(RTLD_DEFAULT, "TTV1Token");
	token ? token(done) : done(nil);
}

static void OFDrop(NSString *key) {
	NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
	NSString *full = [kModePrefix stringByAppendingString:key], *install = [d stringForKey:kInstall], *auth;
	@synchronized (kInstall) { auth = gAuth; }
	NSRange colon = [key rangeOfString:@":"];
	if (!install.length || !auth || colon.location == NSNotFound) return OFLog(@"remove %@: no installation or login seen yet", key);
	id mode = [d objectForKey:full];
	NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"https://openapi.tidal.com/v2/installations/%@/relationships/offlineInventory", install]]];
	r.HTTPMethod = @"DELETE";
	[r setValue:auth forHTTPHeaderField:@"Authorization"];
	[r setValue:@"application/vnd.api+json" forHTTPHeaderField:@"Content-Type"];
	r.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{ @"data": @[ @{ @"id": [key substringFromIndex:NSMaxRange(colon)], @"type": [key substringToIndex:colon.location] } ] } options:0 error:nil];
	[d removeObjectForKey:full];
	[[OFSession() dataTaskWithRequest:r completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
		NSInteger st = ((NSHTTPURLResponse *)OFAs(resp, NSHTTPURLResponse.class)).statusCode;
		OFLog(@"remove %@ from settings: %ld %@", key, (long)st, err ?: @"");
		if (st / 100 != 2 && mode && ![d objectForKey:full]) [d setObject:mode forKey:full];
	}] resume];
}

@interface OFSettings : NSObject
@end
@implementation OFSettings
+ (NSArray *)ttSections {
	NSString *(*v1User)(void) = dlsym(RTLD_DEFAULT, "TTV1User");
	void (*v1Login)(void) = dlsym(RTLD_DEFAULT, "TTV1Login");
	NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
	NSDictionary *names = [d dictionaryForKey:kNames];
	NSDictionary *kinds = @{ @"playlists": OFL(@"Playlist"), @"albums": OFL(@"Album"), @"tracks": OFL(@"Track"),
		                     @"userCollectionTracks": OFL(@"My Collection") };
	NSMutableArray *items = [NSMutableArray array];
	sqlite3 *store = OFOpenStore(SQLITE_OPEN_READONLY);
	for (NSString *full in d.dictionaryRepresentation.allKeys) {
		if (![full hasPrefix:kModePrefix]) continue;
		NSString *key = [full substringFromIndex:kModePrefix.length], *kind = kinds[[key componentsSeparatedByString:@":"].firstObject];
		UIImage *art;
		if (!OFStored(store, key, &art)) continue;
		NSMutableDictionary *item = [@{ @"type": @"choice", @"key": full, @"default": @NO, @"title": names[key] ?: kind ?: key, @"detail": kind ?: key,
			                @"image": art ?: [UIImage systemImageNamed:@"music.note.list"], @"options": @[ @[ @YES, @"v1", OFL(@"Needs the secondary login") ], @[ @NO, @"v2" ] ] } mutableCopy];
		if (![key hasPrefix:@"userCollectionTracks:"]) item[@"remove"] = @[ OFL(@"Remove Download"), ^{ OFDrop(key); } ];
		[items addObject:item];
	}
	sqlite3_close(store);
	[items sortUsingDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"title" ascending:YES selector:@selector(localizedStandardCompare:)] ]];
	NSDictionary *sources = @{ @"header": OFL(@"Download source"), @"items": items,
		                       @"footer": OFL(@"Each download asks once; songs added to it later use the same choice. Applies to songs downloaded from now on.") };
	NSDictionary *login = @{
		@"header": OFL(@"Secondary login"),
		@"items": @[
			@{ @"type": @"action", @"title": OFL(@"Log In"), @"set": ^{ v1Login(); }, @"visible": ^BOOL { return v1Login && v1User && !v1User(); } },
			@{ @"type": @"action", @"title": OFL(@"Logged In"), @"enabled": ^BOOL { return NO; }, @"visible": ^BOOL { return v1User && v1User(); },
			   @"value": ^NSString * { return v1User(); } },
		],
		@"footer": OFL(@"v1 asks playbackinfo with this login instead of TIDAL's. TIDAL's iOS login only gets FairPlay-encrypted streams; this one gets the file itself, up to Hi-Res. Without it, v1 falls back to v2. Log out in Perigee's Settings > Advanced."),
	};
	return items.count ? @[ sources, login ] : @[ login ];
}
@end

#pragma mark - Interception

@interface OFProtocol : NSURLProtocol
@property (atomic) BOOL stopped;
@end

@implementation OFProtocol {
	NSURLSessionDataTask *_task;
	id _runLoop;
	NSArray *_modes;
	NSString *_key;
}

+ (BOOL)canInitWithRequest:(NSURLRequest *)r {
	NSString *auth = [r.URL.host isEqualToString:@"openapi.tidal.com"] ? [r valueForHTTPHeaderField:@"Authorization"] : nil;
	if (auth) @synchronized (kInstall) { gAuth = auth; }
	if (OFTasksRequest(r))
		for (NSURLQueryItem *q in [NSURLComponents componentsWithURL:r.URL resolvingAgainstBaseURL:NO].queryItems)
			if ([q.name isEqualToString:@"filter[installation.id]"] && q.value.length && ![q.value isEqual:[NSUserDefaults.standardUserDefaults stringForKey:kInstall]])
				[NSUserDefaults.standardUserDefaults setObject:q.value forKey:kInstall];
	if ([NSURLProtocol propertyForKey:kHandled inRequest:r]) return NO;
	NSString *track = OFManifestTrack(r);
	return OFInventory(r) || OFTasksRequest(r) || (track && OFUseV1(track));
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)r { return r; }

- (void)onClient:(dispatch_block_t)block {
	CFRunLoopPerformBlock((__bridge CFRunLoopRef)_runLoop, (__bridge CFTypeRef)_modes, block);
	CFRunLoopWakeUp((__bridge CFRunLoopRef)_runLoop);
}

- (void)startLoading {
	_runLoop = (__bridge id)CFRunLoopGetCurrent();
	NSString *mode = CFBridgingRelease(CFRunLoopCopyCurrentMode(CFRunLoopGetCurrent()));
	_modes = mode ? @[ mode, NSRunLoopCommonModes ] : @[ NSRunLoopCommonModes ];

	NSMutableURLRequest *req = [self.request mutableCopy];
	[NSURLProtocol setProperty:@YES forKey:kHandled inRequest:req];
	NSString *track = OFManifestTrack(req);
	if (track) return [self v1:track original:req];
	if (OFTasksRequest(req)) return [self send:req];
	req.HTTPBody = OFBody(self.request);
	NSString *key = _key = OFInventoryKey(req.HTTPBody);
	if (!OFHasCore() && !OFRemove(req)) OFNoCoreNotice();
	if (OFRemove(req) || OFMode(key) || !OFHasCore()) return [self send:req];
	OFAsk(^(BOOL v1) {
		OFSetMode(key, v1);
		[self send:req];
	});
}

- (void)send:(NSURLRequest *)req {
	if (self.stopped) return;
	_task = [OFSession() dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) { [self reply:d response:r error:e]; }];
	[_task resume];
}

- (void)v1:(NSString *)track original:(NSURLRequest *)orig {
	OFToken(^(NSString *token) {
		if (self.stopped) return;
		OFLog(@"v1 %@ with %@ login", track, token ? @"own" : @"TIDAL's");
		NSString *url = [NSString stringWithFormat:@"https://api.tidal.com/v1/tracks/%@/playbackinfo?audioquality=%@&playbackmode=STREAM&assetpresentation=FULL", track,
		                                           OFQuality(orig.URL)];
		NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
		[req setValue:token ? [@"Bearer " stringByAppendingString:token] : [orig valueForHTTPHeaderField:@"Authorization"] forHTTPHeaderField:@"Authorization"];
		self->_task = [OFSession() dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
			NSInteger status = OFAs(r, NSHTTPURLResponse.class) ? ((NSHTTPURLResponse *)r).statusCode : 0;
			NSData *body = status == 200 ? OFManifest(track, d) : nil;
			if (!body) {
				OFLog(@"v1 failed for %@ (%ld %@), using v2", track, (long)status, e.localizedDescription ?: @"");
				return [self send:orig];
			}
			[self reply:body response:[[NSHTTPURLResponse alloc] initWithURL:orig.URL statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:@{ @"Content-Type": @"application/vnd.api+json" }] error:nil];
		}];
		[self->_task resume];
	});
}

- (void)reply:(NSData *)body response:(NSURLResponse *)response error:(NSError *)error {
	NSHTTPURLResponse *http = OFAs(response, NSHTTPURLResponse.class);
	if (http.statusCode == 200 && OFTasksRequest(self.request)) OFLearnTasks(body);
	if (OFRemove(self.request)) {
		OFLog(@"remove %@: %ld", _key, (long)http.statusCode);
		if (http.statusCode / 100 == 2) {
			NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
			NSMutableDictionary *names = [[d dictionaryForKey:kNames] mutableCopy];
			if (_key) [names removeObjectForKey:_key];
			if (names) [d setObject:names forKey:kNames];
			if (_key) [d removeObjectForKey:[kModePrefix stringByAppendingString:_key]];
			OFCleanupSoon();
		}
	}
	if (http) {
		NSMutableDictionary *headers = [NSMutableDictionary dictionary];
		[http.allHeaderFields enumerateKeysAndObjectsUsingBlock:^(NSString *k, id v, BOOL *stop) {
			if ([k caseInsensitiveCompare:@"Content-Encoding"] && [k caseInsensitiveCompare:@"Content-Length"]) headers[k] = v;
		}];
		headers[@"Content-Length"] = @(body.length).stringValue;
		response = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:http.statusCode HTTPVersion:@"HTTP/1.1" headerFields:headers];
	}
	[self onClient:^{
		if (self.stopped) return;
		if (error || !response) return [self.client URLProtocol:self didFailWithError:error ?: [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorBadServerResponse userInfo:nil]];
		[self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
		if (body.length) [self.client URLProtocol:self didLoadData:body];
		[self.client URLProtocolDidFinishLoading:self];
	}];
}

- (void)stopLoading {
	self.stopped = YES;
	[_task cancel];
}
@end

static NSArray *(*orig_protocolClasses)(NSURLSessionConfiguration *, SEL);
static NSArray *hook_protocolClasses(NSURLSessionConfiguration *self, SEL _cmd) {
	NSArray *a = orig_protocolClasses(self, _cmd) ?: @[];
	return [a containsObject:OFProtocol.class] ? a : [@[ OFProtocol.class ] arrayByAddingObjectsFromArray:a];
}

#pragma mark - v1 file download

static NSURL *OFDestination(NSString *ext) {
	NSURL *dir = [[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject
	    URLByAppendingPathComponent:@"TidalOffline"
	                    isDirectory:YES];
	[NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
	return [dir URLByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:ext.length ? ext : @"flac"]];
}

static void OFReport(id<AVAssetDownloadDelegate> d, NSURLSession *s, AVAssetDownloadTask *t, double p) {
	if (![d respondsToSelector:@selector(URLSession:assetDownloadTask:didLoadTimeRange:totalTimeRangesLoaded:timeRangeExpectedToLoad:)]) return;
	CMTimeRange loaded = CMTimeRangeMake(kCMTimeZero, CMTimeMakeWithSeconds(p, 1000));
	[d URLSession:s assetDownloadTask:t didLoadTimeRange:loaded totalTimeRangesLoaded:@[ [NSValue valueWithCMTimeRange:loaded] ]
	    timeRangeExpectedToLoad:CMTimeRangeMake(kCMTimeZero, CMTimeMakeWithSeconds(1, 1000))];
}

static void OFFetchParts(NSArray<NSURL *> *parts, NSUInteger i, NSFileHandle *out, void (^progress)(double), void (^done)(NSError *)) {
	if (i == parts.count) return done(nil);
	[[OFSession() dataTaskWithURL:parts[i] completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
		NSError *err = e ?: ((NSHTTPURLResponse *)r).statusCode == 200 ? nil : [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorBadServerResponse userInfo:nil];
		if (err) return done(err);
		[out writeData:data];
		progress((double)(i + 1) / parts.count);
		OFFetchParts(parts, i + 1, out, progress, done);
	}] resume];
}

static void OFDownload(AVAssetDownloadTask *t) {
	NSArray *job = objc_getAssociatedObject(t, &kJob);
	if (!job) return;
	objc_setAssociatedObject(t, &kJob, nil, OBJC_ASSOCIATION_RETAIN);
	NSURLSession *s = job[0];
	NSArray<NSURL *> *parts = job[1];
	id<AVAssetDownloadDelegate> d = (id<AVAssetDownloadDelegate>)s.delegate;
	NSOperationQueue *q = s.delegateQueue;
	NSURL *dest = OFDestination(parts.count > 1 ? @"m4a" : parts[0].pathExtension);
	@synchronized (gWriting) { [gWriting addObject:dest.lastPathComponent]; }
	void (^finish)(NSError *) = ^(NSError *err) {
		if (err) [NSFileManager.defaultManager removeItemAtURL:dest error:nil];
		OFLog(@"direct download %@ (%lu parts): %@", t.taskDescription, (unsigned long)parts.count, err ?: dest.lastPathComponent);
		if (!err) OFCleanupSoon();
		[q addOperationWithBlock:^{
			if (!err && [d respondsToSelector:@selector(URLSession:assetDownloadTask:didFinishDownloadingToURL:)]) [d URLSession:s assetDownloadTask:t didFinishDownloadingToURL:dest];
			if ([d respondsToSelector:@selector(URLSession:task:didCompleteWithError:)]) [d URLSession:s task:t didCompleteWithError:err];
			t.taskDescription = nil;
			[t cancel];
			@synchronized (gWriting) { [gWriting removeObject:dest.lastPathComponent]; }
		}];
	};
	void (^progress)(double) = ^(double p) {
		objc_setAssociatedObject(t, &kProgress, @(p), OBJC_ASSOCIATION_RETAIN);
		[q addOperationWithBlock:^{ OFReport(d, s, t, p); }];
	};
	if (parts.count > 1) {
		[NSFileManager.defaultManager createFileAtPath:dest.path contents:nil attributes:nil];
		NSFileHandle *out = [NSFileHandle fileHandleForWritingToURL:dest error:nil];
		return OFFetchParts(parts, 0, out, progress, ^(NSError *err) {
			[out closeFile];
			finish(err);
		});
	}
	dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
	NSURLSessionDownloadTask *dl = [OFSession() downloadTaskWithURL:parts[0] completionHandler:^(NSURL *tmp, NSURLResponse *r, NSError *e) {
		dispatch_source_cancel(timer);
		NSError *err = e;
		if (!err && ((NSHTTPURLResponse *)r).statusCode != 200) err = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorBadServerResponse userInfo:nil];
		if (!err) [NSFileManager.defaultManager moveItemAtURL:tmp toURL:dest error:&err];
		finish(err);
	}];
	__weak NSURLSessionDownloadTask *weak = dl;
	dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 2, NSEC_PER_SEC / 10);
	dispatch_source_set_event_handler(timer, ^{
		int64_t total = weak.countOfBytesExpectedToReceive;
		if (total > 0) progress((double)weak.countOfBytesReceived / total);
	});
	dispatch_resume(timer);
	[dl resume];
}

static void OFTrap(AVAssetDownloadTask *t, NSURLSession *s, NSArray<NSURL *> *parts) {
	objc_setAssociatedObject(t, &kJob, @[ s, parts ], OBJC_ASSOCIATION_RETAIN);
	Class base = object_getClass(t);
	NSString *name = [@"OF_" stringByAppendingString:NSStringFromClass(base)];
	Class sub = NSClassFromString(name);
	if (!sub) {
		sub = objc_allocateClassPair(base, name.UTF8String, 0);
		class_addMethod(sub, @selector(resume), imp_implementationWithBlock(^(AVAssetDownloadTask *me) { OFDownload(me); }), "v@:");
		objc_registerClassPair(sub);
	}
	object_setClass(t, sub);
}

#pragma mark - background

static NSMutableSet<AVAssetDownloadTask *> *gActive;
static NSUInteger gDone, gIdle;
static NSString *gBGId, *gSong;
static id gBG;
static BOOL gNoBG;
static dispatch_source_t gTick;

static void OFBGEnd(BOOL ok) {
	if (gBG) [gBG setTaskCompletedWithSuccess:ok];
	else if (gBGId) [BGTaskScheduler.sharedScheduler cancelTaskRequestWithIdentifier:gBGId];
	gBG = nil;
	gBGId = nil;
}

static void OFTick(void) {
	double part = 0;
	for (AVAssetDownloadTask *t in gActive.allObjects) {
		if (t.state >= NSURLSessionTaskStateCanceling) {
			[gActive removeObject:t];
			gDone++;
			continue;
		}
		NSNumber *p = objc_getAssociatedObject(t, &kProgress);
		part += p ? p.doubleValue : t.countOfBytesExpectedToReceive > 0 ? (double)t.countOfBytesReceived / t.countOfBytesExpectedToReceive : 0;
	}
	if (gActive.count) gIdle = 0;
	else if (++gIdle >= 30) {
		OFLog(@"downloads idle, %lu done", (unsigned long)gDone);
		OFBGEnd(YES);
		gDone = 0;
		dispatch_source_cancel(gTick);
		gTick = nil;
		return;
	}
	NSProgress *pr = ((id<NSProgressReporting>)gBG).progress;
	pr.totalUnitCount = (int64_t)(gDone + gActive.count) * 100 + 1;
	pr.completedUnitCount = (int64_t)gDone * 100 + (int64_t)(part * 100);
}

static void OFKeepAlive(AVAssetDownloadTask *t, NSString *song) {
	dispatch_async(dispatch_get_main_queue(), ^{
		[gActive addObject:t];
		gSong = song ?: @"";
		if (!gTick) {
			gTick = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
			dispatch_source_set_timer(gTick, DISPATCH_TIME_NOW, NSEC_PER_SEC, NSEC_PER_SEC / 4);
			dispatch_source_set_event_handler(gTick, ^{ OFTick(); });
			dispatch_resume(gTick);
		}
		if (gBG) return [gBG updateTitle:OFL(@"Downloading") subtitle:gSong];
		if (gBGId || gNoBG || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
		if (@available(iOS 26.0, *)) {
			NSString *ident = [NSString stringWithFormat:@"%@.perigee.download.%@", NSBundle.mainBundle.bundleIdentifier, NSUUID.UUID.UUIDString];
			gNoBG = ![BGTaskScheduler.sharedScheduler registerForTaskWithIdentifier:ident usingQueue:dispatch_get_main_queue() launchHandler:^(BGTask *task) {
				if (![ident isEqual:gBGId]) return [task setTaskCompletedWithSuccess:YES];
				OFLog(@"background downloads running");
				gBG = task;
				task.expirationHandler = ^{
					dispatch_async(dispatch_get_main_queue(), ^{
						OFLog(@"background downloads expired");
						if (gBG == task) OFBGEnd(NO);
					});
				};
				[gBG updateTitle:OFL(@"Downloading") subtitle:gSong];
			}];
			if (gNoBG) return OFLog(@"background downloads not permitted: %@", ident);
			BGContinuedProcessingTaskRequest *r = [[BGContinuedProcessingTaskRequest alloc] initWithIdentifier:ident title:OFL(@"Downloading") subtitle:gSong];
			NSError *e;
			if ([BGTaskScheduler.sharedScheduler submitTaskRequest:r error:&e]) gBGId = ident;
			OFLog(@"background downloads %@: %@", ident, e ?: @"submitted");
		}
	});
}

typedef AVAssetDownloadTask *(*OFMakeTaskIMP)(id, SEL, AVURLAsset *, NSString *, NSData *, NSDictionary *);
static OFMakeTaskIMP orig_makeTask, orig_baseMakeTask;

static AVAssetDownloadTask *OFMakeTask(OFMakeTaskIMP orig, NSURLSession *self, SEL _cmd, AVURLAsset *asset, NSString *title, NSData *art, NSDictionary *options) {
	AVAssetDownloadTask *t = orig(self, _cmd, asset, title, art, options);
	NSString *url = asset.URL.absoluteString;
	NSArray<NSURL *> *parts;
	@synchronized (gDirect) {
		parts = url ? gDirect[url] : nil;
		if (parts) [gDirect removeObjectForKey:url];
	}
	if (t && parts) OFTrap(t, self, parts);
	if (t) OFKeepAlive(t, title);
	return t;
}
static AVAssetDownloadTask *hook_makeTask(id self, SEL _cmd, AVURLAsset *asset, NSString *title, NSData *art, NSDictionary *options) {
	return OFMakeTask(orig_makeTask, self, _cmd, asset, title, art, options);
}
static AVAssetDownloadTask *hook_baseMakeTask(id self, SEL _cmd, AVURLAsset *asset, NSString *title, NSData *art, NSDictionary *options) {
	return OFMakeTask(orig_baseMakeTask, self, _cmd, asset, title, art, options);
}

__attribute__((constructor)) static void OFInit(void) {
	if (NSClassFromString(@"TTCore") && ![NSUserDefaults.standardUserDefaults boolForKey:@"tt.TidalOffline.enabled"]) { OFLog(@"turned off in TidalCore's settings"); return; }
	gDirect = [NSMutableDictionary dictionary];
	gTrackCollection = [NSMutableDictionary dictionary];
	gWriting = [NSMutableSet set];
	gActive = [NSMutableSet set];
	[NSUserDefaults.standardUserDefaults removeObjectForKey:@"tt.offline.files"];
	OFCleanupSoon();
	[NSURLProtocol registerClass:OFProtocol.class];
	Class cfg = object_getClass(NSURLSessionConfiguration.defaultSessionConfiguration);
	Method m = class_getInstanceMethod(cfg, @selector(protocolClasses));
	if (!m) { OFLog(@"no protocolClasses on %s", class_getName(cfg)); return; }
	if (class_addMethod(cfg, @selector(protocolClasses), (IMP)hook_protocolClasses, method_getTypeEncoding(m))) orig_protocolClasses = (void *)method_getImplementation(m);
	else orig_protocolClasses = (void *)method_setImplementation(m, (IMP)hook_protocolClasses);
	SEL sel = @selector(assetDownloadTaskWithURLAsset:assetTitle:assetArtworkData:options:);
	Method mk = class_getInstanceMethod(AVAssetDownloadURLSession.class, sel), base = class_getInstanceMethod(NSURLSession.class, sel);
	if (base) orig_baseMakeTask = (OFMakeTaskIMP)method_setImplementation(base, (IMP)hook_baseMakeTask);
	if (mk && mk != base) orig_makeTask = (OFMakeTaskIMP)method_setImplementation(mk, (IMP)hook_makeTask);
	OFLog(@"loaded");
}
