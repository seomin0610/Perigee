#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <malloc/malloc.h>
#import <os/log.h>
#import "../Core/TTAudio.h"

#ifdef __ENVIRONMENT_WATCH_OS_VERSION_MIN_REQUIRED__
#define MC_WATCH 1
#else
#define MC_WATCH 0
#endif

static NSString *const kHandled = @"MCHandled";
static NSString *const kServer = @"https://tracks.monochrome.st";
static NSMutableDictionary<NSString *, NSArray *> *gFound;
static NSMutableDictionary<NSString *, NSDictionary *> *gMeta, *gBlocked, *gDocs;

static void MCLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void MCLog(NSString *fmt, ...) {
	va_list args;
	va_start(args, fmt);
	NSString *line = [[NSString alloc] initWithFormat:fmt arguments:args];
	va_end(args);
	os_log(OS_LOG_DEFAULT, "[TidalMonochrome] %{public}@", line);
}

static id MCAs(id v, Class c) { return [v isKindOfClass:c] ? v : nil; }

static id MCAt(id v, NSString *path) {
	for (NSString *k in [path componentsSeparatedByString:@"."]) v = MCAs(v, NSDictionary.class)[k];
	return v;
}

static id MCJSON(NSData *d, NSJSONReadingOptions o) { return d ? [NSJSONSerialization JSONObjectWithData:d options:o error:nil] : nil; }

static NSURLSession *MCSession(void) {
	static NSURLSession *s;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
		c.timeoutIntervalForRequest = 10;
		s = [NSURLSession sessionWithConfiguration:c];
	});
	return s;
}

static void MCFetch(NSURLRequest *r, void (^done)(NSData *d, NSHTTPURLResponse *r)) {
	[[MCSession() dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) { done(d, MCAs(resp, NSHTTPURLResponse.class)); }] resume];
}

#pragma mark - Unlock

static double MCSeconds(NSString *iso) {
	double total = 0;
	NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"([0-9.]+)([HMS])" options:0 error:nil];
	for (NSTextCheckingResult *m in [re matchesInString:iso ?: @"" options:0 range:NSMakeRange(0, iso.length)]) {
		NSString *unit = [iso substringWithRange:[m rangeAtIndex:2]];
		total += [iso substringWithRange:[m rangeAtIndex:1]].doubleValue * ([unit isEqualToString:@"H"] ? 3600 : [unit isEqualToString:@"M"] ? 60 : 1);
	}
	return total;
}

static NSUInteger MCFlip(id node, NSMutableArray *tracks, NSMutableSet *blocked) {
	NSUInteger n = 0;
	if (MCAs(node, NSArray.class))
		for (id x in node) n += MCFlip(x, tracks, blocked);
	NSMutableDictionary *d = MCAs(node, NSMutableDictionary.class);
	if (!d) return n;
	BOOL track = [d[@"type"] isEqual:@"tracks"] || (d[@"isrc"] && d[@"title"]);
	if (track) [tracks addObject:d];
	for (NSString *k in @[ @"allowStreaming", @"streamReady" ])
		if (d[k] == (id)kCFBooleanFalse) d[k] = @YES, n++;
	NSString *type = MCAs(d[@"type"], NSString.class);
	NSString *list = [type isEqualToString:@"tracks"] ? @"availability" : [type isEqualToString:@"usageRules"] ? @"subscription" : nil;
	NSMutableArray *rules = list ? MCAs(MCAt(d, [@"attributes." stringByAppendingString:list]), NSMutableArray.class) : nil;
	if (rules && ![rules containsObject:@"STREAM"]) [rules addObject:@"STREAM"], n++;
	if (track && n) [blocked addObject:[NSValue valueWithNonretainedObject:d]];
	for (id v in d.allValues) n += MCFlip(v, tracks, blocked);
	return n;
}

// a blocked track is a 404 everywhere else in TIDAL's API, so this is the only time we see what it is
static void MCRemember(NSArray<NSDictionary *> *tracks, NSSet *blocked, id doc) {
	NSMutableDictionary *names = [NSMutableDictionary dictionary], *people = [NSMutableDictionary dictionary];
	for (id i in MCAs(MCAt(doc, @"included"), NSArray.class))
		if ([MCAt(i, @"type") isEqual:@"artists"] && MCAs(MCAt(i, @"attributes.name"), NSString.class)) names[MCAt(i, @"id")] = MCAt(i, @"attributes.name"), people[MCAt(i, @"id")] = i;
	for (NSDictionary *t in tracks) {
		NSDictionary *a = MCAs(t[@"attributes"], NSDictionary.class) ?: t;
		NSString *id_ = MCAs(t[@"id"], NSString.class) ?: [MCAs(t[@"id"], NSNumber.class) stringValue];
		NSString *title = MCAs(a[@"title"], NSString.class), *version = MCAs(a[@"version"], NSString.class);
		if (!id_.length || !title) continue;
		NSMutableArray *artists = [NSMutableArray array];
		for (id l in MCAs(MCAt(t, @"relationships.artists.data"), NSArray.class))
			if (names[MCAt(l, @"id")]) [artists addObject:names[MCAt(l, @"id")]];
		for (id l in MCAs(t[@"artists"], NSArray.class))
			if (MCAs(MCAt(l, @"name"), NSString.class)) [artists addObject:MCAt(l, @"name")];
		id dur = a[@"duration"];
		NSDictionary *want = @{ @"title": version.length ? [NSString stringWithFormat:@"%@ (%@)", title, version] : title, @"name": title, @"artists": artists,
			                    @"isrc": MCAs(a[@"isrc"], NSString.class) ?: @"", @"duration": MCAs(dur, NSString.class) ? @(MCSeconds(dur)) : MCAs(dur, NSNumber.class) ?: @0 };
		BOOL isBlocked = [blocked containsObject:[NSValue valueWithNonretainedObject:t]];
		NSMutableArray *refs = [NSMutableArray array];
		for (id l in MCAs(MCAt(t, @"relationships.artists.data"), NSArray.class))
			if (people[MCAt(l, @"id")]) [refs addObject:people[MCAt(l, @"id")]];
		@synchronized (gMeta) {
			gMeta[id_] = want;
			if (isBlocked) gBlocked[id_] = want;
			if (t[@"attributes"]) gDocs[id_] = @{ @"data": [t copy], @"included": refs, @"links": @{ @"self": [@"/tracks/" stringByAppendingString:id_] } };
		}
	}
}

// a blocked track is a 404 at /tracks/{id}, which is where lyrics and Now Playing look it up; TIDAL drops a document without links.self
static NSData *MCTrackDoc(NSURL *url) {
	NSArray<NSString *> *p = url.pathComponents;
	if (![url.host hasPrefix:@"openapi."] || p.count < 2 || ![p[p.count - 2] isEqualToString:@"tracks"]) return nil;
	NSDictionary *doc;
	@synchronized (gMeta) {
		doc = gDocs[p.lastObject];
	}
	if (!doc) MCLog(@"%@: not seen in any list", url.path);
	return doc ? [NSJSONSerialization dataWithJSONObject:doc options:0 error:nil] : nil;
}

static BOOL MCMaybe(NSData *d) {
	for (NSString *m in @[ @"\"allowStreaming\":false", @"\"streamReady\":false", @"\"availability\":", @"\"usageRules\"" ])
		if ([d rangeOfData:[m dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0, d.length)].location != NSNotFound) return YES;
	return NO;
}

static BOOL MCApi(NSURLRequest *r) {
	NSString *host = r.URL.host, *path = r.URL.path;
	return [r.HTTPMethod isEqualToString:@"GET"] && [host hasSuffix:@"tidal.com"] && [host containsString:@"api"] && ![path containsString:@"/trackManifests/"] &&
	       (MC_WATCH || ![path containsString:@"/playbackinfo"]);
}

static NSString *MCPlayback(NSURL *u) {
	NSArray<NSString *> *p = u.pathComponents;
	NSUInteger i = [p indexOfObject:@"tracks"];
	NSString *track = i != NSNotFound && i + 2 < p.count && [p[i + 2] hasPrefix:@"playbackinfo"] ? p[i + 1] : nil;
	return track.longLongValue > 0 ? track : nil;
}

static NSData *MCPlaybackInfo(NSString *track, NSURL *url, NSDictionary *info) {
	BOOL flac = [info[@"ext"] isEqual:@"flac"];
	NSData *bts = [NSJSONSerialization dataWithJSONObject:@{ @"mimeType": flac ? @"audio/flac" : @"audio/mp4", @"codecs": flac ? @"flac" : @"mp4a.40.2", @"encryptionType": @"NONE",
		                                                     @"urls": @[ url.absoluteString ] }
	                                              options:0
	                                                error:nil];
	return [NSJSONSerialization dataWithJSONObject:@{ @"trackId": @(track.longLongValue), @"assetPresentation": @"FULL", @"audioMode": @"STEREO", @"audioQuality": info[@"audioQuality"] ?: @"HIGH",
		                                              @"streamingSessionId": NSUUID.UUID.UUIDString.lowercaseString, @"manifestMimeType": @"application/vnd.tidal.bts",
		                                              @"manifest": [bts base64EncodedStringWithOptions:0] }
	                                       options:0
	                                         error:nil];
}

static void MCResolve(NSString *track, NSURLRequest *manifest, void (^done)(NSArray<NSURL *> *parts, NSDictionary *info));

@interface MCProtocol : NSURLProtocol
@property (atomic) BOOL stopped;
@end

@implementation MCProtocol {
	NSURLSessionDataTask *_task;
	id _runLoop;
	NSArray *_modes;
}

+ (BOOL)canInitWithRequest:(NSURLRequest *)r { return ![NSURLProtocol propertyForKey:kHandled inRequest:r] && MCApi(r); }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)r { return r; }

- (void)startLoading {
	_runLoop = (__bridge id)CFRunLoopGetCurrent();
	NSString *mode = CFBridgingRelease(CFRunLoopCopyCurrentMode(CFRunLoopGetCurrent()));
	_modes = mode ? @[ mode, NSRunLoopCommonModes ] : @[ NSRunLoopCommonModes ];

	NSMutableURLRequest *req = [self.request mutableCopy];
	[NSURLProtocol setProperty:@YES forKey:kHandled inRequest:req];
	// our session has no cache, so a 304 would reach the app with an empty body
	[req setValue:nil forHTTPHeaderField:@"If-None-Match"];
	[req setValue:nil forHTTPHeaderField:@"If-Modified-Since"];
	__weak MCProtocol *weakSelf = self;
	_task = [MCSession() dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *response, NSError *error) {
		MCProtocol *me = weakSelf;
		if (!me || me.stopped) return;
		NSHTTPURLResponse *http = MCAs(response, NSHTTPURLResponse.class);
		void (^answer)(NSInteger, NSData *, NSString *) = ^(NSInteger status, NSData *body, NSString *type) {
			NSURLResponse *out = response;
			if (http) {
				NSMutableDictionary *headers = [NSMutableDictionary dictionary];
				[http.allHeaderFields enumerateKeysAndObjectsUsingBlock:^(NSString *k, id v, BOOL *stop) {
					if ([k caseInsensitiveCompare:@"Content-Encoding"] && [k caseInsensitiveCompare:@"Content-Length"]) headers[k] = v;
				}];
				headers[@"Content-Length"] = @(body.length).stringValue;
				if (type) headers[@"Content-Type"] = type;
				out = [[NSHTTPURLResponse alloc] initWithURL:me.request.URL statusCode:status HTTPVersion:@"HTTP/1.1" headerFields:headers];
			}
			CFRunLoopPerformBlock((__bridge CFRunLoopRef)me->_runLoop, (__bridge CFTypeRef)me->_modes, ^{
				if (me.stopped) return;
				if (error || !out) return [me.client URLProtocol:me didFailWithError:error ?: [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorBadServerResponse userInfo:nil]];
				[me.client URLProtocol:me didReceiveResponse:out cacheStoragePolicy:NSURLCacheStorageNotAllowed];
				if (body.length) [me.client URLProtocol:me didLoadData:body];
				[me.client URLProtocolDidFinishLoading:me];
			});
			CFRunLoopWakeUp((__bridge CFRunLoopRef)me->_runLoop);
		};
		NSString *track = MC_WATCH && http.statusCode / 100 == 4 ? MCPlayback(req.URL) : nil;
		if (track) {
			NSInteger sub = [MCAs(MCAt(MCJSON(d, 0), @"subStatus"), NSNumber.class) integerValue];
			MCLog(@"%@: playbackinfo %ld subStatus %ld", track, (long)http.statusCode, (long)sub);
			if (http.statusCode == 401 && (sub == 6001 || sub == 6005 || sub == 11002 || sub == 11003)) track = nil;
		}
		if (track) return MCResolve(track, req, ^(NSArray<NSURL *> *parts, NSDictionary *info) {
			if (!parts) return answer(http.statusCode, d, nil);
			MCLog(@"%@: TIDAL won't stream it, playing %@", track, parts.firstObject.host);
			answer(200, MCPlaybackInfo(track, parts.firstObject, info), @"application/json");
		});
		NSData *body = d;
		if (http.statusCode == 200 && d && MCMaybe(d)) {
			id doc = MCJSON(d, NSJSONReadingMutableContainers);
			NSMutableArray *tracks = [NSMutableArray array];
			NSMutableSet *blocked = [NSMutableSet set];
			NSUInteger n = doc ? MCFlip(doc, tracks, blocked) : 0;
			if (n) {
				MCRemember(tracks, blocked, doc);
				body = [NSJSONSerialization dataWithJSONObject:doc options:0 error:nil] ?: d;
				MCLog(@"%@: %lu unlocked", req.URL.path, (unsigned long)n);
			}
		}
		NSInteger status = http.statusCode;
		NSData *stand = http && status != 200 ? MCTrackDoc(req.URL) : nil;
		if (stand) {
			MCLog(@"%@?%@: %ld, answered from the playlist", req.URL.path, req.URL.query, (long)status);
			body = stand, status = 200;
		}
		answer(status, body, stand ? @"application/vnd.api+json" : nil);
	}];
	[_task resume];
}

- (void)stopLoading {
	self.stopped = YES;
	[_task cancel];
}
@end

#pragma mark - Match

static NSArray<NSString *> *MCWords(NSString *s) {
	NSMutableArray *w = [NSMutableArray array];
	for (NSString *x in [s.lowercaseString componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet])
		if (x.length && ![x isEqualToString:@"the"] && ![x isEqualToString:@"and"]) [w addObject:x];
	return w;
}

static NSString *MCCore(NSString *title) {
	NSString *t = title.lowercaseString;
	for (NSString *p in @[ @"[(\\[](?:feat|ft|with|prod)\\.?\\s[^)\\]]*[)\\]]", @"[(\\[][^)\\]]*\\b(?:remaster(?:ed)?|explicit|clean)\\b[^)\\]]*[)\\]]", @"\\b(?:feat|ft)\\.?\\s.*$" ])
		t = [t stringByReplacingOccurrencesOfString:p withString:@" " options:NSRegularExpressionSearch range:NSMakeRange(0, t.length)];
	return [MCWords(t) componentsJoinedByString:@" "];
}

static double MCJaccard(NSString *x, NSString *y) {
	NSSet *a = [NSSet setWithArray:MCWords(MCCore(x))], *b = [NSSet setWithArray:MCWords(MCCore(y))];
	NSMutableSet *both = [a mutableCopy], *any = [a mutableCopy];
	[both intersectSet:b], [any unionSet:b];
	return any.count ? (double)both.count / any.count : 0;
}

static NSString *MCBare(NSString *t) {
	return [t stringByReplacingOccurrencesOfString:@"[(\\[][^)\\]]*[)\\]]" withString:@" " options:NSRegularExpressionSearch range:NSMakeRange(0, t.length)];
}

static double MCScore(NSDictionary *want, NSDictionary *have) {
	NSString *isrc = want[@"isrc"];
	if (isrc.length && [isrc caseInsensitiveCompare:have[@"isrc"] ?: @""] == NSOrderedSame) return 1;
	// a remix, live take or instrumental is another recording, whatever else matches
	for (NSString *v in @[ @"remix", @"live", @"acoustic", @"instrumental", @"inst", @"karaoke", @"sped up", @"slowed", @"nightcore", @"demo", @"cover", @"edit", @"mix", @"version", @"unplugged", @"orchestral", @"piano" ]) {
		NSString *p = [NSString stringWithFormat:@"\\b%@\\b", v];
		BOOL x = [[want[@"title"] lowercaseString] rangeOfString:p options:NSRegularExpressionSearch].location != NSNotFound;
		BOOL y = [[have[@"title"] lowercaseString] rangeOfString:p options:NSRegularExpressionSearch].location != NSNotFound;
		if (x != y) return 0;
	}
	// "Attraction(갖고놀래)": the other-language title in brackets mustn't halve the match
	double title = MAX(MCJaccard(want[@"title"], have[@"title"]), MCJaccard(MCBare(want[@"title"]), MCBare(have[@"title"])));
	if (title < 0.55 || ![want[@"artists"] count]) return 0;
	NSSet *theirs = [NSSet setWithArray:MCWords([have[@"artists"] componentsJoinedByString:@" "])];
	double artist = 0;
	for (NSString *name in want[@"artists"]) {
		NSArray *w = MCWords(name);
		NSUInteger hit = 0;
		for (NSString *x in w) hit += [theirs containsObject:x];
		if (w.count) artist = MAX(artist, (double)hit / w.count);
	}
	if (artist < 0.5) return 0;
	double diff = fabs([want[@"duration"] doubleValue] - [have[@"duration"] doubleValue]);
	double duration = [want[@"duration"] doubleValue] > 0 ? diff <= 2 ? 1 : diff >= 15 ? 0 : 1 - (diff - 2) / 13 : 0.6;
	return 0.5 * title + 0.3 * artist + 0.2 * duration;
}

static NSArray<NSDictionary *> *MCRank(NSDictionary *want, NSArray *tracks) {
	NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
	for (NSDictionary *t in tracks) {
		if (!MCAs(t, NSDictionary.class) || t[@"playable"] == (id)kCFBooleanFalse) continue;
		NSString *id_ = MCAs(t[@"trackId"], NSString.class) ?: MCAs(t[@"id"], NSString.class), *title = MCAs(t[@"title"], NSString.class);
		if (!id_ || !title) continue;
		double ms = [MCAs(t[@"duration"], NSNumber.class) doubleValue];
		NSMutableDictionary *have = [@{ @"id": id_, @"title": title, @"artists": MCAs(t[@"artistNames"], NSArray.class) ?: @[], @"isrc": MCAs(t[@"isrc"], NSString.class) ?: @"",
			                            @"duration": @(ms > 10000 ? ms / 1000 : ms) } mutableCopy];
		have[@"score"] = @(MCScore(want, have));
		if ([have[@"score"] doubleValue] >= 0.7) [out addObject:have];
	}
	return [out sortedArrayUsingDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"score" ascending:NO] ]];
}

#pragma mark - Source

static void MCWant(NSString *track, NSURLRequest *manifest, void (^done)(NSDictionary *want)) {
	NSDictionary *seen;
	@synchronized (gMeta) {
		seen = gMeta[track];
	}
	if (seen) return done(seen);
	if (MC_WATCH) return MCLog(@"%@: not seen in any list", track), done(nil);
	NSURLComponents *c = [NSURLComponents componentsWithURL:manifest.URL resolvingAgainstBaseURL:NO];
	c.path = [c.path.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent stringByAppendingFormat:@"/tracks/%@", track];
	NSMutableArray *q = [NSMutableArray arrayWithObject:[NSURLQueryItem queryItemWithName:@"include" value:@"artists"]];
	for (NSURLQueryItem *i in c.queryItems)
		if ([i.name isEqualToString:@"countryCode"]) [q addObject:i];
	c.queryItems = q;
	NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:c.URL];
	r.allHTTPHeaderFields = manifest.allHTTPHeaderFields;
	[NSURLProtocol setProperty:@YES forKey:kHandled inRequest:r];
	MCFetch(r, ^(NSData *d, NSHTTPURLResponse *resp) {
		NSDictionary *doc = MCAs(MCJSON(d, 0), NSDictionary.class);
		NSString *title = MCAs(MCAt(doc, @"data.attributes.title"), NSString.class), *version = MCAs(MCAt(doc, @"data.attributes.version"), NSString.class);
		if (!title) return MCLog(@"%@: no track info (%ld)", track, (long)resp.statusCode), done(nil);
		NSMutableDictionary *names = [NSMutableDictionary dictionary];
		for (id i in MCAs(doc[@"included"], NSArray.class))
			if ([MCAt(i, @"type") isEqual:@"artists"] && MCAs(MCAt(i, @"attributes.name"), NSString.class)) names[MCAt(i, @"id")] = MCAt(i, @"attributes.name");
		NSMutableArray *artists = [NSMutableArray array];
		for (id l in MCAs(MCAt(doc, @"data.relationships.artists.data"), NSArray.class))
			if (names[MCAt(l, @"id")]) [artists addObject:names[MCAt(l, @"id")]];
		done(@{ @"title": version.length ? [NSString stringWithFormat:@"%@ (%@)", title, version] : title, @"artists": artists,
		        @"isrc": MCAs(MCAt(doc, @"data.attributes.isrc"), NSString.class) ?: @"", @"duration": @(MCSeconds(MCAt(doc, @"data.attributes.duration"))) });
	});
}

// STREAMINFO: after the 4-byte block header and 10 bytes of block/frame sizes, 20 bits of rate, 3 of channels, 5 of bits per sample
static NSDictionary *MCFlacInfo(NSData *d) {
	const uint8_t *b = d.bytes;
	if (d.length < 26 || memcmp(b, "fLaC", 4)) return nil;
	b += 8;
	unsigned rate = (b[10] << 12) | (b[11] << 4) | (b[12] >> 4), bits = (((b[12] & 1) << 4) | (b[13] >> 4)) + 1;
	BOOL hires = bits > 16 || rate > 48000;
	return @{ @"audioQuality": hires ? @"HI_RES_LOSSLESS" : @"LOSSLESS", @"sampleRate": @(rate), @"bitDepth": @(bits), @"assetPresentation": @"FULL" };
}

static void MCOpen(NSString *track, NSArray<NSDictionary *> *ranked, NSUInteger i, void (^done)(NSArray<NSURL *> *, NSDictionary *)) {
	if (i >= MIN(ranked.count, 3)) return MCLog(@"%@: Monochrome gave no stream", track), done(nil, nil);
	NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"%@/track/%@", kServer, ranked[i][@"id"]]];
	NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:url];
	[r setValue:@"bytes=0-41" forHTTPHeaderField:@"Range"];
	MCFetch(r, ^(NSData *d, NSHTTPURLResponse *resp) {
		NSMutableDictionary *info = resp.statusCode / 100 == 2 ? [MCFlacInfo(d) mutableCopy] : nil;
		if (!info) return MCOpen(track, ranked, i + 1, done);
		info[@"ext"] = @"flac";
		@synchronized (gFound) {
			gFound[track] = @[ @[ url ], info ];
		}
		MCLog(@"%@: Monochrome %@ - %@, %@ %@-bit/%@ Hz (score %.2f)", track, [ranked[i][@"artists"] componentsJoinedByString:@", "], ranked[i][@"title"], info[@"audioQuality"],
		      info[@"bitDepth"], info[@"sampleRate"], [ranked[i][@"score"] doubleValue]);
		done(@[ url ], info);
	});
}

static void MCMonochrome(NSString *track, NSDictionary *want, NSString *q, void (^done)(NSArray<NSURL *> *, NSDictionary *)) {
	NSURLComponents *c = [NSURLComponents componentsWithString:[kServer stringByAppendingString:@"/search/tracks"]];
	c.queryItems = @[ [NSURLQueryItem queryItemWithName:@"q" value:q], [NSURLQueryItem queryItemWithName:@"limit" value:@"20"] ];
	NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:c.URL];
	[r setValue:@"application/json" forHTTPHeaderField:@"Accept"];
	MCFetch(r, ^(NSData *d, NSHTTPURLResponse *resp) {
		NSArray *ranked = MCRank(want, MCAs(MCAt(MCJSON(d, 0), @"tracks"), NSArray.class));
		if (!ranked.count) return MCLog(@"%@: not on Monochrome (%ld)", track, (long)resp.statusCode), done(nil, nil);
		MCOpen(track, ranked, 0, done);
	});
}

#pragma mark - YouTube Music

static NSDictionary *MCVision(NSString *visitor) {
	NSMutableDictionary *c = [@{ @"clientName": @"VISIONOS", @"clientVersion": @"1.04", @"clientScreen": @"WATCH", @"platform": @"MOBILE", @"osName": @"visionOS", @"osVersion": @"26.6.0.23O770",
		                         @"deviceMake": @"Apple", @"deviceModel": @"RealityDevice17,1", @"gl": NSLocale.currentLocale.countryCode ?: @"US", @"hl": @"en", @"utcOffsetMinutes": @0 } mutableCopy];
	c[@"visitorData"] = visitor;
	return c;
}

static void MCPost(NSString *url, NSDictionary *client, NSDictionary *body, NSDictionary *headers, void (^done)(NSDictionary *json)) {
	NSMutableDictionary *b = [body mutableCopy];
	b[@"context"] = @{ @"client": client };
	NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[url stringByAppendingString:@"?prettyPrint=false"]]];
	r.HTTPMethod = @"POST";
	r.HTTPBody = [NSJSONSerialization dataWithJSONObject:b options:0 error:nil];
	[r setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
	[headers enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSString *v, BOOL *stop) { [r setValue:v forHTTPHeaderField:k]; }];
	MCFetch(r, ^(NSData *d, NSHTTPURLResponse *resp) { done(MCAs(MCJSON(d, 0), NSDictionary.class)); });
}

static void MCMusic(NSString *endpoint, NSDictionary *body, void (^done)(NSDictionary *json)) {
	NSDictionary *client = @{ @"clientName": @"WEB_REMIX", @"clientVersion": @"1.20261110.04.00", @"gl": NSLocale.currentLocale.countryCode ?: @"US", @"hl": @"en" };
	MCPost([@"https://music.youtube.com/youtubei/v1/" stringByAppendingString:endpoint], client, body,
	       @{ @"User-Agent": @"Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:140.0) Gecko/20100101 Firefox/140.0", @"X-YouTube-Client-Name": @"67",
	          @"X-YouTube-Client-Version": client[@"clientVersion"], @"Origin": @"https://music.youtube.com", @"Referer": @"https://music.youtube.com/" },
	       done);
}

static void MCRows(id node, NSMutableArray<NSDictionary *> *out) {
	if (MCAs(node, NSArray.class))
		for (id x in node) MCRows(x, out);
	NSDictionary *d = MCAs(node, NSDictionary.class);
	if (MCAs(d[@"musicResponsiveListItemRenderer"], NSDictionary.class)) [out addObject:d[@"musicResponsiveListItemRenderer"]];
	for (id v in d.allValues) MCRows(v, out);
}

static NSString *MCColumn(NSDictionary *row, NSString *kind, NSUInteger i) {
	NSArray *cols = MCAs(row[[kind stringByAppendingString:@"Columns"]], NSArray.class);
	NSString *key = [NSString stringWithFormat:@"musicResponsiveList%@ColumnRenderer.text.runs", [kind isEqualToString:@"flex"] ? @"ItemFlex" : @"ItemFixed"];
	NSMutableString *s = [NSMutableString string];
	for (id run in MCAs(MCAt(i < cols.count ? cols[i] : nil, key), NSArray.class))
		[s appendString:MCAs(MCAt(run, @"text"), NSString.class) ?: @""];
	return s;
}

static double MCClock(NSString *t) {
	double total = 0;
	for (NSString *x in [t componentsSeparatedByString:@":"]) total = total * 60 + x.doubleValue;
	return total;
}

static NSString *gVisitor;

static void MCVisitor(void (^done)(NSString *visitor)) {
	@synchronized (gFound) {
		if (gVisitor) return done(gVisitor);
	}
	MCPost(@"https://www.youtube.com/youtubei/v1/visitor_id", MCVision(nil), @{}, @{ @"User-Agent": @"com.google.visionos.youtube/1.04(RealityDevice17,1; U; CPU visionOS 26_6_0 like Mac OS X; US)",
	                                                                                  @"X-Goog-Api-Format-Version": @"2", @"X-YouTube-Client-Name": @"101", @"X-YouTube-Client-Version": @"1.04" },
	       ^(NSDictionary *json) {
		       NSString *v = MCAs(MCAt(json, @"responseContext.visitorData"), NSString.class);
		       @synchronized (gFound) {
			       gVisitor = v;
		       }
		       done(v);
	       });
}

// VISIONOS hands out plain itag 140 links that serve the whole file with no PoToken (Mochy Music, Metrolist); one GET of it is throttled, &range= chunks aren't
static void MCPlayer(NSString *track, NSString *video, void (^done)(NSArray<NSURL *> *, NSDictionary *)) {
	MCVisitor(^(NSString *visitor) {
		NSMutableDictionary *h = [@{ @"User-Agent": @"com.google.visionos.youtube/1.04(RealityDevice17,1; U; CPU visionOS 26_6_0 like Mac OS X; US)", @"X-Goog-Api-Format-Version": @"2",
			                         @"X-YouTube-Client-Name": @"101", @"X-YouTube-Client-Version": @"1.04" } mutableCopy];
		h[@"X-Goog-Visitor-Id"] = visitor;
		MCPost(@"https://www.youtube.com/youtubei/v1/player", MCVision(visitor), @{ @"videoId": video, @"contentCheckOk": @YES, @"racyCheckOk": @YES }, h, ^(NSDictionary *p) {
			NSString *status = MCAs(MCAt(p, @"playabilityStatus.status"), NSString.class);
			NSDictionary *f;
			for (id x in MCAs(MCAt(p, @"streamingData.adaptiveFormats"), NSArray.class))
				if ([MCAt(x, @"itag") isEqual:@140]) f = x;
			long long size = [MCAs(f[@"contentLength"], NSString.class) longLongValue];
			NSString *url = MCAs(f[@"url"], NSString.class);
			if (![status isEqualToString:@"OK"] || !url || size <= 0) {
				@synchronized (gFound) {
					gVisitor = nil;
				}
				return MCLog(@"%@: YouTube %@ refused (%@ %@)", track, video, status, MCAt(p, @"playabilityStatus.reason")), done(nil, nil);
			}
			NSMutableArray<NSURL *> *parts = [NSMutableArray array];
			for (long long at = 0; at < size; at += 1 << 20)
				[parts addObject:[NSURL URLWithString:[NSString stringWithFormat:@"%@&range=%lld-%lld", url, at, MIN(at + (1 << 20), size) - 1]]];
			NSMutableDictionary *info = [@{ @"audioQuality": @"HIGH", @"assetPresentation": @"FULL", @"ext": @"m4a" } mutableCopy];
			NSNumber *lkfs = MCAs(MCAt(p, @"playerConfig.audioConfig.trackAbsoluteLoudnessLkfs"), NSNumber.class);
			if (lkfs) info[@"trackReplayGain"] = @(-18 - lkfs.doubleValue), info[@"trackPeakAmplitude"] = @1;
			// AVPlayer reads with a Range header, which isn't throttled
			done(MC_WATCH ? @[ [NSURL URLWithString:url] ] : parts, info);
		});
	});
}

static void MCAlbums(NSString *track, NSDictionary *want, NSArray<NSDictionary *> *albums, NSUInteger i, void (^done)(NSArray<NSURL *> *, NSDictionary *)) {
	if (i >= albums.count) return MCLog(@"%@: not on YouTube Music", track), done(nil, nil);
	MCMusic(@"browse", @{ @"browseId": albums[i][@"id"] }, ^(NSDictionary *json) {
		NSMutableArray<NSDictionary *> *rows = [NSMutableArray array];
		MCRows(json, rows);
		NSDictionary *best;
		for (NSDictionary *row in rows) {
			NSString *video = MCAs(MCAt(row, @"playlistItemData.videoId"), NSString.class);
			if (!video) continue;
			NSDictionary *have = @{ @"title": MCColumn(row, @"flex", 0), @"artists": @[ albums[i][@"artist"] ], @"duration": @(MCClock(MCColumn(row, @"fixed", 0))), @"id": video };
			double s = MCScore(want, have);
			if (s >= 0.7 && s > [best[@"score"] doubleValue]) best = @{ @"title": have[@"title"], @"id": video, @"score": @(s) };
		}
		if (!best) return MCAlbums(track, want, albums, i + 1, done);
		MCLog(@"%@: YouTube Music %@ - %@ on %@ (score %.2f)", track, albums[i][@"artist"], best[@"title"], albums[i][@"title"], [best[@"score"] doubleValue]);
		MCPlayer(track, best[@"id"], done);
	});
}

// logged out, YouTube Music's search has no songs tab: find the release, then the song on it
static void MCYouTube(NSString *track, NSDictionary *want, NSString *q, void (^done)(NSArray<NSURL *> *, NSDictionary *)) {
	MCMusic(@"search", @{ @"query": q, @"params": @"EgWKAQIYAWoOEAUQCRAKEBAQFRAOEBE%3D" }, ^(NSDictionary *json) {
		NSMutableArray<NSDictionary *> *rows = [NSMutableArray array], *albums = [NSMutableArray array];
		MCRows(json, rows);
		for (NSDictionary *row in rows) {
			NSString *id_ = MCAs(MCAt(row, @"navigationEndpoint.browseEndpoint.browseId"), NSString.class), *byline = MCColumn(row, @"flex", 1);
			if (![id_ hasPrefix:@"MPREb_"] || albums.count >= 3) continue;
			NSSet *words = [NSSet setWithArray:MCWords(byline)];
			for (NSString *name in want[@"artists"]) {
				NSArray *w = MCWords(name);
				NSUInteger hit = 0;
				for (NSString *x in w) hit += [words containsObject:x];
				if (w.count && hit * 2 >= w.count) {
					[albums addObject:@{ @"id": id_, @"title": MCColumn(row, @"flex", 0), @"artist": byline }];
					break;
				}
			}
		}
		MCAlbums(track, want, albums, 0, done);
	});
}

static BOOL MCOn(NSString *key) {
	id v = [NSUserDefaults.standardUserDefaults objectForKey:key];
	return v ? [v boolValue] : YES;
}

static void MCResolve(NSString *track, NSURLRequest *manifest, void (^done)(NSArray<NSURL *> *parts, NSDictionary *info)) {
	NSArray *hit;
	@synchronized (gFound) {
		hit = gFound[track];
	}
	if (hit) return done(hit[0], hit[1]);
	MCWant(track, manifest, ^(NSDictionary *want) {
		if (!want) return done(nil, nil);
		NSString *q = [[NSString stringWithFormat:@"%@ %@", [want[@"artists"] firstObject] ?: @"", MCCore(want[@"title"])] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
		MCLog(@"%@: searching \"%@\", ISRC %@", track, q, want[@"isrc"]);
		void (^mono)(dispatch_block_t) = ^(dispatch_block_t next) {
			if (!MCOn(@"mc.monochrome")) return next();
			MCMonochrome(track, want, q, ^(NSArray<NSURL *> *parts, NSDictionary *info) { parts ? done(parts, info) : next(); });
		};
		void (^youtube)(dispatch_block_t) = ^(dispatch_block_t next) {
			if (!MCOn(@"mc.youtube") || ![want[@"artists"] count]) return next();
			MCYouTube(track, want, q, ^(NSArray<NSURL *> *parts, NSDictionary *info) { parts ? done(parts, info) : next(); });
		};
		dispatch_block_t none = ^{ done(nil, nil); };
		// the watch streams over the phone's Bluetooth: AAC first
		MC_WATCH ? youtube(^{ mono(none); }) : mono(^{ youtube(none); });
	});
}

static NSString *MCL(NSString *en, NSString *ko) {
	NSInteger lang = [NSUserDefaults.standardUserDefaults integerForKey:@"rl.lang"];
	return (lang ? lang == 2 : [NSLocale.preferredLanguages.firstObject hasPrefix:@"ko"]) ? ko : en;
}

@interface MCSettings : NSObject
@end
@implementation MCSettings
+ (NSArray *)ttSections {
	return @[ @{ @"header": MCL(@"Play from", @"가져올 곳"),
		         @"items": @[
			         @{ @"type": @"switch", @"key": @"mc.monochrome", @"default": @YES, @"title": @"Monochrome", @"detail": MCL(@"Lossless FLAC", @"무손실 FLAC") },
			         @{ @"type": @"switch", @"key": @"mc.youtube", @"default": @YES, @"title": @"YouTube Music",
			            @"detail": MCL(@"AAC 128 kbps, when Monochrome doesn't have it", @"Monochrome에 없을 때, AAC 128kbps") },
		         ],
		         @"footer": MCL(@"Songs TIDAL won't stream in your country play from these instead, in this order.",
		                        @"TIDAL이 이 나라에서 막은 곡을 여기서 대신 재생해요. 위에서부터 차례로 찾아요.") } ];
}
@end

#pragma mark - Hooks

#if !MC_WATCH
static BOOL MCIsBlocked(NSString *title, NSString *byline) {
	if (!title.length) return NO;
	NSArray<NSDictionary *> *all;
	@synchronized (gMeta) {
		all = gBlocked.allValues;
	}
	for (NSDictionary *w in all) {
		if (![title.lowercaseString hasPrefix:[w[@"name"] lowercaseString]]) continue;
		if (![w[@"artists"] count]) return YES;
		for (NSString *a in w[@"artists"])
			if (byline && [byline rangeOfString:a options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
	}
	return NO;
}

static char kDimKey;

// rows are reused, so a dimmed title goes back to full only if it was us
static void (*orig_infoLayout)(UIView *, SEL);
static void hook_infoLayout(UIView *self, SEL _cmd) {
	orig_infoLayout(self, _cmd);
	UILabel *title = MCAs(((id (*)(id, SEL))objc_msgSend)(self, @selector(titleLabel)), UILabel.class);
	UILabel *byline = MCAs(((id (*)(id, SEL))objc_msgSend)(self, @selector(subtitleLabel)), UILabel.class);
	if (!title) return;
	if (MCIsBlocked(title.text, byline.text)) {
		title.alpha = 0.5;
		objc_setAssociatedObject(title, &kDimKey, @YES, OBJC_ASSOCIATION_RETAIN);
	} else if (objc_getAssociatedObject(title, &kDimKey)) {
		title.alpha = 1;
		objc_setAssociatedObject(title, &kDimKey, nil, OBJC_ASSOCIATION_RETAIN);
	}
}

static void *MCIvar(id o, const char *name) {
	Ivar iv = o ? class_getInstanceVariable(object_getClass(o), name) : NULL;
	return iv ? (char *)(__bridge void *)o + ivar_getOffset(iv) : NULL;
}

static UIViewController *MCHost(UIViewController *vc) {
	if (!vc) return nil;
	if (strstr(class_getName(object_getClass(vc)), "NowPlayingHostingController")) return vc;
	for (UIViewController *c in vc.childViewControllers) {
		UIViewController *h = MCHost(c);
		if (h) return h;
	}
	return MCHost(vc.presentedViewController);
}

static NSString *MCHex(const uint8_t *p, size_t n) {
	if (!p) return @"?";
	NSMutableString *s = [NSMutableString string];
	for (size_t i = 0; i < n; i++) [s appendFormat:@"%02x", p[i]];
	if ((p[15] & 0xF0) == 0xE0) [s appendFormat:@" \"%@\"", [[NSString alloc] initWithBytes:p length:p[15] & 15 encoding:NSUTF8StringEncoding]];
	return s;
}

static NSString *MCLyricsState(void) {
	UIViewController *host;
	for (UIScene *sc in UIApplication.sharedApplication.connectedScenes)
		for (UIWindow *w in ((UIWindowScene *)MCAs(sc, UIWindowScene.class)).windows)
			if (!host) host = MCHost(w.rootViewController);
	void **slot = MCIvar(host, "viewModel");
	id vm = slot ? (__bridge id)*slot : nil;
	Class vmc = objc_getClass("_TtC10NowPlaying19NowPlayingViewModel");
	void **words = (__bridge void *)host;
	size_t n = host ? class_getInstanceSize(object_getClass(host)) / sizeof(void *) : 0;
	for (size_t i = 1; !vm && vmc && i < n; i++)
		if (words[i] && malloc_size(words[i]) >= 16 && object_getClass((__bridge id)words[i]) == vmc) vm = (__bridge id)words[i];
	if (!vm) return nil;
	bool *has = MCIvar(vm, "_hasLyrics"), *failed = MCIvar(vm, "lyricsLoadFailed"), *preview = MCIvar(vm, "_isPreview"), *showing = MCIvar(vm, "_isShowingLyrics");
	return [NSString stringWithFormat:@"hasLyrics %d, loadFailed %d, preview %d, showing %d, data %@, fetchId %@, item %p", has ? *has : -1, failed ? *failed : -1, preview ? *preview : -1,
	                                  showing ? *showing : -1, MCHex(MCIvar(vm, "_lyricsData"), 16), MCHex(MCIvar(vm, "lyricsFetchId"), 16), MCIvar(vm, "_currentItem") ? *(void **)MCIvar(vm, "_currentItem") : NULL];
}

static void MCWatchLyrics(int left) {
	static NSString *last;
	NSString *s = MCLyricsState();
	if (s && ![s isEqualToString:last]) MCLog(@"player: %@", s), last = s;
	if (left > 0) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ MCWatchLyrics(left - 1); });
}

static void MCResolveWatched(NSString *track, NSURLRequest *manifest, void (^done)(NSArray<NSURL *> *, NSDictionary *)) {
	dispatch_async(dispatch_get_main_queue(), ^{ MCWatchLyrics(60); });
	MCResolve(track, manifest, done);
}
#endif

static NSArray *(*orig_protocolClasses)(NSURLSessionConfiguration *, SEL);
static NSArray *hook_protocolClasses(NSURLSessionConfiguration *self, SEL _cmd) {
	NSArray *a = orig_protocolClasses(self, _cmd) ?: @[];
	return [a containsObject:MCProtocol.class] ? a : [@[ MCProtocol.class ] arrayByAddingObjectsFromArray:a];
}

__attribute__((constructor)) static void MCInit(void) {
	id enabled = [NSUserDefaults.standardUserDefaults objectForKey:@"tt.TidalMonochrome.enabled"];
	if (enabled && ![enabled boolValue] && NSClassFromString(@"TTCore")) return MCLog(@"turned off in TidalCore's settings");
	gFound = [NSMutableDictionary dictionary];
	gMeta = [NSMutableDictionary dictionary];
	gBlocked = [NSMutableDictionary dictionary];
	gDocs = [NSMutableDictionary dictionary];
#if !MC_WATCH
	TTAudioSetSourceFn set = dlsym(RTLD_DEFAULT, "TTAudioSetSource");
	if (!set) return MCLog(@"needs TidalCore");
	Class info = objc_getClass("_TtC4WiMP22MediaItemBasicInfoView");
	Method lm = info ? class_getInstanceMethod(info, @selector(layoutSubviews)) : NULL;
	if (lm && class_addMethod(info, @selector(layoutSubviews), (IMP)hook_infoLayout, method_getTypeEncoding(lm))) orig_infoLayout = (void *)method_getImplementation(lm);
	else if (lm) orig_infoLayout = (void *)method_setImplementation(lm, (IMP)hook_infoLayout);
	else MCLog(@"no MediaItemBasicInfoView, rows won't be dimmed");
	set(MCResolveWatched);
#endif
	[NSURLProtocol registerClass:MCProtocol.class];
	Class cfg = object_getClass(NSURLSessionConfiguration.defaultSessionConfiguration);
	Method m = class_getInstanceMethod(cfg, @selector(protocolClasses));
	if (!m) return MCLog(@"no protocolClasses on %s", class_getName(cfg));
	if (class_addMethod(cfg, @selector(protocolClasses), (IMP)hook_protocolClasses, method_getTypeEncoding(m))) orig_protocolClasses = (void *)method_getImplementation(m);
	else orig_protocolClasses = (void *)method_setImplementation(m, (IMP)hook_protocolClasses);
	MCLog(@"loaded");
}
