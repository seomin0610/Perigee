#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <MediaToolbox/MediaToolbox.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>
#import <stdatomic.h>
#import <mach/mach_time.h>
#import <sqlite3.h>
#import "FlacMP4.h"
#import "FragMP4.h"
#import "TTAudio.h"

void TTV1Token(void (^done)(NSString *token));

enum { kMaxStages = 6, kMaxChannels = 8 };
static NSString *const kHandled = @"TTAudioHandled";
static TTAudioStage gStages[kMaxStages];
static unsigned gCount;
static TTAudioSourceFn gSource;
// not NSCache: it empties when the screen turns off
static NSMutableDictionary<NSString *, NSDictionary *> *gV1, *gOffline;
static char kURIKey, kTrackKey, kTapKey, kRefKey, kMetaKey;

static void TTALog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void TTALog(NSString *fmt, ...) {
	va_list args;
	va_start(args, fmt);
	NSString *line = [[NSString alloc] initWithFormat:fmt arguments:args];
	va_end(args);
	os_log(OS_LOG_DEFAULT, "[TidalCore] audio: %{public}@", line);
}

static id TTAAs(id v, Class c) { return [v isKindOfClass:c] ? v : nil; }

static BOOL TTAWantsV1(void) {
	for (unsigned i = 0; i < gCount; i++)
		if (gStages[i].wantsV1 && gStages[i].wantsV1()) return YES;
	return NO;
}

static NSData *TTARewrite(NSData *body, BOOL v1) {
	for (unsigned i = 0; i < gCount; i++) {
		NSData *r = gStages[i].manifest ? gStages[i].manifest(body, v1) : nil;
		if (r) body = r;
	}
	return body;
}

static NSURLSession *TTASession(void) {
	static NSURLSession *s;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
		c.timeoutIntervalForRequest = 10;
		s = [NSURLSession sessionWithConfiguration:c];
	});
	return s;
}

static BOOL TTAManifest(NSURLRequest *r) {
	NSURL *u = r.URL;
	return [r.HTTPMethod isEqualToString:@"GET"] && [u.host hasSuffix:@"tidal.com"] && [u.path.stringByDeletingLastPathComponent hasSuffix:@"/trackManifests"];
}

static NSString *TTAPlaybackTrack(NSURLRequest *r) {
	NSString *track = r.URL.lastPathComponent;
	return TTAManifest(r) && [r.URL.query containsString:@"usage=PLAYBACK"] && track.length &&
	               [track rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound
	           ? track
	           : nil;
}

static BOOL TTABlocked(NSURLResponse *r, NSData *d) {
	if (((NSHTTPURLResponse *)TTAAs(r, NSHTTPURLResponse.class)).statusCode != 200) return YES;
	NSDictionary *a = TTAAs(TTAAs(TTAAs(d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil, NSDictionary.class)[@"data"], NSDictionary.class)[@"attributes"], NSDictionary.class);
	return !TTAAs(a[@"uri"], NSString.class) || [a[@"trackPresentation"] isEqual:@"PREVIEW"];
}

static NSString *TTAQuality(NSURL *u) {
	NSMutableArray *formats = [NSMutableArray array];
	for (NSURLQueryItem *q in [NSURLComponents componentsWithURL:u resolvingAgainstBaseURL:NO].queryItems)
		if ([q.name hasPrefix:@"formats"] && q.value) [formats addObjectsFromArray:[q.value componentsSeparatedByString:@","]];
	for (NSArray *p in @[ @[ @"FLAC_HIRES", @"HI_RES_LOSSLESS" ], @[ @"FLAC", @"LOSSLESS" ], @[ @"AACLC", @"HIGH" ] ])
		if ([formats containsObject:p[0]]) return p[1];
	return @"LOW";
}

#pragma mark - v1 stream

@interface TTAMPD : NSObject <NSXMLParserDelegate>
@property (nonatomic) NSDictionary<NSString *, NSString *> *tmpl;
@property (nonatomic) NSUInteger count;
@end

@implementation TTAMPD
- (void)parser:(NSXMLParser *)p didStartElement:(NSString *)e namespaceURI:(NSString *)ns qualifiedName:(NSString *)q attributes:(NSDictionary<NSString *, NSString *> *)a {
	if ([e isEqualToString:@"SegmentTemplate"]) _tmpl = a;
	else if ([e isEqualToString:@"S"] && _tmpl) _count += 1 + MAX(0, a[@"r"].integerValue);
}
- (void)parser:(NSXMLParser *)p didEndElement:(NSString *)e namespaceURI:(NSString *)ns qualifiedName:(NSString *)q {
	if ([e isEqualToString:@"SegmentTemplate"]) [p abortParsing];
}
@end

static NSArray<NSURL *> *TTAParts(NSData *mpd) {
	TTAMPD *m = [TTAMPD new];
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

static NSArray<NSURL *> *TTABTS(NSData *raw) {
	NSDictionary *m = TTAAs([NSJSONSerialization JSONObjectWithData:raw options:0 error:nil], NSDictionary.class);
	NSString *enc = TTAAs(m[@"encryptionType"], NSString.class), *file = TTAAs([TTAAs(m[@"urls"], NSArray.class) firstObject], NSString.class);
	NSURL *u = file && (!enc || [enc isEqualToString:@"NONE"]) ? [NSURL URLWithString:file] : nil;
	return u ? @[ u ] : nil;
}

static NSURL *TTAFolder(void) {
	NSURL *u = [[NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"TidalCore/v1" isDirectory:YES];
	[NSFileManager.defaultManager createDirectoryAtURL:u withIntermediateDirectories:YES attributes:nil error:nil];
	return u;
}

static NSDictionary *TTAGain(id gain, id peak) {
	return TTAAs(gain, NSNumber.class) && TTAAs(peak, NSNumber.class) ? @{ @"replayGain": gain, @"peakAmplitude": peak } : nil;
}

static NSData *TTAV1Manifest(NSString *track, NSDictionary *info, NSString *uri) {
	NSMutableDictionary *attrs = [NSMutableDictionary dictionary];
	attrs[@"uri"] = uri;
	NSString *format = @{ @"HI_RES_LOSSLESS": @"FLAC_HIRES", @"LOSSLESS": @"FLAC", @"HIGH": @"AACLC", @"LOW": @"HEAACV1" }[TTAAs(info[@"audioQuality"], NSString.class) ?: @""];
	if (format) attrs[@"formats"] = @[ format ];
	NSMutableDictionary *meta = [NSMutableDictionary dictionary];
	meta[@"format"] = format;
	meta[@"sampleRate"] = TTAAs(info[@"sampleRate"], NSNumber.class);
	meta[@"bitDepth"] = TTAAs(info[@"bitDepth"], NSNumber.class);
	@synchronized (gV1) {
		gV1[uri] = meta;
	}
	attrs[@"trackPresentation"] = TTAAs(info[@"assetPresentation"], NSString.class);
	attrs[@"hash"] = TTAAs(info[@"manifestHash"], NSString.class);
	attrs[@"trackAudioNormalizationData"] = TTAGain(info[@"trackReplayGain"], info[@"trackPeakAmplitude"]);
	attrs[@"albumAudioNormalizationData"] = TTAGain(info[@"albumReplayGain"], info[@"albumPeakAmplitude"]);
	return [NSJSONSerialization dataWithJSONObject:@{ @"data": @{ @"id": track, @"type": @"trackManifests", @"attributes": attrs },
	                                                  @"links": @{ @"self": [@"/trackManifests/" stringByAppendingString:track] } }
	                                       options:0
	                                         error:nil];
}

#pragma mark - Progressive v1

// Taps never run on HLS, so v1 plays as one file; it streams through a resource loader so playback starts on the first parts.
static NSString *const kScheme = @"perigee";
enum { kWindow = 6, kTries = 3, kProbe = 4096 };
static NSMutableDictionary *gStreams;
static _Atomic int gHeadTracks;
static _Atomic bool gHeadWifi;
enum { kHeadParts = 3, kHeadMax = 16, kHeadScreen = 12 };
static const CFTimeInterval kHeadTTL = 600;
static NSMutableDictionary<NSString *, NSDictionary *> *gHeads;
static NSString *const kWant = @"tt.audio.want";

static dispatch_queue_t TTAQueue(void) {
	static dispatch_queue_t q;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		q = dispatch_queue_create("TidalCore.v1", DISPATCH_QUEUE_SERIAL);
		gStreams = [NSMutableDictionary dictionary];
		gHeads = [NSMutableDictionary dictionary];
	});
	return q;
}

static _Atomic long long gCacheBytes;

static NSArray<NSString *> *TTAQualities(void) { return @[ @"HI_RES_LOSSLESS", @"LOSSLESS", @"HIGH", @"LOW" ]; }

static NSURL *TTANote(NSString *track, NSString *quality) {
	return [TTAFolder() URLByAppendingPathComponent:[NSString stringWithFormat:@"%@-%@.json", track, quality]];
}

static NSDictionary *TTARead(NSURL *u) {
	NSData *d = [NSData dataWithContentsOfURL:u];
	return d ? TTAAs([NSJSONSerialization JSONObjectWithData:d options:0 error:nil], NSDictionary.class) : nil;
}

static NSDictionary *TTACached(NSString *track, NSString *quality) {
	NSArray<NSString *> *qs = TTAQualities();
	NSUInteger want = [qs indexOfObject:quality];
	for (NSUInteger i = 0; want != NSNotFound && i <= want; i++) {
		NSDictionary *note = TTARead(TTANote(track, qs[i]));
		NSString *name = TTAAs(note[@"name"], NSString.class);
		NSDictionary *info = TTAAs(note[@"info"], NSDictionary.class);
		if (name && info && [NSFileManager.defaultManager fileExistsAtPath:[TTAFolder() URLByAppendingPathComponent:name].path]) return note;
	}
	return nil;
}

static sqlite3_stmt *TTAOfflineQuery(sqlite3 **h, const char *sql) {
	NSURL *db = [[NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"Offliner/offline.sqlite"];
	sqlite3_stmt *st = NULL;
	if (sqlite3_open_v2(db.fileSystemRepresentation, h, SQLITE_OPEN_READONLY, NULL) == SQLITE_OK && sqlite3_busy_timeout(*h, 500) == SQLITE_OK &&
	    sqlite3_prepare_v2(*h, sql, -1, &st, NULL) == SQLITE_OK)
		return st;
	return NULL;
}

static NSSet<NSString *> *TTADownloaded(void) {
	NSMutableSet<NSString *> *ids = [NSMutableSet set];
	sqlite3 *h = NULL;
	sqlite3_stmt *st = TTAOfflineQuery(&h, "SELECT resource_id FROM offline_item WHERE resource_type = 'tracks' AND media_bookmark IS NOT NULL");
	while (st && sqlite3_step(st) == SQLITE_ROW)
		if (sqlite3_column_text(st, 0)) [ids addObject:@((const char *)sqlite3_column_text(st, 0))];
	sqlite3_finalize(st);
	sqlite3_close(h);
	return ids;
}

// by file name: the container path changes on reinstall
static NSDictionary *TTAOfflineMeta(NSURL *file) {
	NSDictionary *meta = nil;
	sqlite3 *h = NULL;
	sqlite3_stmt *st = TTAOfflineQuery(&h, "SELECT media_bookmark, playback_metadata FROM offline_item WHERE resource_type = 'tracks' AND media_bookmark IS NOT NULL AND playback_metadata IS NOT NULL");
	while (!meta && st && sqlite3_step(st) == SQLITE_ROW) {
		NSData *b = [NSData dataWithBytes:sqlite3_column_blob(st, 0) length:sqlite3_column_bytes(st, 0)];
		NSString *path = [NSURL resourceValuesForKeys:@[ NSURLPathKey ] fromBookmarkData:b][NSURLPathKey];
		if (![path.lastPathComponent isEqualToString:file.lastPathComponent] || !sqlite3_column_text(st, 1)) continue;
		NSData *json = [NSData dataWithBytes:sqlite3_column_text(st, 1) length:sqlite3_column_bytes(st, 1)];
		meta = TTAAs([NSJSONSerialization JSONObjectWithData:json options:0 error:nil], NSDictionary.class);
	}
	sqlite3_finalize(st);
	sqlite3_close(h);
	return meta;
}

NSDictionary *TTAudioOffline(NSString *uri) {
	@synchronized (gOffline) {
		return uri ? gOffline[uri] : nil;
	}
}

static NSString *TTATrackOf(NSString *name) { return [name componentsSeparatedByString:@"-"].firstObject; }

static void TTAPrune(NSURL *dir) {
	long long limit = atomic_load(&gCacheBytes), total = 0;
	NSSet<NSString *> *offline = TTADownloaded();
	NSDate *recent = [NSDate dateWithTimeIntervalSinceNow:-600];
	NSFileManager *fm = NSFileManager.defaultManager;
	NSDate * (^date)(NSURL *) = ^NSDate *(NSURL *u) {
		NSDate *d;
		[u getResourceValue:&d forKey:NSURLContentModificationDateKey error:nil];
		return d ?: NSDate.distantPast;
	};
	NSArray<NSURL *> *files = [[fm contentsOfDirectoryAtURL:dir includingPropertiesForKeys:@[ NSURLContentModificationDateKey, NSURLFileSizeKey ] options:0 error:nil]
	    sortedArrayUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) { return [date(b) compare:date(a)]; }];
	NSMutableSet<NSString *> *kept = [NSMutableSet set];
	NSUInteger n = 0;
	for (NSURL *u in files) {
		if ([u.pathExtension isEqualToString:@"json"]) continue;
		if ([offline containsObject:TTATrackOf(u.lastPathComponent)] && !gStreams[u.lastPathComponent] && [date(u) compare:recent] == NSOrderedAscending) {
			[fm removeItemAtURL:u error:nil];
			continue;
		}
		NSNumber *size;
		[u getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
		total += size.longLongValue;
		if (n++ && (limit ? total > limit : n > 6)) [fm removeItemAtURL:u error:nil];
		else [kept addObject:u.lastPathComponent];
	}
	for (NSURL *u in files) {
		if (![u.pathExtension isEqualToString:@"json"]) continue;
		NSString *name = TTAAs(TTARead(u)[@"name"], NSString.class) ?: @"";
		if (![kept containsObject:name] && !gStreams[name]) [fm removeItemAtURL:u error:nil];
	}
}

static long long TTATotal(NSURLResponse *r) {
	NSHTTPURLResponse *h = TTAAs(r, NSHTTPURLResponse.class);
	if (h.statusCode == 200) return h.expectedContentLength;
	NSString *range = h.statusCode == 206 ? [h valueForHTTPHeaderField:@"Content-Range"] : nil;
	NSRange slash = [range rangeOfString:@"/"];
	return range && slash.location != NSNotFound ? [range substringFromIndex:NSMaxRange(slash)].longLongValue : 0;
}

static BOOL TTAFill(AVAssetResourceLoadingRequest *r, long long length, long long (^avail)(long long from), NSData *(^read)(NSRange)) {
	AVAssetResourceLoadingContentInformationRequest *info = r.contentInformationRequest;
	if (info) {
		NSString *ext = r.request.URL.pathExtension;
		info.contentType = [ext isEqualToString:@"mp4"] ? AVFileTypeMPEG4 : [ext isEqualToString:@"flac"] ? @"org.xiph.flac" : AVFileTypeAppleM4A;
		info.contentLength = length;
		info.byteRangeAccessSupported = YES;
	}
	AVAssetResourceLoadingDataRequest *d = r.dataRequest;
	if (d) {
		long long end = d.requestsAllDataToEndOfResource ? length : MIN(d.requestedOffset + d.requestedLength, length);
		long long from = d.currentOffset, to = MIN(avail(from), end);
		if (to > from) [d respondWithData:read(NSMakeRange(from, to - from))];
		if (d.currentOffset < end) return NO;
	}
	[r finishLoading];
	return YES;
}

typedef struct {
	long long start, size, got;
	int tries;
} TTAPart;

@interface TTAStream : NSObject <NSURLSessionDataDelegate>
+ (void)open:(NSArray<NSURL *> *)parts dest:(NSURL *)dest remux:(BOOL)remux ready:(void (^)(NSURL *uri))ready;
+ (void)head:(NSArray<NSURL *> *)parts dest:(NSURL *)dest;
- (void)expire;
- (void)claim;
- (void)item:(BOOL)alive;
- (void)add:(AVAssetResourceLoadingRequest *)r;
- (void)drop:(AVAssetResourceLoadingRequest *)r;
@end

// Everything here runs on TTAQueue.
@implementation TTAStream {
	NSArray<NSURL *> *_parts;
	NSURL *_dest, *_uri;
	TTAPart *_p;
	NSMutableData *_buf;
	long long _avail, _len, *_starts;
	TTFlac *_flac;
	TTFrag *_frag;
	NSUInteger _head, _next, _sized, _done, _limit, _flying, _asks, _items;
	NSMutableArray<NSMutableData *> *_pre;
	NSMutableArray<AVAssetResourceLoadingRequest *> *_waiting;
	NSURLSession *_session;
	void (^_ready)(NSURL *);
	CFAbsoluteTime _t0;
	__weak AVPlayer *_kick;
	BOOL _dead;
}

+ (void)open:(NSArray<NSURL *> *)parts dest:(NSURL *)dest remux:(BOOL)remux ready:(void (^)(NSURL *))ready {
	dispatch_async(TTAQueue(), ^{
		NSString *name = dest.lastPathComponent;
		TTAStream *s = gStreams[name];
		if (s) {
			void (^first)(NSURL *) = s->_ready;
			if (!first) return ready(s->_uri);
			s->_ready = ^(NSURL *u) { first(u), ready(u); };
			return;
		}
		[self start:parts dest:dest remux:remux limit:parts.count ready:ready];
		((TTAStream *)gStreams[name])->_limit = MIN(kHeadParts, parts.count);
	});
}

+ (void)head:(NSArray<NSURL *> *)parts dest:(NSURL *)dest {
	if (gStreams[dest.lastPathComponent] || [NSFileManager.defaultManager fileExistsAtPath:dest.path]) return;
	[self start:parts dest:dest remux:NO limit:MIN(kHeadParts, parts.count) ready:^(NSURL *u) {}];
}

+ (void)start:(NSArray<NSURL *> *)parts dest:(NSURL *)dest remux:(BOOL)remux limit:(NSUInteger)limit ready:(void (^)(NSURL *))ready {
	TTAStream *s = [TTAStream new];
	s->_parts = parts, s->_dest = dest, s->_ready = ready, s->_flac = remux ? TTFlacNew() : NULL, s->_limit = limit;
	s->_uri = [NSURL URLWithString:[NSString stringWithFormat:@"%@://v1/%@", kScheme, dest.lastPathComponent]];
	s->_p = calloc(parts.count, sizeof(TTAPart));
	s->_waiting = [NSMutableArray array];
	s->_pre = [NSMutableArray arrayWithCapacity:parts.count];
	for (NSUInteger i = 0; i < parts.count; i++) [s->_pre addObject:[NSMutableData data]];
	s->_t0 = CFAbsoluteTimeGetCurrent();
	s->_session = [s session:limit == parts.count || !atomic_load(&gHeadWifi)];
	gStreams[dest.lastPathComponent] = s;
	for (NSUInteger i = 0; i < parts.count; i++) [s fetch:i];
}

- (NSURLSession *)session:(BOOL)anyNetwork {
	NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
	c.timeoutIntervalForRequest = 8;
	c.allowsExpensiveNetworkAccess = c.allowsConstrainedNetworkAccess = anyNetwork;
	NSOperationQueue *q = [NSOperationQueue new];
	q.underlyingQueue = TTAQueue();
	return [NSURLSession sessionWithConfiguration:c delegate:self delegateQueue:q];
}

- (BOOL)isHead { return _limit < _parts.count; }

- (void)claim {
	if (!self.isHead) return;
	for (NSString *k in gHeads.allKeys)
		if ([gHeads[k][@"name"] isEqual:_dest.lastPathComponent]) [gHeads removeObjectForKey:k];
	TTALog(@"v1 %@: head %.0f s old, %lu parts ready", _dest.lastPathComponent, CFAbsoluteTimeGetCurrent() - _t0, (unsigned long)_done);
	_limit = _parts.count;
	[_session finishTasksAndInvalidate];
	_session = [self session:YES];
	if (_buf) [self pump];
}

- (void)expire {
	if (self.isHead && !_items) [self fail:@"head not played"];
}

- (void)item:(BOOL)alive {
	_items += alive ? 1 : -1;
	if (_items || !self.isHead) return;
	for (NSDictionary *h in gHeads.allValues)
		if ([h[@"name"] isEqual:_dest.lastPathComponent]) return;
	[self fail:@"touched, not played: stopped"];
}

- (void)dealloc {
	free(_p);
	free(_starts);
	TTFlacFree(_flac);
	TTFragFree(_frag);
}

- (void)fetch:(NSUInteger)i {
	NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:_parts[i]];
	if (!_buf) _pre[i].length = 0, [r setValue:[NSString stringWithFormat:@"bytes=0-%d", kProbe - 1] forHTTPHeaderField:@"Range"];
	else if (_p[i].got) [r setValue:[NSString stringWithFormat:@"bytes=%lld-", _p[i].got] forHTTPHeaderField:@"Range"];
	NSURLSessionDataTask *t = [_session dataTaskWithRequest:r];
	t.taskDescription = @(i).stringValue;
	[t resume];
}

- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveResponse:(NSURLResponse *)resp completionHandler:(void (^)(NSURLSessionResponseDisposition))ok {
	TTAPart *p = &_p[t.taskDescription.integerValue];
	if (_dead) return ok(NSURLSessionResponseCancel);
	NSInteger status = ((NSHTTPURLResponse *)resp).statusCode;
	if (!_buf) {
		long long n = TTATotal(resp);
		if (n > 0) p->size = n;
		return ok(status == 206 ? NSURLSessionResponseAllow : NSURLSessionResponseCancel);
	}
	BOOL good = p->got ? status == 206 && TTATotal(resp) == p->size : status == 200 && (resp.expectedContentLength == p->size || resp.expectedContentLength < 0);
	ok(good ? NSURLSessionResponseAllow : NSURLSessionResponseCancel);
}

- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveData:(NSData *)data {
	NSUInteger i = t.taskDescription.integerValue;
	TTAPart *p = &_p[i];
	if (_dead) return;
	if (!_buf) return (void)(_pre[i].length + data.length <= kProbe ? [_pre[i] appendData:data] : [t cancel]);
	if (p->got + (long long)data.length > p->size) return [t cancel];
	char *base = (char *)_buf.mutableBytes + p->start + p->got;
	[data enumerateByteRangesUsingBlock:^(const void *bytes, NSRange range, BOOL *stop) { memcpy(base + range.location, bytes, range.length); }];
	p->got += data.length;
	[self advance];
}

- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)e {
	NSUInteger i = t.taskDescription.integerValue;
	TTAPart *p = &_p[i];
	if (_dead) return;
	if (!_buf && p->size) return [self sized];
	if (_buf && p->got == p->size) {
		_flying--;
		if (++_done == _parts.count) return [self finish];
		return [self pump];
	}
	if (++p->tries < kTries) {
		TTALog(@"v1 %@: part %lu retry (%@)", _dest.lastPathComponent, (unsigned long)i, e.localizedDescription ?: @"bad response");
		return [self fetch:i];
	}
	[self fail:[NSString stringWithFormat:@"part %lu failed (%@)", (unsigned long)i, e.localizedDescription ?: @"bad response"]];
}

- (void)sized {
	if (++_sized < _parts.count) return;
	long long total = 0;
	for (NSUInteger i = 0; i < _parts.count; i++) _p[i].start = total, total += _p[i].size;
	_buf = [NSMutableData dataWithLength:total];
	for (NSUInteger i = 0; i < _parts.count; i++) {
		_p[i].got = MIN((long long)_pre[i].length, _p[i].size);
		if (_p[i].got) memcpy((char *)_buf.mutableBytes + _p[i].start, _pre[i].bytes, (size_t)_p[i].got);
		if (_p[i].got == _p[i].size) _done++;
	}
	_pre = nil;
	if (!_flac) [self index];
	TTALog(@"v1 %@: %lu parts, %.1f MB, streaming after %.1f s%@", _dest.lastPathComponent, (unsigned long)_parts.count, total / 1e6, CFAbsoluteTimeGetCurrent() - _t0, _frag ? @" as plain MP4" : @"");
	if (!_flac) _len = _frag ? TTFragLength(_frag) : total, _ready(_uri), _ready = nil;
	if (_done == _parts.count) return [self finish];
	[self pump];
	[self advance];
}

- (void)pump {
	while (_flying < kWindow && _next < _limit) {
		NSUInteger i = _next++;
		if (_p[i].got == _p[i].size) continue;
		_flying++;
		[self fetch:i];
	}
}

- (void)index {
	NSUInteger n = _parts.count;
	long long sizes[n], lens[n];
	const uint8_t *heads[n];
	_starts = malloc(n * sizeof *_starts);
	for (NSUInteger i = 0; i < n; i++) sizes[i] = _p[i].size, lens[i] = _p[i].got, heads[i] = (const uint8_t *)_buf.bytes + _p[i].start, _starts[i] = _p[i].start;
	_frag = TTFragNew((unsigned)n, sizes, heads, lens);
}

- (long long)availFrom:(long long)x {
	if (!_frag) return MAX(x, _avail);
	const TTFragChunk *c = TTFragChunks(_frag);
	unsigned n = TTFragCount(_frag), k = 0;
	x = MAX(x, TTFragHeaderLength(_frag));
	while (k < n && c[k].out + c[k].len <= x) k++;
	for (; k < n; k++) {
		long long have = _p[c[k].part].got - c[k].skip;
		if (c[k].out + have <= x) return x;
		if (have < c[k].len) return c[k].out + have;
	}
	return TTFragLength(_frag);
}

// ponytail: parts come in order, so a seek past the downloaded part waits for it; fetch from the seek point if that hurts
static TTAudioStartFn gStart;

static void TTAStart(AVPlayer *p) {
	if (!(gStart && CMTimeGetSeconds(p.currentItem.currentTime) < 0.05 && gStart(p))) [p playImmediatelyAtRate:1];
}

- (BOOL)kick:(AVPlayer *)p {
	if (_head >= MIN(2, _parts.count)) return YES;
	_kick = p;
	return NO;
}

- (void)advance {
	while (_head < _parts.count && _p[_head].got == _p[_head].size) _head++;
	AVPlayer *kick = _head >= MIN(2, _parts.count) ? _kick : nil;
	if (kick) {
		_kick = nil;
		TTALog(@"v1 %@: first part in at %.2f s, %@", _dest.lastPathComponent, CFAbsoluteTimeGetCurrent() - _t0, kick.timeControlStatus == AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate ? @"starting" : @"already going");
		if (kick.timeControlStatus == AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate) dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ TTAStart(kick); });
	}
	_avail = _head < _parts.count ? _p[_head].start + _p[_head].got : (long long)_buf.length;
	if (_flac) {
		long long len = TTFlacFeed(_flac, _buf.bytes, _buf.length, _avail);
		if (len < 0) return [self fail:@"can't remux the FLAC"];
		if (len && !_len) _len = len, _ready(_uri), _ready = nil;
		_avail = TTFlacAvail(_flac);
	}
	for (AVAssetResourceLoadingRequest *r in [_waiting copy])
		if (r.isCancelled || (_len && TTAFill(r, _len, ^(long long x) { return [self availFrom:x]; }, ^(NSRange g) { return [self read:g]; }))) [_waiting removeObject:r];
}

- (NSData *)prefix {
	long long head = _frag ? TTFragHeaderLength(_frag) : 0, part = (_len - head) / MAX(1, (long long)_parts.count - 1);
	long long n = MIN(_len ? [self availFrom:0] : 0, head + MAX(part, 512 << 10));
	return n > head ? [self read:NSMakeRange(0, (NSUInteger)n)] : nil;
}

- (NSData *)read:(NSRange)g {
	if (!_flac && !_frag) return [_buf subdataWithRange:g];
	NSMutableData *d = [NSMutableData dataWithLength:g.length];
	if (_frag) TTFragRead(_frag, _buf.bytes, _starts, g.location, d.mutableBytes, g.length);
	else TTFlacRead(_flac, _buf.bytes, g.location, d.mutableBytes, g.length);
	return d;
}

- (void)add:(AVAssetResourceLoadingRequest *)r {
	AVAssetResourceLoadingDataRequest *d = r.dataRequest;
	if (d && _asks++ < 16)
		TTALog(@"v1 %@: asked %lld+%ld%@ at %.2f s, have %lld", _dest.lastPathComponent, d.requestedOffset, (long)d.requestedLength, d.requestsAllDataToEndOfResource ? @" to end" : @"",
		       CFAbsoluteTimeGetCurrent() - _t0, _buf ? [self availFrom:d.requestedOffset] - d.requestedOffset : -1);
	if (!_len || !TTAFill(r, _len, ^(long long x) { return [self availFrom:x]; }, ^(NSRange g) { return [self read:g]; })) [_waiting addObject:r];
}

- (void)drop:(AVAssetResourceLoadingRequest *)r {
	if (_asks++ < 16) TTALog(@"v1 %@: dropped %lld at %.2f s", _dest.lastPathComponent, r.dataRequest.currentOffset, CFAbsoluteTimeGetCurrent() - _t0);
	[_waiting removeObject:r];
}

- (void)finish {
	[self advance];
	[gStreams removeObjectForKey:_dest.lastPathComponent];
	[_session finishTasksAndInvalidate];
	BOOL saved = _flac ? TTFlacSave(_flac, _buf.bytes, _dest.fileSystemRepresentation)
	             : _frag ? TTFragSave(_frag, _buf.bytes, _starts, _dest.fileSystemRepresentation)
	                     : [_buf writeToURL:_dest atomically:YES];
	TTALog(@"v1 %@: %.1f MB in %.1f s%@", _dest.lastPathComponent, _buf.length / 1e6, CFAbsoluteTimeGetCurrent() - _t0, saved ? @"" : @", not cached");
	TTAPrune(_dest.URLByDeletingLastPathComponent);
}

- (void)fail:(NSString *)why {
	_dead = YES;
	TTALog(@"v1 %@: %@", _dest.lastPathComponent, why);
	[gStreams removeObjectForKey:_dest.lastPathComponent];
	[_session invalidateAndCancel];
	for (AVAssetResourceLoadingRequest *r in _waiting) [r finishLoadingWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorNetworkConnectionLost userInfo:nil]];
	[_waiting removeAllObjects];
	if (_ready) _ready(nil), _ready = nil;
}
@end

@interface TTALoader : NSObject <AVAssetResourceLoaderDelegate>
@end

@implementation TTALoader
- (BOOL)resourceLoader:(AVAssetResourceLoader *)l shouldWaitForLoadingOfRequestedResource:(AVAssetResourceLoadingRequest *)r {
	NSString *name = r.request.URL.lastPathComponent;
	TTAStream *s = name ? gStreams[name] : nil;
	if (s) return [s add:r], YES;
	NSData *file = name ? [NSData dataWithContentsOfURL:[TTAFolder() URLByAppendingPathComponent:name] options:NSDataReadingMappedIfSafe error:nil] : nil;
	if (!file) return NO;
	TTAFill(r, file.length, ^(long long x) { return (long long)file.length; }, ^(NSRange g) { return [file subdataWithRange:g]; });
	return YES;
}

- (void)resourceLoader:(AVAssetResourceLoader *)l didCancelLoadingRequest:(AVAssetResourceLoadingRequest *)r {
	[(TTAStream *)gStreams[r.request.URL.lastPathComponent] drop:r];
}
@end

// Karaoke's reference pitch needs the whole file: nil until a streamed song is cached.
NSURL *TTAudioFile(NSURL *url) {
	if (![url.scheme isEqualToString:kScheme]) return url;
	NSURL *file = [TTAFolder() URLByAppendingPathComponent:url.lastPathComponent];
	return [NSFileManager.defaultManager fileExistsAtPath:file.path] ? file : nil;
}

NSURL *TTAudioHead(NSURL *url) {
	NSURL *file = TTAudioFile(url);
	if (file || ![url.scheme isEqualToString:kScheme]) return file;
	__block NSData *d;
	dispatch_sync(TTAQueue(), ^{ d = [(TTAStream *)gStreams[url.lastPathComponent] prefix]; });
	NSURL *tmp = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[@"head-" stringByAppendingString:url.lastPathComponent]]];
	return d && [d writeToURL:tmp atomically:YES] ? tmp : nil;
}

static id (*orig_assetInit)(AVURLAsset *, SEL, NSURL *, NSDictionary *);
static id hook_assetInit(AVURLAsset *self, SEL _cmd, NSURL *url, NSDictionary *opts) {
	BOOL ours = [url.scheme isEqualToString:kScheme];
	if (ours && opts) {
		NSMutableDictionary *o = [opts mutableCopy];
		if (@available(iOS 17, *)) [o removeObjectForKey:AVURLAssetOverrideMIMETypeKey];
		opts = o;
	}
	AVURLAsset *asset = orig_assetInit(self, _cmd, url, opts);
	if (ours) {
		static TTALoader *loader;
		static dispatch_once_t once;
		dispatch_once(&once, ^{ loader = [TTALoader new]; });
		[asset.resourceLoader setDelegate:loader queue:TTAQueue()];
	}
	return asset;
}

#pragma mark - Heads

static NSURLSessionDataTask *TTAInfoTask(NSString *track, NSString *want, NSString *token, BOOL wifi, void (^done)(NSArray<NSURL *> *parts, NSDictionary *info, NSString *name, NSString *why)) {
	NSString *url = [NSString stringWithFormat:@"https://api.tidal.com/v1/tracks/%@/playbackinfo?audioquality=%@&playbackmode=STREAM&assetpresentation=FULL", track, want];
	NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
	[req setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
	req.allowsExpensiveNetworkAccess = req.allowsConstrainedNetworkAccess = !wifi;
	return [TTASession() dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
		NSInteger status = TTAAs(r, NSHTTPURLResponse.class) ? ((NSHTTPURLResponse *)r).statusCode : 0;
		NSDictionary *info = TTAAs(status == 200 && d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil, NSDictionary.class);
		NSString *b64 = TTAAs(info[@"manifest"], NSString.class), *quality = TTAAs(info[@"audioQuality"], NSString.class), *mime = TTAAs(info[@"manifestMimeType"], NSString.class);
		NSData *raw = b64 ? [[NSData alloc] initWithBase64EncodedString:b64 options:0] : nil;
		NSArray<NSURL *> *parts = !raw ? nil : [mime isEqualToString:@"application/dash+xml"] ? TTAParts(raw) : [mime isEqualToString:@"application/vnd.tidal.bts"] ? TTABTS(raw) : nil;
		if (!parts || !quality) return done(nil, nil, nil, [NSString stringWithFormat:@"%ld %@ %@ %@", (long)status, quality, mime, e.localizedDescription ?: @""]);
		NSString *ext = parts.count > 1 ? @"m4a" : parts[0].pathExtension.length ? parts[0].pathExtension : @"mp4";
		NSString *name = [NSString stringWithFormat:@"%@-%@.%@", track, quality, ext];
		NSMutableDictionary *keep = [info mutableCopy];
		[keep removeObjectForKey:@"manifest"];
		[[NSJSONSerialization dataWithJSONObject:@{ @"name": name, @"info": keep } options:0 error:nil] writeToURL:TTANote(track, want) atomically:YES];
		done(parts, info, name, nil);
	}];
}

static NSDictionary *TTATakeHead(NSString *key) {
	NSDictionary *h = gHeads[key];
	if (!h[@"name"]) return nil;
	if (CFAbsoluteTimeGetCurrent() - [h[@"at"] doubleValue] < kHeadTTL) return h;
	[gHeads removeObjectForKey:key];
	[(TTAStream *)gStreams[h[@"name"]] expire];
	return nil;
}

static void TTAEvict(void) {
	CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
	NSArray<NSString *> *keys = [gHeads keysSortedByValueUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [b[@"seen"] ?: b[@"at"] compare:a[@"seen"] ?: a[@"at"]]; }];
	[keys enumerateObjectsUsingBlock:^(NSString *k, NSUInteger i, BOOL *stop) {
		NSDictionary *h = gHeads[k];
		if (i < kHeadMax && now - [h[@"at"] doubleValue] < kHeadTTL) return;
		[gHeads removeObjectForKey:k];
		if (h[@"name"]) [(TTAStream *)gStreams[h[@"name"]] expire];
	}];
}

static NSArray<NSString *> *gRadio;

static void TTAPrefetch(NSArray<NSString *> *tracks, NSUInteger limit) {
	NSString *want = [NSUserDefaults.standardUserDefaults stringForKey:kWant];
	if (!want || atomic_load(&gHeadTracks) <= 0) return;
	tracks = [tracks subarrayWithRange:NSMakeRange(0, MIN(limit, tracks.count))];
	TTV1Token(^(NSString *token) {
		if (!token) return;
		dispatch_async(TTAQueue(), ^{
			NSNumber *now = @(CFAbsoluteTimeGetCurrent());
			NSSet<NSString *> *offline = TTADownloaded();
			NSUInteger fresh = 0;
			for (NSString *track in tracks) {
				NSString *key = [NSString stringWithFormat:@"%@-%@", track, want];
				if (gHeads[key]) {
					NSMutableDictionary *h = [gHeads[key] mutableCopy];
					h[@"seen"] = now;
					gHeads[key] = h;
					continue;
				}
				if (TTACached(track, want) || [offline containsObject:track]) continue;
				fresh++;
				gHeads[key] = @{ @"at": now, @"seen": now };
				[TTAInfoTask(track, want, token, atomic_load(&gHeadWifi), ^(NSArray<NSURL *> *parts, NSDictionary *info, NSString *name, NSString *why) {
					dispatch_async(TTAQueue(), ^{
						if (!parts) return (void)[gHeads removeObjectForKey:key];
						gHeads[key] = @{ @"name": name, @"info": info, @"parts": parts, @"at": @(CFAbsoluteTimeGetCurrent()), @"seen": now };
						[TTAStream head:parts dest:[TTAFolder() URLByAppendingPathComponent:name]];
						TTAEvict();
					});
				}) resume];
			}
			if (fresh) TTALog(@"head: fetching %lu of %lu", (unsigned long)fresh, (unsigned long)tracks.count);
			TTAEvict();
		});
	});
}

static BOOL TTAList(NSURLRequest *r) {
	NSString *path = r.URL.path;
	BOOL list = NO;
	for (NSString *end in @[ @"/items", @"/relationships/tracks", @"/toptracks", @"/pages/album", @"/pages/playlist", @"/pages/mix", @"/favorites/tracks", @"/home/feed/static", @"/view-all" ]) list = list || [path hasSuffix:end];
	return list && [r.HTTPMethod isEqualToString:@"GET"] && [r.URL.host hasSuffix:@"tidal.com"] && ![path containsString:@"/searchResults/"] && ![path containsString:@"/recommendations/"];
}

static BOOL TTASearch(NSURLRequest *r) {
	return [r.HTTPMethod isEqualToString:@"GET"] && [r.URL.host hasSuffix:@"tidal.com"] && [r.URL.path hasSuffix:@"/v2/search"] && ![r.URL.query containsString:@"types="];
}

static BOOL TTAFirstPage(NSString *path) {
	static NSMutableDictionary<NSString *, NSNumber *> *seen;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ seen = [NSMutableDictionary dictionary]; });
	CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
	@synchronized (seen) {
		NSNumber *last = seen[path];
		seen[path] = @(now);
		return !last || now - last.doubleValue > 30;
	}
}

static void TTATracks(id node, NSMutableOrderedSet<NSString *> *out, NSMutableDictionary<NSString *, NSString *> *titles, BOOL any) {
	if ([node isKindOfClass:NSArray.class]) {
		for (id x in node) TTATracks(x, out, titles, any);
		return;
	}
	NSDictionary *d = TTAAs(node, NSDictionary.class);
	if (!d) return;
	BOOL track = [[TTAAs(d[@"type"], NSString.class) lowercaseString] isEqual:@"track"];
	NSDictionary *t = track ? TTAAs(d[@"item"], NSDictionary.class) ?: TTAAs(d[@"data"], NSDictionary.class) ?: d : d;
	NSString *tid = TTAAs(t[@"id"], NSString.class) ?: [TTAAs(t[@"id"], NSNumber.class) stringValue];
	if (tid.longLongValue > 0 && (track || [d[@"type"] isEqual:@"tracks"] || (d[@"title"] && (d[@"isrc"] || (TTAAs(d[@"album"], NSDictionary.class) && d[@"duration"]))))) {
		[out addObject:tid];
		NSString *title = TTAAs(t[@"title"], NSString.class) ?: TTAAs(TTAAs(t[@"attributes"], NSDictionary.class)[@"title"], NSString.class);
		if (title.length) titles[tid] = title;
	}
	NSArray *keys = @[ @"data", @"rows", @"modules", @"pagedList", @"items", @"item", @"included" ];
	for (NSString *k in keys) TTATracks(d[k], out, titles, any);
	if (any)
		for (NSString *k in [d.allKeys sortedArrayUsingSelector:@selector(compare:)])
			if (![keys containsObject:k]) TTATracks(d[k], out, titles, any);
}

static NSString *TTAShape(id node, int depth) {
	if ([node isKindOfClass:NSArray.class]) return [NSString stringWithFormat:@"[%lu]%@", (unsigned long)[node count], [node count] && depth < 7 ? TTAShape([node firstObject], depth + 1) : @""];
	if (![node isKindOfClass:NSDictionary.class]) return @"";
	if (depth >= 7) return @"{..}";
	NSMutableArray *parts = [NSMutableArray array];
	for (NSString *k in [[node allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
		id v = node[k];
		if ([v isKindOfClass:NSString.class] && [k isEqualToString:@"type"]) [parts addObject:[NSString stringWithFormat:@"type=%@", v]];
		else if ([v isKindOfClass:NSArray.class] || [v isKindOfClass:NSDictionary.class]) [parts addObject:[k stringByAppendingString:TTAShape(v, depth + 1)]];
		else [parts addObject:k];
	}
	return [NSString stringWithFormat:@"{%@}", [parts componentsJoinedByString:@","]];
}

#pragma mark - On screen

static NSMutableDictionary<NSString *, NSMutableOrderedSet<NSString *> *> *gTitles;

static void TTAMatch(NSString *text, NSMutableOrderedSet<NSString *> *out) {
	NSOrderedSet *ids = gTitles[text];
	NSRange cut = [text rangeOfString:@" ("];
	if (!ids && cut.location != NSNotFound) ids = gTitles[[text substringToIndex:cut.location]];
	if (ids) [out unionOrderedSet:ids];
}

static void TTAVisible(UIView *v, CGRect screen, NSMutableOrderedSet<NSString *> *out, BOOL inCell) {
	if (v.hidden || v.alpha < 0.01) return;
	BOOL label = [v isKindOfClass:UILabel.class], cell = [v isKindOfClass:UICollectionViewCell.class] || [v isKindOfClass:UITableViewCell.class];
	if ((label || cell) && !CGRectIntersectsRect([v convertRect:v.bounds toView:nil], screen)) return;
	if (label) return inCell ? TTAMatch(((UILabel *)v).text ?: @"", out) : (void)0;
	if (cell) TTAMatch([v.accessibilityLabel componentsSeparatedByString:@", "].firstObject ?: @"", out);
	for (UIView *s in v.subviews) TTAVisible(s, screen, out, inCell || cell);
}

static NSUInteger TTAScan(UIView *root) {
	NSMutableOrderedSet<NSString *> *ids = [NSMutableOrderedSet orderedSet];
	if (root.window) TTAVisible(root, CGRectIntersection(root.window.bounds, [root convertRect:root.bounds toView:nil]), ids, NO);
	else
		for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
			if ([scene isKindOfClass:UIWindowScene.class])
				for (UIWindow *w in ((UIWindowScene *)scene).windows) TTAVisible(w, w.bounds, ids, NO);
	if (ids.count) TTAPrefetch(ids.array, kHeadScreen);
	return ids.count;
}

static void TTATitles(NSDictionary<NSString *, NSString *> *titles, NSArray<NSString *> *first, BOOL search) {
	if (!gTitles || gTitles.count > 5000) gTitles = [NSMutableDictionary dictionary];
	[titles enumerateKeysAndObjectsUsingBlock:^(NSString *tid, NSString *title, BOOL *stop) {
		if (!gTitles[title]) gTitles[title] = [NSMutableOrderedSet orderedSet];
		[gTitles[title] addObject:tid];
	}];
	if (!first) return;
	static NSUInteger typed;
	NSUInteger mine = search ? ++typed : 0;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (search ? 2 : 1) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
		if (search && mine != typed) return;
		NSUInteger n = TTAScan(nil);
		TTALog(@"head: %lu on screen", (unsigned long)n);
		if (!n) TTAPrefetch(first, (NSUInteger)atomic_load(&gHeadTracks));
	});
}

#pragma mark - Play queue

static NSMutableDictionary<NSString *, id> *gQueueOrig;

static NSString *TTAQTitle(id x) {
	id t = [x respondsToSelector:@selector(title)] ? [x performSelector:@selector(title)] : nil;
	return [t isKindOfClass:NSString.class] ? t : nil;
}

static NSString *TTAQDescribe(id x) {
	if (![x isKindOfClass:NSArray.class]) return x ? NSStringFromClass([x class]) : @"nil";
	NSMutableArray *names = [NSMutableArray array];
	for (id i in [x subarrayWithRange:NSMakeRange(0, MIN(3, [x count]))]) [names addObject:TTAQTitle(i) ?: NSStringFromClass([i class])];
	return [NSString stringWithFormat:@"%lu [%@]", (unsigned long)[x count], [names componentsJoinedByString:@", "]];
}

static _Atomic double gEndedAt, gNextAt, gReplacedAt;

static long TTAQLong(id o, SEL sel) {
	return [o respondsToSelector:sel] ? ((long (*)(id, SEL))objc_msgSend)(o, sel) : -1;
}

static id TTAQItem(id queue, long i) {
	return [queue respondsToSelector:@selector(itemAtIndex:)] ? ((id (*)(id, SEL, long))objc_msgSend)(queue, @selector(itemAtIndex:), i) : nil;
}

static uintptr_t TTAQPosition(id queue, uintptr_t pos) {
	CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
	if (now - atomic_load(&gReplacedAt) > 1 || (now - atomic_load(&gEndedAt) > 3 && now - atomic_load(&gNextAt) > 3)) return pos;
	if (!NSThread.isMainThread) return TTALog(@"queue: autoplay position set off the main thread"), pos;
	long count = TTAQLong(queue, @selector(itemsCount));
	if (count <= 0 || (long)pos < 0 || (long)pos >= count) return pos;
	NSMutableArray<NSArray *> *known = [NSMutableArray array];
	for (long i = 0; i < count; i++) [known addObject:gTitles[TTAQTitle(TTAQItem(queue, i)) ?: @""].array ?: @[]];
	NSString *want = [NSUserDefaults.standardUserDefaults stringForKey:kWant];
	NSMutableArray<NSNumber *> *ready = [NSMutableArray array], *at = [NSMutableArray array];
	__block NSUInteger inMix = 0;
	dispatch_sync(TTAQueue(), ^{
		NSSet *mix = [NSSet setWithArray:gRadio ?: @[]];
		[known enumerateObjectsUsingBlock:^(NSArray *cands, NSUInteger i, BOOL *stop) {
			NSString *tid = nil;
			for (NSString *c in cands) if ([mix containsObject:c]) { tid = c; break; }
			[at addObject:tid ? @([gRadio indexOfObject:tid]) : @-1];
			if (!tid) return;
			inMix++;
			if (want && [at.lastObject integerValue] > 0 && ([gHeads[[NSString stringWithFormat:@"%@-%@", tid, want]][@"name"] length] || TTACached(tid, want))) [ready addObject:@(i)];
		}];
	});
	if (inMix * 10 < (NSUInteger)count * 9) return pos;
	if ([ready containsObject:@(pos)]) return TTALog(@"queue: autoplay opens at %lu (#%@ of the mix), head ready", (unsigned long)pos, at[pos]), pos;
	if (!ready.count) return TTALog(@"queue: autoplay opens at %lu (#%@ of the mix), no head ready", (unsigned long)pos, at[pos]), pos;
	NSUInteger pick = ready[arc4random_uniform((uint32_t)ready.count)].unsignedIntegerValue;
	TTALog(@"queue: autoplay opens at %lu (#%@ of the mix, head ready, %lu ready) instead of %lu (#%@)", (unsigned long)pick, at[pick], (unsigned long)ready.count, (unsigned long)pos, at[pos]);
	return pick;
}

static uintptr_t TTAQHook(id self, SEL _cmd, uintptr_t a, uintptr_t b, uintptr_t c, uintptr_t d) {
	NSString *sel = NSStringFromSelector(_cmd);
	IMP orig = [gQueueOrig[sel] pointerValue];
	char type = method_getTypeEncoding(class_getInstanceMethod(object_getClass(self), _cmd))[0];
	char arg = [gQueueOrig[[sel stringByAppendingString:@" @"]] charValue];
	if ([sel hasPrefix:@"setPosition"]) a = TTAQPosition(self, a);
	if ([sel hasPrefix:@"replacePlayQueueItems"] || [sel hasPrefix:@"setPlayQueueItems"]) atomic_store(&gReplacedAt, CFAbsoluteTimeGetCurrent());
	if ([sel hasPrefix:@"playNextItem"]) atomic_store(&gNextAt, CFAbsoluteTimeGetCurrent());
	uintptr_t r = ((uintptr_t (*)(id, SEL, uintptr_t, uintptr_t, uintptr_t, uintptr_t))orig)(self, _cmd, a, b, c, d);
	NSString *what = ![sel containsString:@":"] ? @"" : arg == '@' ? TTAQDescribe((__bridge id)(void *)a) : [NSString stringWithFormat:@"%ld", (long)a];
	NSString *after = @"";
	if ([sel isEqualToString:@"setPlayQueueItems:"] || [sel hasPrefix:@"setPosition"] || [sel hasPrefix:@"playCurrentItem"])
		after = [NSString stringWithFormat:@", now at %ld %@", TTAQLong(self, @selector(currentPosition)), TTAQTitle(TTAQItem(self, TTAQLong(self, @selector(currentPosition)))) ?: @"-"];
	if ([sel isEqualToString:@"showAutoPlayStartedAlert"]) after = [NSString stringWithFormat:@", shuffle %ld", TTAQLong(self, @selector(isUsingShuffle)) & 0xff];
	TTALog(@"queue: %s %@ %@%@%@", class_getName(object_getClass(self)), sel, what, type == 'B' || type == 'c' ? (r & 0xff ? @" -> yes" : @" -> no") : @"", after);
	return r;
}

static void TTAQSetup(void) {
	gQueueOrig = [NSMutableDictionary dictionary];
	[NSNotificationCenter.defaultCenter addObserverForName:AVPlayerItemDidPlayToEndTimeNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
		if (objc_getAssociatedObject(n.object, &kURIKey)) atomic_store(&gEndedAt, CFAbsoluteTimeGetCurrent());
	}];
	NSDictionary *want = @{
		@"_TtC4WiMP16PlayQueueManager": @[ @"startLoadingAutoPlayIfNeeded", @"dataLoadedWithItems:source:options:", @"showAutoPlayStartedAlert" ],
		@"_TtC4WiMP14LocalPlayQueue": @[ @"setPlayQueueItems:", @"replacePlayQueueItemsWith:options:completion:", @"sourceDataLoadedWithOptions:", @"shuffleStateDidChange", @"setPosition:", @"setPositionAndPlay:interaction:", @"playCurrentItemWithInteraction:isNext:", @"playNextItemWithInteraction:" ],
	};
	for (NSString *name in want) {
		Class c = objc_getClass(name.UTF8String);
		for (NSString *sel in want[name]) {
			Method m = c ? class_getInstanceMethod(c, NSSelectorFromString(sel)) : NULL;
			if (!m) {
				TTALog(@"queue: no %@ on %@", sel, name);
				continue;
			}
			unsigned n = method_getNumberOfArguments(m);
			char ret[8], arg[8];
			method_getReturnType(m, ret, sizeof ret);
			BOOL ok = n <= 6 && !strchr("fd{(", ret[0]);
			for (unsigned i = 2; i < n && ok; i++) {
				method_getArgumentType(m, i, arg, sizeof arg);
				ok = !strchr("fd{(", arg[0]);
				if (i == 2) gQueueOrig[[sel stringByAppendingString:@" @"]] = @(arg[0]);
			}
			if (!ok) {
				TTALog(@"queue: %@ takes %s, not hooked", sel, method_getTypeEncoding(m));
				continue;
			}
			gQueueOrig[sel] = [NSValue valueWithPointer:method_setImplementation(m, (IMP)TTAQHook)];
		}
	}
}

#pragma mark - Recent searches

static id TTARecentValue(id v, NSArray *objects) {
	if (!objects || ![NSStringFromClass([v class]) containsString:@"UID"]) return v;
	NSRange r = [[v description] rangeOfString:@"value = "];
	NSInteger i = r.location == NSNotFound ? -1 : [[[v description] substringFromIndex:NSMaxRange(r)] integerValue];
	return i >= 0 && i < (NSInteger)objects.count ? objects[i] : nil;
}

static NSString *TTARecentString(id v) {
	return [v isKindOfClass:NSString.class] ? v : [v isKindOfClass:NSNumber.class] ? [v stringValue] : nil;
}

static void TTARecentWalk(id node, NSArray *objects, NSMutableOrderedSet<NSString *> *ids, NSMutableDictionary<NSString *, NSString *> *titles) {
	if ([node isKindOfClass:NSArray.class]) {
		for (id x in node) TTARecentWalk(x, objects, ids, titles);
		return;
	}
	if (![node isKindOfClass:NSDictionary.class]) return;
	NSDictionary *d = node;
	NSString *type = [TTARecentString(TTARecentValue(d[@"type"], objects)) lowercaseString];
	NSString *tid = TTARecentString(TTARecentValue(d[@"itemId"] ?: d[@"id"], objects));
	NSString *album = TTARecentString(TTARecentValue(d[@"albumId"], objects));
	NSString *title = TTARecentString(TTARecentValue(d[@"title"], objects));
	BOOL numeric = [type rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location == NSNotFound;
	BOOL track = [type containsString:@"track"] || (numeric && album.longLongValue > 0 && ![album isEqual:tid]);
	if (tid.longLongValue > 0 && track && ![type containsString:@"video"]) {
		[ids addObject:tid];
		if (title.length) titles[tid] = title;
	}
	if (!objects)
		for (id v in d.allValues) TTARecentWalk(v, nil, ids, titles);
}

static void TTARecent(void) {
	static CFAbsoluteTime last;
	if (CFAbsoluteTimeGetCurrent() - last < 30 || atomic_load(&gHeadTracks) <= 0) return;
	last = CFAbsoluteTimeGetCurrent();
	Class helper = objc_getClass("_TtC4WiMP15DirectoryHelper");
	id path = [helper respondsToSelector:@selector(searchHistoryPath)] ? [helper performSelector:@selector(searchHistoryPath)] : [helper instancesRespondToSelector:@selector(searchHistoryPath)] ? [[helper new] performSelector:@selector(searchHistoryPath)] : nil;
	NSString *file = [path isKindOfClass:NSURL.class] ? [path path] : path;
	if (![file isKindOfClass:NSString.class]) return TTALog(@"recent: no history path (%@)", [path class]);
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
		NSData *d = [NSData dataWithContentsOfFile:file];
		if (!d) return TTALog(@"recent: nothing at %@", file.lastPathComponent);
		NSMutableOrderedSet<NSString *> *ids = [NSMutableOrderedSet orderedSet];
		NSMutableDictionary<NSString *, NSString *> *titles = [NSMutableDictionary dictionary];
		id doc = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
		NSArray *objects = nil;
		if (doc) TTARecentWalk(doc, nil, ids, titles);
		else {
			doc = [NSPropertyListSerialization propertyListWithData:d options:0 format:NULL error:nil];
			objects = TTAAs(TTAAs(doc, NSDictionary.class)[@"$objects"], NSArray.class);
			for (id o in objects) TTARecentWalk(o, objects, ids, titles);
		}
		TTALog(@"recent: %lu songs in %@ (%lu bytes, %@)", (unsigned long)ids.count, file.lastPathComponent, (unsigned long)d.length, objects ? @"archive" : doc ? @"json" : @"unknown");
		if (!ids.count) {
			id sample = doc;
			for (id o in objects) if ([o isKindOfClass:NSDictionary.class] && o[@"title"]) { sample = o; break; }
			NSMutableArray *parts = [NSMutableArray array];
			if (objects && [sample isKindOfClass:NSDictionary.class])
				for (NSString *k in [sample allKeys]) [parts addObject:[NSString stringWithFormat:@"%@=%@", k, [[TTARecentValue(sample[k], objects) description] substringToIndex:MIN(24, [[TTARecentValue(sample[k], objects) description] length])]]];
			TTALog(@"recent: shape %@", objects ? [parts componentsJoinedByString:@","] : TTAShape(doc, 0));
			return;
		}
		dispatch_async(dispatch_get_main_queue(), ^{ TTATitles(titles, nil, NO); });
		TTAPrefetch(ids.array, (NSUInteger)atomic_load(&gHeadTracks));
	});
}

static NSInteger (*orig_suggestRows)(id, SEL, UITableView *, NSInteger);
static NSInteger hook_suggestRows(id self, SEL _cmd, UITableView *table, NSInteger section) {
	TTARecent();
	return orig_suggestRows(self, _cmd, table, section);
}

static __weak UIScrollView *gScrolled;
static CFTimeInterval gScrollAt;
static BOOL gSettling;

static void TTASettle(void) {
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
		if (CFAbsoluteTimeGetCurrent() - gScrollAt < 0.3) return TTASettle();
		gSettling = NO;
		if (gScrolled) TTAScan(gScrolled);
	});
}

static void (*orig_setOffset)(UIScrollView *, SEL, CGPoint);
static void hook_setOffset(UIScrollView *self, SEL _cmd, CGPoint p) {
	orig_setOffset(self, _cmd, p);
	if (!gTitles.count || !([self isKindOfClass:UICollectionView.class] || [self isKindOfClass:UITableView.class])) return;
	gScrolled = self, gScrollAt = CFAbsoluteTimeGetCurrent();
	if (!gSettling) gSettling = YES, TTASettle();
}

#pragma mark - Interception

@interface TTAProtocol : NSURLProtocol
@property (atomic) BOOL stopped;
@end

@implementation TTAProtocol {
	NSMutableArray<NSURLSessionTask *> *_tasks;
	id _runLoop;
	NSArray *_modes;
}

+ (BOOL)canInitWithRequest:(NSURLRequest *)r {
	return ![NSURLProtocol propertyForKey:kHandled inRequest:r] && (TTAManifest(r) || (atomic_load(&gHeadTracks) > 0 && (TTAList(r) || TTASearch(r))));
}
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)r { return r; }

- (void)startLoading {
	_tasks = [NSMutableArray array];
	_runLoop = (__bridge id)CFRunLoopGetCurrent();
	NSString *mode = CFBridgingRelease(CFRunLoopCopyCurrentMode(CFRunLoopGetCurrent()));
	_modes = mode ? @[ mode, NSRunLoopCommonModes ] : @[ NSRunLoopCommonModes ];

	NSMutableURLRequest *req = [self.request mutableCopy];
	[NSURLProtocol setProperty:@YES forKey:kHandled inRequest:req];
	if (!TTAManifest(req)) return [self list:req];
	NSString *track = TTAPlaybackTrack(req);
	if (track && TTAWantsV1()) return [self v1:track original:req];
	[self send:req];
}

- (void)run:(NSURLSessionTask *)task {
	@synchronized (self) {
		[_tasks addObject:task];
	}
	[task resume];
}

- (void)send:(NSURLRequest *)req {
	if (self.stopped) return;
	[self run:[TTASession() dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
		BOOL ok = TTAAs(r, NSHTTPURLResponse.class) && ((NSHTTPURLResponse *)r).statusCode == 200;
		NSString *track = TTAPlaybackTrack(req);
		dispatch_block_t tidal = ^{ [self reply:ok ? TTARewrite(d, NO) : d response:r error:e]; };
		if (!track || !gSource || !r || !TTABlocked(r, d) || self.stopped) return tidal();
		gSource(track, req, ^(NSArray<NSURL *> *parts, NSDictionary *info) {
			if (!parts.count) return tidal();
			TTALog(@"%@: TIDAL won't stream it, playing %@", track, parts[0].host);
			NSString *ext = info[@"ext"] ?: @"flac";
			BOOL flac = [ext isEqualToString:@"flac"];
			[self play:track parts:parts info:info name:[NSString stringWithFormat:@"%@-source.%@", track, flac ? @"flac.m4a" : ext] remux:flac original:req fallback:tidal];
		});
	}]];
}

- (void)list:(NSMutableURLRequest *)req {
	// our session keeps no cache, so a 304 would reach the app with an empty body
	[req setValue:nil forHTTPHeaderField:@"If-None-Match"];
	[req setValue:nil forHTTPHeaderField:@"If-Modified-Since"];
	[self run:[TTASession() dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
		[self reply:d response:r error:e];
		if (!d || ((NSHTTPURLResponse *)TTAAs(r, NSHTTPURLResponse.class)).statusCode != 200) return;
		NSMutableOrderedSet<NSString *> *ids = [NSMutableOrderedSet orderedSet];
		NSMutableDictionary<NSString *, NSString *> *titles = [NSMutableDictionary dictionary];
		id doc = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
		BOOL search = TTASearch(req);
		if (search) {
			NSDictionary *res = TTAAs(doc, NSDictionary.class);
			NSMutableArray *found = [NSMutableArray array];
			for (NSDictionary *hit in TTAAs(res[@"topHits"], NSArray.class))
				if ([TTAAs(hit, NSDictionary.class)[@"type"] isEqual:@"TRACKS"] && hit[@"value"]) [found addObject:hit[@"value"]];
			[found addObject:TTAAs(TTAAs(res[@"tracks"], NSDictionary.class)[@"items"], NSArray.class) ?: @[]];
			doc = found;
		}
		TTATracks(doc, ids, titles, NO);
		if (!ids.count) {
			TTATracks(doc, ids, titles, YES);
			if (ids.count) TTALog(@"head: %lu songs only outside the usual keys in %@", (unsigned long)ids.count, req.URL.path);
		}
		if (!ids.count) {
			NSString *shape = TTAShape(doc, 0);
			TTALog(@"head: no songs in %@ (%lu bytes)", req.URL.path, (unsigned long)d.length);
			for (NSUInteger i = 0; d.length > 1000 && i < shape.length; i += 800) TTALog(@"head: shape %@", [shape substringWithRange:NSMakeRange(i, MIN(800, shape.length - i))]);
			return;
		}
		BOOL first = search || TTAFirstPage(req.URL.path);
		TTALog(@"head: %lu songs, %lu titles in %@", (unsigned long)ids.count, (unsigned long)titles.count, req.URL.path);
		dispatch_async(dispatch_get_main_queue(), ^{ TTATitles(titles, first ? ids.array : nil, search); });
		if ([req.URL.path hasSuffix:@"/pages/mix"]) {
			dispatch_async(TTAQueue(), ^{ gRadio = ids.array; });
			TTAPrefetch(ids.array, (NSUInteger)atomic_load(&gHeadTracks));
		}
	}]];
}

- (void)play:(NSString *)track parts:(NSArray<NSURL *> *)parts info:(NSDictionary *)info name:(NSString *)name remux:(BOOL)remux original:(NSURLRequest *)orig fallback:(dispatch_block_t)fallback {
	NSURL *dest = [TTAFolder() URLByAppendingPathComponent:name];
	void (^answer)(NSURL *) = ^(NSURL *uri) {
		[self reply:TTARewrite(TTAV1Manifest(track, info, uri.absoluteString), YES)
		    response:[[NSHTTPURLResponse alloc] initWithURL:orig.URL statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:@{ @"Content-Type": @"application/vnd.api+json" }]
		       error:nil];
	};
	if ([NSFileManager.defaultManager fileExistsAtPath:dest.path]) {
		[NSFileManager.defaultManager setAttributes:@{ NSFileModificationDate: NSDate.date } ofItemAtPath:dest.path error:nil];
		return answer(dest);
	}
	if (!parts.count) return fallback();
	[TTAStream open:parts dest:dest remux:remux ready:^(NSURL *uri) {
		if (uri) return answer(uri);
		TTALog(@"stream failed for %@, using TIDAL's answer", name);
		fallback();
	}];
}

- (void)v1:(NSString *)track original:(NSURLRequest *)orig {
	NSString *want = TTAQuality(orig.URL);
	if (![want isEqualToString:[NSUserDefaults.standardUserDefaults stringForKey:kWant]]) [NSUserDefaults.standardUserDefaults setObject:want forKey:kWant];
	dispatch_block_t tidal = ^{ [self send:orig]; };
	dispatch_async(TTAQueue(), ^{
		NSUInteger at = [gRadio indexOfObject:track];
		if (gRadio && at != NSNotFound) TTALog(@"head: %@ is #%lu of %lu in the last mix", track, (unsigned long)at, (unsigned long)gRadio.count);
	});
	NSDictionary *hit = TTACached(track, want);
	if (hit) {
		TTALog(@"%@: from cache %@", track, hit[@"name"]);
		return [self play:track parts:@[] info:hit[@"info"] name:hit[@"name"] remux:NO original:orig fallback:tidal];
	}
	__block NSDictionary *head;
	dispatch_sync(TTAQueue(), ^{ head = TTATakeHead([NSString stringWithFormat:@"%@-%@", track, want]); });
	if (head) return [self play:track parts:head[@"parts"] info:head[@"info"] name:head[@"name"] remux:NO original:orig fallback:tidal];
	TTV1Token(^(NSString *t) {
		if (!t) {
			TTALog(@"%@: no Secondary Login, playing TIDAL's stream", track);
			return tidal();
		}
		if (self.stopped) return;
		[self run:TTAInfoTask(track, want, t, NO, ^(NSArray<NSURL *> *parts, NSDictionary *info, NSString *name, NSString *why) {
			if (!parts) {
				TTALog(@"v1 failed for %@ (%@), using TIDAL's stream", track, why);
				return tidal();
			}
			[self play:track parts:parts info:info name:name remux:NO original:orig fallback:tidal];
		})];
	});
}

- (void)reply:(NSData *)body response:(NSURLResponse *)response error:(NSError *)error {
	NSHTTPURLResponse *http = TTAAs(response, NSHTTPURLResponse.class);
	if (http) {
		NSMutableDictionary *headers = [NSMutableDictionary dictionary];
		[http.allHeaderFields enumerateKeysAndObjectsUsingBlock:^(NSString *k, id v, BOOL *stop) {
			if ([k caseInsensitiveCompare:@"Content-Encoding"] && [k caseInsensitiveCompare:@"Content-Length"]) headers[k] = v;
		}];
		headers[@"Content-Length"] = @(body.length).stringValue;
		response = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:http.statusCode HTTPVersion:@"HTTP/1.1" headerFields:headers];
	}
	CFRunLoopPerformBlock((__bridge CFRunLoopRef)_runLoop, (__bridge CFTypeRef)_modes, ^{
		if (self.stopped) return;
		if (error || !response) return [self.client URLProtocol:self didFailWithError:error ?: [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorBadServerResponse userInfo:nil]];
		[self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
		if (body.length) [self.client URLProtocol:self didLoadData:body];
		[self.client URLProtocolDidFinishLoading:self];
	});
	CFRunLoopWakeUp((__bridge CFRunLoopRef)_runLoop);
}

- (void)stopLoading {
	self.stopped = YES;
	@synchronized (self) {
		for (NSURLSessionTask *t in _tasks) [t cancel];
	}
}
@end

#pragma mark - Tap

typedef struct {
	CFStringRef uri;
	void *ctx[kMaxStages];
	unsigned ch;
	BOOL ok;
	double rate;
	float *done[kMaxChannels];
	long long head, holdAt;
	size_t cap, len;
	_Atomic bool paused;
	bool holding;
} TTATap;

static _Atomic int gReplays;
static _Atomic double gPrepFrom, gPrepTo;

typedef struct {
	double host, time;
	unsigned n, skip;
	char kind;
	float in, out;
} TTADiag;
static TTADiag gDiag[512];
static _Atomic unsigned gDiagN;

static double TTANow(void) {
	static mach_timebase_info_data_t tb;
	if (!tb.denom) mach_timebase_info(&tb);
	return (double)mach_absolute_time() * tb.numer / tb.denom / 1e9;
}

static float TTAPeak(float **p, unsigned ch, unsigned stride, long long from, long long to) {
	float m = 0;
	for (unsigned c = 0; c < ch; c++)
		for (long long i = from; i < to; i++) m = fmaxf(m, fabsf(p[c][i * stride]));
	return m;
}

static size_t TTASlot(const TTATap *t, long long i) {
	long long m = i % (long long)t->cap;
	return (size_t)(m < 0 ? m + (long long)t->cap : m);
}

static void TTATapInit(MTAudioProcessingTapRef tap, void *info, void **storage) {
	TTATap *t = calloc(1, sizeof *t);
	t->uri = CFRetain(info);
	*storage = t;
}

static void TTATapUnprepare(MTAudioProcessingTapRef tap) {
	TTATap *t = MTAudioProcessingTapGetStorage(tap);
	for (unsigned i = 0; i < gCount; i++)
		if (t->ctx[i]) gStages[i].free(t->ctx[i]), t->ctx[i] = NULL;
	for (unsigned c = 0; c < kMaxChannels; c++) free(t->done[c]), t->done[c] = NULL;
	t->ok = NO, t->len = 0, t->holding = false;
}

static void TTATapFinalize(MTAudioProcessingTapRef tap) {
	TTATapUnprepare(tap);
	TTATap *t = MTAudioProcessingTapGetStorage(tap);
	CFRelease(t->uri);
	free(t);
}

static void TTATapPrepare(MTAudioProcessingTapRef tap, CMItemCount max, const AudioStreamBasicDescription *f) {
	TTATap *t = MTAudioProcessingTapGetStorage(tap);
	atomic_store(&gPrepFrom, TTANow());
	t->ch = f->mChannelsPerFrame;
	t->rate = f->mSampleRate, t->len = 0, t->holding = false;
	t->ok = (f->mFormatFlags & kAudioFormatFlagIsFloat) && f->mBitsPerChannel == 32 && t->ch && t->ch <= kMaxChannels && t->rate > 0;
	if (!t->ok) return TTALog(@"tap: can't process %u-bit %u ch audio (flags %x)", (unsigned)f->mBitsPerChannel, t->ch, (unsigned)f->mFormatFlags);
	t->cap = (size_t)MAX(2 * max, 8192);
	for (unsigned c = 0; c < t->ch; c++) t->done[c] = calloc(t->cap, sizeof(float));
	for (unsigned i = 0; i < gCount; i++) t->ctx[i] = gStages[i].prepare((__bridge NSString *)t->uri, f->mSampleRate, t->ch, (unsigned)max);
	atomic_store(&gPrepTo, TTANow());
}

static void TTATapProcess(MTAudioProcessingTapRef tap, CMItemCount n, MTAudioProcessingTapFlags flags, AudioBufferList *bufs, CMItemCount *outN, MTAudioProcessingTapFlags *outFlags) {
	CMTimeRange range = kCMTimeRangeInvalid;
	if (MTAudioProcessingTapGetSourceAudio(tap, n, bufs, outFlags, &range, outN)) return;
	TTATap *t = MTAudioProcessingTapGetStorage(tap);
	if (!t->ok) return;
	double time = CMTIME_IS_NUMERIC(range.start) ? CMTimeGetSeconds(range.start) : NAN;
	long long s = isfinite(time) ? llround(time * t->rate) : t->head, frames = *outN, skip = 0;
	if (t->len && llabs(s - t->head) <= 2) s = t->head;
	BOOL start = (*outFlags & kMTAudioProcessingTapFlag_StartOfStream) != 0;
	if (!start && t->len && (s < t->head - (long long)t->len || s > t->head + llround(0.05 * t->rate))) start = YES;
	// A paused AVPlayer keeps re-rendering its last chunk: replay what the stages made of it instead of a reset (silent Karaoke delay on resume).
	// Only the last chunk, so QuickSeek's re-render before its target still resets and goes through the gate.
	if (start || !t->len || s > t->head) t->len = 0, t->head = s;
	else if ((skip = MIN(frames, t->head - s))) atomic_fetch_add(&gReplays, 1);
	float *p[kMaxChannels];
	BOOL split = bufs->mNumberBuffers >= t->ch;
	unsigned stride = split ? 1 : t->ch;
	for (unsigned c = 0; c < t->ch; c++) p[c] = split ? bufs->mBuffers[c].mData : (float *)bufs->mBuffers[0].mData + c;
	float in = TTAPeak(p, t->ch, stride, 0, frames);
	unsigned dk = atomic_fetch_add(&gDiagN, 1) % 512;
	// Paused, AVPlayer renders silence at the next position until audio comes back; fed to the stages it would come out as a gap after resume.
	BOOL hold = !start && in <= 1e-5f && (t->holding ? s == t->holdAt : atomic_load(&t->paused) && s == t->head);
	gDiag[dk] = (TTADiag){ TTANow(), time, (unsigned)frames, (unsigned)skip, hold ? 'H' : start ? 'R' : skip ? 'P' : ':', in, 0 };
	if ((t->holding = hold)) return (void)(t->holdAt = s);
	for (long long i = 0; i < skip; i++)
		for (unsigned c = 0; c < t->ch; c++) p[c][i * stride] = t->done[c][TTASlot(t, s + i)];
	if (skip == frames) return (void)(gDiag[dk].out = TTAPeak(p, t->ch, stride, 0, frames));
	float *q[kMaxChannels];
	for (unsigned c = 0; c < t->ch; c++) q[c] = p[c] + skip * stride;
	for (unsigned i = 0; i < gCount; i++)
		if (t->ctx[i]) gStages[i].process(t->ctx[i], q, stride, (size_t)(frames - skip), start, isfinite(time) ? time + skip / t->rate : NAN);
	for (long long i = skip; i < frames; i++)
		for (unsigned c = 0; c < t->ch; c++) t->done[c][TTASlot(t, s + i)] = p[c][i * stride];
	t->head = s + frames, t->len = (size_t)frames;
	gDiag[dk].out = TTAPeak(p, t->ch, stride, 0, frames);
}

// Exported for TidalQuickSeek (dlsym): the tap's stages on audio that doesn't come from AVPlayer
void *TTAudioChainNew(NSString *uri, double rate, unsigned ch, unsigned maxFrames) {
	if (!uri || !ch || ch > kMaxChannels) return NULL;
	TTATap *t = calloc(1, sizeof *t);
	t->uri = CFBridgingRetain([uri copy]);
	t->ch = ch, t->ok = YES;
	for (unsigned i = 0; i < gCount; i++) t->ctx[i] = gStages[i].prepare(uri, rate, ch, maxFrames);
	return t;
}

void TTAudioChainRun(void *chain, float **p, unsigned stride, size_t frames, BOOL start) {
	TTATap *t = chain;
	for (unsigned i = 0; t && i < gCount; i++)
		if (t->ctx[i]) gStages[i].process(t->ctx[i], p, stride, frames, start, NAN);
}

void TTAudioChainFree(void *chain) {
	TTATap *t = chain;
	if (!t) return;
	for (unsigned i = 0; i < gCount; i++)
		if (t->ctx[i]) gStages[i].free(t->ctx[i]);
	CFRelease(t->uri);
	free(t);
}

static AVAudioMix *TTAMix(AVPlayerItem *item, AVAudioMix *mix) {
	NSString *uri = objc_getAssociatedObject(item, &kURIKey) ?: ((AVURLAsset *)TTAAs(item.asset, AVURLAsset.class)).URL.absoluteString;
	NSNumber *track = objc_getAssociatedObject(item, &kTrackKey);
	if (!uri || !track) return mix;
	// TIDAL's crossfade sets a new volume ramp mix on every queue change; a new tap there rebuilds the audio chain and drops 1-2 s
	id tap = objc_getAssociatedObject(item, &kTapKey);
	if (!tap) {
		MTAudioProcessingTapCallbacks cb = { kMTAudioProcessingTapCallbacksVersion_0, (__bridge void *)uri, TTATapInit, TTATapFinalize, TTATapPrepare, TTATapUnprepare, TTATapProcess };
		MTAudioProcessingTapRef t;
		if (MTAudioProcessingTapCreate(kCFAllocatorDefault, &cb, kMTAudioProcessingTapCreationFlag_PreEffects, &t)) return mix;
		tap = CFBridgingRelease(t);
		objc_setAssociatedObject(item, &kTapKey, tap, OBJC_ASSOCIATION_RETAIN);
	}
	AVMutableAudioMixInputParameters *p = [mix.inputParameters.firstObject mutableCopy] ?: [AVMutableAudioMixInputParameters audioMixInputParameters];
	p.trackID = track.intValue;
	p.audioTapProcessor = (__bridge MTAudioProcessingTapRef)tap;
	AVMutableAudioMix *out = [AVMutableAudioMix audioMix];
	out.inputParameters = @[ p ];
	return out;
}

static void (*orig_setAudioMix)(AVPlayerItem *, SEL, AVAudioMix *);
static void hook_setAudioMix(AVPlayerItem *self, SEL _cmd, AVAudioMix *mix) { orig_setAudioMix(self, _cmd, TTAMix(self, mix)); }

// The next song is queued minutes ahead (a local file counts as fully downloaded), long before AVQueuePlayer opens it,
// so its item.tracks stay empty: take the track from the file itself.
static void TTAAttach(AVPlayerItem *item) {
	__weak AVPlayerItem *weak = item;
	[item.asset loadTracksWithMediaType:AVMediaTypeAudio completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *e) {
		AVAssetTrack *track = tracks.firstObject;
		dispatch_async(dispatch_get_main_queue(), ^{
			AVPlayerItem *it = weak;
			if (!it) return TTALog(@"tap: item gone before its tracks loaded (%@ %ld)", e.domain, (long)e.code);
			if (!track) return TTALog(@"tap: no audio track (%@ %ld, %@), item %ld %@", e.domain, (long)e.code, e.userInfo[NSUnderlyingErrorKey], (long)it.status, it.error);
			if (track.trackID == [objc_getAssociatedObject(it, &kTrackKey) intValue]) return;
			objc_setAssociatedObject(it, &kTrackKey, @(track.trackID), OBJC_ASSOCIATION_RETAIN);
			it.audioMix = it.audioMix;
			TTALog(@"tap: moved to track %d", track.trackID);
		});
	}];
}

@interface TTAFormatGroup : AVDateRangeMetadataGroup
@end

@implementation TTAFormatGroup
- (NSString *)classifyingLabel { return @"com.tidal.format"; }
@end

static char kCollectorKey, kObserverKey;

// TIDAL keeps no bit depth for downloads, so read it from the file's FLAC STREAMINFO.
static NSDictionary *TTAFileMeta(NSURL *u) {
	NSFileHandle *f = [NSFileHandle fileHandleForReadingFromURL:u error:nil];
	NSData *d = [f readDataUpToLength:65536 error:nil];
	[f closeFile];
	const uint8_t *b = d.bytes, *end = b + d.length, *si = NULL;
	if (d.length >= 42 && !memcmp(b, "fLaC", 4) && !(b[4] & 0x7F)) si = b + 8;
	else {
		const uint8_t *box = d.length ? memmem(b, d.length, "dfLa", 4) : NULL;
		if (box && box + 46 <= end && !(box[8] & 0x7F) && !box[9] && !box[10] && box[11] == 34) si = box + 12;
	}
	if (!si) return nil;
	unsigned rate = si[10] << 12 | si[11] << 4 | si[12] >> 4, bits = ((si[12] & 1) << 4 | si[13] >> 4) + 1;
	return rate ? @{ @"format": bits > 16 || rate > 48000 ? @"FLAC_HIRES" : @"FLAC", @"sampleRate": @(rate), @"bitDepth": @(bits) } : nil;
}

static void TTADeliver(AVPlayerItem *item, BOOL now) {
	AVPlayerItemMetadataCollector *mc = objc_getAssociatedObject(item, &kCollectorKey);
	NSString *uri = ((AVURLAsset *)TTAAs(item.asset, AVURLAsset.class)).URL.absoluteString;
	NSDictionary *meta = objc_getAssociatedObject(item, &kMetaKey);
	if (!meta) @synchronized (gV1) {
			meta = uri ? gV1[uri] : nil;
		}
	id d = mc.delegate;
	if (!meta[@"format"] || !d) return;
	if (now) TTALog(@"format %@: %@ %@/%@ at play", uri.lastPathComponent, meta[@"format"], meta[@"sampleRate"], meta[@"bitDepth"]);
	NSMutableArray *mis = [NSMutableArray array];
	for (NSArray *kv in @[ @[ @"X-COM-TIDAL-FORMAT", meta[@"format"] ], @[ @"X-COM-TIDAL-SAMPLE-RATE", meta[@"sampleRate"] ?: NSNull.null ], @[ @"X-COM-TIDAL-SAMPLE-DEPTH", meta[@"bitDepth"] ?: NSNull.null ] ]) {
		if (kv[1] == NSNull.null) continue;
		AVMutableMetadataItem *mi = [AVMutableMetadataItem metadataItem];
		mi.key = kv[0];
		mi.keySpace = AVMetadataKeySpaceHLSDateRange;
		mi.value = kv[1];
		[mis addObject:mi];
	}
	AVDateRangeMetadataGroup *g = [[TTAFormatGroup alloc] initWithItems:mis startDate:NSDate.date endDate:nil];
	void (^send)(void) = ^{
		SEL sel = sel_registerName("metadataCollector:didCollectDateRangeMetadataGroups:indexesOfNewGroups:indexesOfModifiedGroups:");
		if ([d respondsToSelector:sel]) ((void (*)(id, SEL, id, id, id, id))objc_msgSend)(d, sel, mc, @[ g ], [NSIndexSet indexSetWithIndex:0], [NSIndexSet indexSet]);
	};
	if (now) send();
	else dispatch_async(mc.delegateQueue ?: dispatch_get_main_queue(), send);
}

// ponytail: the SDK drops format metadata unless the item is already registered and current, so resend on a short timer and whenever the queue advances
static void TTADeliverSoon(AVPlayerItem *item) {
	TTADeliver(item, NO);
	__weak AVPlayerItem *weak = item;
	for (NSNumber *delay in @[ @0.1, @0.25, @0.5, @1, @2, @4 ])
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
			if (weak) TTADeliver(weak, NO);
		});
}

static void TTAWatchResume(AVPlayer *player, CMTimebaseRef tb) {
	double t0 = TTANow(), pos = CMTimeGetSeconds(CMTimebaseGetTime(tb));
	unsigned d0 = atomic_load(&gDiagN);
	CFRetain(tb);
	__block double runAt = NAN, soundAt = NAN, readyAt = NAN, playAt = NAN;
	__block NSString *why;
	__weak AVPlayer *weak = player;
	__block dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
	dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 2 * NSEC_PER_MSEC, NSEC_PER_MSEC);
	dispatch_source_set_event_handler(timer, ^{
		double now = TTANow();
		Float64 rate = 0;
		CMTime ta, ha;
		if (isnan(runAt) && !CMSyncGetRelativeRateAndAnchorTime(tb, CMClockGetHostTimeClock(), &rate, &ta, &ha) && rate > 0)
			runAt = now, soundAt = CMTimeGetSeconds(ha) + (pos - CMTimeGetSeconds(ta)) / rate;
		AVPlayer *p = weak;
		if (isnan(readyAt) && p.currentItem.status == AVPlayerItemStatusReadyToPlay) readyAt = now;
		if (isnan(playAt) && p.timeControlStatus == AVPlayerTimeControlStatusPlaying) playAt = now;
		if (!why) why = p.reasonForWaitingToPlay;
		if (now - t0 < 1.5) return;
		dispatch_source_cancel(timer);
		timer = nil;
		TTALog(@"resume at %.3f: clock runs +%.0f ms, sound from +%.0f ms", pos, (runAt - t0) * 1000, (soundAt - t0) * 1000);
		TTALog(@"start: item ready %+.0f, playing %+.0f (waited for %@), tap prepared %+.0f..%+.0f ms", (readyAt - t0) * 1000, (playAt - t0) * 1000, why ?: @"nothing",
		       (atomic_load(&gPrepFrom) - t0) * 1000, (atomic_load(&gPrepTo) - t0) * 1000);
		unsigned d1 = atomic_load(&gDiagN), from = d1 - d0 > 500 ? d1 - 500 : (d0 > 14 ? d0 - 14 : 0);
		NSMutableString *taps = [NSMutableString string];
		for (unsigned i = from; i < d1; i++) {
			TTADiag d = gDiag[i % 512];
			[taps appendFormat:@" %+.0f@%.3f/%u%c%u:%.2f>%.2f", (d.host - t0) * 1000, d.time, d.n, d.kind, d.skip, d.in, d.out];
			if (taps.length > 700) TTALog(@"taps%@", taps), [taps setString:@""];
		}
		if (taps.length) TTALog(@"taps%@", taps);
	});
	dispatch_source_set_cancel_handler(timer, ^{ CFRelease(tb); });
	dispatch_resume(timer);
}

static void TTAPaused(AVPlayer *player, bool paused) {
	id tap = objc_getAssociatedObject(player.currentItem, &kTapKey);
	if (tap) atomic_store(&((TTATap *)MTAudioProcessingTapGetStorage((__bridge MTAudioProcessingTapRef)tap))->paused, paused);
}

static void (*orig_setRate)(AVPlayer *, SEL, float);
static void hook_setRate(AVPlayer *self, SEL _cmd, float rate) {
	TTAPaused(self, rate == 0);
	orig_setRate(self, _cmd, rate);
}

static void (*orig_pause)(AVPlayer *, SEL);
static void hook_pause(AVPlayer *self, SEL _cmd) {
	TTAPaused(self, true);
	orig_pause(self, _cmd);
}

// TIDAL's UI reads the format only when the item turns ready. play() comes right after the SDK takes the asset and runs on the SDK's serial queue,
// so a group sent from here is handled before the ready callback.
static void TTAClaim(AVPlayerItem *item) {
	NSString *name = [objc_getAssociatedObject(item, &kURIKey) lastPathComponent];
	if (name) dispatch_async(TTAQueue(), ^{ [(TTAStream *)gStreams[name] claim]; });
}

@interface TTAItemRef : NSObject
@property (copy) NSString *name;
@end

@implementation TTAItemRef
- (void)dealloc {
	NSString *name = _name;
	dispatch_async(TTAQueue(), ^{ [(TTAStream *)gStreams[name] item:NO]; });
}
@end

static void TTALogLead(AVPlayer *player) {
	__weak AVPlayer *weak = player;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
		AVPlayer *p = weak;
		unsigned n = atomic_load(&gDiagN);
		if (!p || p.rate <= 0 || !n) return;
		TTADiag d = gDiag[(n - 1) % 512];
		double cur = CMTimeGetSeconds(p.currentTime), now = TTANow();
		if (!isfinite(d.time) || !isfinite(cur) || now - d.host > 1) return;
		AVAudioSession *s = AVAudioSession.sharedInstance;
		TTALog(@"tap runs %.0f ms ahead of the player clock on %@, output latency %.0f ms", (d.time - cur + now - d.host) * 1000, s.currentRoute.outputs.firstObject.portType, s.outputLatency * 1000);
	});
}

static void (*orig_play)(AVPlayer *, SEL);
static void hook_play(AVPlayer *self, SEL _cmd) {
	AVPlayerItem *item = self.currentItem;
	TTAClaim(item);
	TTAPaused(self, false);
	if (objc_getAssociatedObject(item, &kURIKey)) TTALogLead(self);
	if (item && (objc_getAssociatedObject(item, &kURIKey) || objc_getAssociatedObject(item, &kMetaKey))) TTADeliver(item, YES);
	int replays = atomic_exchange(&gReplays, 0);
	if (replays) TTALog(@"tap: %d chunks replayed while paused", replays);
	BOOL v1 = objc_getAssociatedObject(item, &kURIKey) != nil;
	static __thread BOOL inside;
	if (!inside && !self.rate && CMTimeGetSeconds(item.currentTime) >= 0.05 && objc_getAssociatedObject(item, &kTrackKey) && gStart && gStart(self)) return;
	if (item.timebase && self.rate == 0 && v1) TTAWatchResume(self, item.timebase);
	if (!v1 || inside) return orig_play(self, _cmd);
	if (self.rate > 0 && self.timeControlStatus == AVPlayerTimeControlStatusPlaying) return;
	if (self.rate > 0 || CMTimeGetSeconds(item.currentTime) >= 0.05) return orig_play(self, _cmd);
	NSString *name = [objc_getAssociatedObject(item, &kURIKey) lastPathComponent];
	__block BOOL now = YES;
	dispatch_sync(TTAQueue(), ^{
		TTAStream *s = gStreams[name];
		if (s) now = [s kick:self];
	});
	if (!now) return orig_play(self, _cmd);
	inside = YES;
	TTAStart(self);
	inside = NO;
}

@interface TTACurrent : NSObject
@end

@implementation TTACurrent
- (void)observeValueForKeyPath:(NSString *)path ofObject:(AVQueuePlayer *)player change:(NSDictionary *)change context:(void *)ctx {
	AVPlayerItem *item = TTAAs(change[NSKeyValueChangeNewKey], AVPlayerItem.class);
	if (!item) return;
	if (player.rate) TTAClaim(item);
	TTADeliverSoon(item);
	if (objc_getAssociatedObject(item, &kURIKey) || !objc_getAssociatedObject(item, &kTapKey)) return;
	__weak AVQueuePlayer *weak = player;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		if (weak.currentItem == item) TTALog(@"download playing: TIDAL volume %.2f", weak.volume);
	});
}
@end

static void (*orig_addCollector)(AVPlayerItem *, SEL, AVPlayerItemMediaDataCollector *);
static void hook_addCollector(AVPlayerItem *self, SEL _cmd, AVPlayerItemMediaDataCollector *collector) {
	orig_addCollector(self, _cmd, collector);
	AVPlayerItemMetadataCollector *mc = TTAAs(collector, AVPlayerItemMetadataCollector.class);
	if (!mc) return;
	objc_setAssociatedObject(self, &kCollectorKey, mc, OBJC_ASSOCIATION_RETAIN);
	TTADeliverSoon(self);
}

static void (*orig_insert)(AVQueuePlayer *, SEL, AVPlayerItem *, AVPlayerItem *);
static void hook_insert(AVQueuePlayer *self, SEL _cmd, AVPlayerItem *item, AVPlayerItem *after) {
	NSURL *url = ((AVURLAsset *)TTAAs(item.asset, AVURLAsset.class)).URL;
	NSString *uri = url.absoluteString;
	BOOL v1;
	@synchronized (gV1) {
		v1 = uri && gV1[uri];
	}
	NSDictionary *local = !v1 && url.isFileURL ? TTAFileMeta(url) : nil;
	if (local) objc_setAssociatedObject(item, &kMetaKey, local, OBJC_ASSOCIATION_COPY);
	BOOL tapLocal = !v1 && url.isFileURL && (local || [url.path containsString:@"/TidalOffline/"]);
	if (tapLocal && !TTAudioOffline(uri)) {
		NSDictionary *meta = TTAOfflineMeta(url);
		if (meta) @synchronized (gOffline) {
				gOffline[uri] = meta;
			}
		TTALog(@"download %@: tapped, %@", url.lastPathComponent, meta ? @"gain from the store" : @"not in the store");
	}
	if (v1 && !objc_getAssociatedObject(item, &kURIKey)) {
		objc_setAssociatedObject(item, &kURIKey, uri, OBJC_ASSOCIATION_COPY);
		TTAItemRef *ref = [TTAItemRef new];
		ref.name = url.lastPathComponent;
		objc_setAssociatedObject(item, &kRefKey, ref, OBJC_ASSOCIATION_RETAIN);
		dispatch_async(TTAQueue(), ^{ [(TTAStream *)gStreams[ref.name] item:YES]; });
	}
	if ((v1 || tapLocal) && !objc_getAssociatedObject(item, &kTrackKey)) {
		objc_setAssociatedObject(item, &kTrackKey, @1, OBJC_ASSOCIATION_RETAIN);
		item.audioMix = item.audioMix;
		TTAAttach(item);
	}
	if (v1 || local) {
		if (!objc_getAssociatedObject(self, &kObserverKey)) {
			TTACurrent *o = [TTACurrent new];
			objc_setAssociatedObject(self, &kObserverKey, o, OBJC_ASSOCIATION_RETAIN);
			[self addObserver:o forKeyPath:@"currentItem" options:NSKeyValueObservingOptionNew context:NULL];
		}
	}
	orig_insert(self, _cmd, item, after);
}

#pragma mark - Hooks

static NSArray *(*orig_protocolClasses)(NSURLSessionConfiguration *, SEL);
static NSArray *hook_protocolClasses(NSURLSessionConfiguration *self, SEL _cmd) {
	NSArray *a = orig_protocolClasses(self, _cmd) ?: @[];
	return [a containsObject:TTAProtocol.class] ? a : [@[ TTAProtocol.class ] arrayByAddingObjectsFromArray:a];
}

static void TTASwap(Class c, SEL sel, IMP imp, void *orig) {
	*(IMP *)orig = method_setImplementation(class_getInstanceMethod(c, sel), imp);
}

// Called from other tweaks' constructors, which run before ours: nothing here may rely on TTInit.
static void TTASetup(void) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		gV1 = [NSMutableDictionary dictionary];
		gOffline = [NSMutableDictionary dictionary];
		[NSURLProtocol registerClass:TTAProtocol.class];
		Class cfg = object_getClass(NSURLSessionConfiguration.defaultSessionConfiguration);
		Method m = class_getInstanceMethod(cfg, @selector(protocolClasses));
		if (!m) return TTALog(@"no protocolClasses on %s", class_getName(cfg));
		if (class_addMethod(cfg, @selector(protocolClasses), (IMP)hook_protocolClasses, method_getTypeEncoding(m))) orig_protocolClasses = (void *)method_getImplementation(m);
		else orig_protocolClasses = (void *)method_setImplementation(m, (IMP)hook_protocolClasses);
		TTASwap(AVQueuePlayer.class, @selector(insertItem:afterItem:), (IMP)hook_insert, &orig_insert);
		TTASwap(AVQueuePlayer.class, @selector(play), (IMP)hook_play, &orig_play);
		TTASwap(AVPlayer.class, @selector(setRate:), (IMP)hook_setRate, &orig_setRate);
		TTASwap(AVPlayer.class, @selector(pause), (IMP)hook_pause, &orig_pause);
		TTASwap(AVPlayerItem.class, @selector(addMediaDataCollector:), (IMP)hook_addCollector, &orig_addCollector);
		TTASwap(AVPlayerItem.class, @selector(setAudioMix:), (IMP)hook_setAudioMix, &orig_setAudioMix);
		TTASwap(AVURLAsset.class, @selector(initWithURL:options:), (IMP)hook_assetInit, &orig_assetInit);
		TTASwap(UIScrollView.class, @selector(setContentOffset:), (IMP)hook_setOffset, &orig_setOffset);
		TTAQSetup();
		Class suggest = objc_getClass("_TtC4WiMP22SearchSuggestionModule");
		if (suggest && class_getInstanceMethod(suggest, @selector(tableView:numberOfRowsInSection:))) TTASwap(suggest, @selector(tableView:numberOfRowsInSection:), (IMP)hook_suggestRows, &orig_suggestRows);
		TTALog(@"ready");
	});
}

void TTAudioAdd(const TTAudioStage *stage) {
	if (!stage || gCount >= kMaxStages) return;
	gStages[gCount++] = *stage;
	TTASetup();
}

void TTAudioSetCache(long long bytes, int headTracks, BOOL wifiOnly) {
	atomic_store(&gCacheBytes, bytes);
	atomic_store(&gHeadTracks, headTracks);
	atomic_store(&gHeadWifi, wifiOnly);
	dispatch_async(TTAQueue(), ^{ TTAPrune(TTAFolder()); });
}

void TTAudioSetStart(TTAudioStartFn start) { gStart = start; }

void TTAudioSetSource(TTAudioSourceFn source) {
	gSource = source;
	TTASetup();
}

NSString *TTAudioNext(void) {
	Class c = NSClassFromString(@"_TtC4WiMP16PlayQueueManager");
	id q = [c respondsToSelector:@selector(sharedInstance)] ? ((id (*)(id, SEL))objc_msgSend)(c, @selector(sharedInstance)) : nil;
	NSArray *items = [q respondsToSelector:@selector(items)] ? TTAAs(((id (*)(id, SEL))objc_msgSend)(q, @selector(items)), NSArray.class) : nil;
	long pos = TTAQLong(q, @selector(currentPosition));
	if (pos < 0 || pos + 1 >= (long)items.count) return nil;
	id next = items[pos + 1];
	Ivar v = class_getInstanceVariable(object_getClass(next), "itemId");
	if (!v || TTAQLong(items[pos], @selector(type)) != TTAQLong(next, @selector(type))) return nil;
	const uint8_t *p = (const uint8_t *)(__bridge const void *)next + ivar_getOffset(v);
	return p[8] ? nil : @(*(const long *)p).stringValue;
}
