#import <AVFoundation/AVFoundation.h>
#import <MediaToolbox/MediaToolbox.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>
#import <stdatomic.h>
#import <mach/mach_time.h>
#import "FlacMP4.h"
#import "TTAudio.h"

void TTV1Token(void (^done)(NSString *token));

enum { kMaxStages = 6, kMaxChannels = 8 };
static NSString *const kHandled = @"TTAudioHandled";
static TTAudioStage gStages[kMaxStages];
static unsigned gCount;
static TTAudioSourceFn gSource;
// not NSCache: it empties when the screen turns off
static NSMutableDictionary<NSString *, NSDictionary *> *gV1;
static char kURIKey, kTrackKey, kTapKey;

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

static void TTAPrune(NSURL *dir, NSUInteger keep) {
	NSDate * (^date)(NSURL *) = ^NSDate *(NSURL *u) {
		NSDate *d;
		[u getResourceValue:&d forKey:NSURLContentModificationDateKey error:nil];
		return d ?: NSDate.distantPast;
	};
	NSArray<NSURL *> *files = [[NSFileManager.defaultManager contentsOfDirectoryAtURL:dir includingPropertiesForKeys:@[ NSURLContentModificationDateKey ] options:0 error:nil]
	    sortedArrayUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) { return [date(b) compare:date(a)]; }];
	for (NSUInteger i = keep; i < files.count; i++) [NSFileManager.defaultManager removeItemAtURL:files[i] error:nil];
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
enum { kWindow = 6, kTries = 3 };
static NSMutableDictionary *gStreams;

static dispatch_queue_t TTAQueue(void) {
	static dispatch_queue_t q;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		q = dispatch_queue_create("TidalCore.v1", DISPATCH_QUEUE_SERIAL);
		gStreams = [NSMutableDictionary dictionary];
	});
	return q;
}

static long long TTATotal(NSURLResponse *r) {
	NSHTTPURLResponse *h = TTAAs(r, NSHTTPURLResponse.class);
	if (h.statusCode == 200) return h.expectedContentLength;
	NSString *range = h.statusCode == 206 ? [h valueForHTTPHeaderField:@"Content-Range"] : nil;
	NSRange slash = [range rangeOfString:@"/"];
	return range && slash.location != NSNotFound ? [range substringFromIndex:NSMaxRange(slash)].longLongValue : 0;
}

static BOOL TTAFill(AVAssetResourceLoadingRequest *r, long long length, long long avail, NSData *(^read)(NSRange)) {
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
		long long from = d.currentOffset, to = MIN(avail, end);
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
- (void)add:(AVAssetResourceLoadingRequest *)r;
- (void)drop:(AVAssetResourceLoadingRequest *)r;
@end

// Everything here runs on TTAQueue.
@implementation TTAStream {
	NSArray<NSURL *> *_parts;
	NSURL *_dest, *_uri;
	TTAPart *_p;
	NSMutableData *_buf;
	long long _avail, _len;
	TTFlac *_flac;
	NSUInteger _head, _next, _sized, _done;
	NSMutableArray<AVAssetResourceLoadingRequest *> *_waiting;
	NSURLSession *_session;
	void (^_ready)(NSURL *);
	CFAbsoluteTime _t0;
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
		s = [TTAStream new];
		s->_parts = parts, s->_dest = dest, s->_ready = ready, s->_flac = remux ? TTFlacNew() : NULL;
		s->_uri = [NSURL URLWithString:[NSString stringWithFormat:@"%@://v1/%@", kScheme, name]];
		s->_p = calloc(parts.count, sizeof(TTAPart));
		s->_waiting = [NSMutableArray array];
		s->_t0 = CFAbsoluteTimeGetCurrent();
		NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
		c.timeoutIntervalForRequest = 8;
		NSOperationQueue *q = [NSOperationQueue new];
		q.underlyingQueue = TTAQueue();
		s->_session = [NSURLSession sessionWithConfiguration:c delegate:s delegateQueue:q];
		gStreams[name] = s;
		for (NSUInteger i = 0; i < parts.count; i++) [s fetch:i];
	});
}

- (void)dealloc {
	free(_p);
	TTFlacFree(_flac);
}

// Before _buf exists a fetch only asks for the part's size; after, it gets the part, resuming where a failed try stopped.
- (void)fetch:(NSUInteger)i {
	NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:_parts[i]];
	if (!_buf) [r setValue:@"bytes=0-0" forHTTPHeaderField:@"Range"];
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
		// a 1-byte 206 is let through so HTTP/1.1 keeps the connection
		return ok(status == 206 ? NSURLSessionResponseAllow : NSURLSessionResponseCancel);
	}
	BOOL good = p->got ? status == 206 && TTATotal(resp) == p->size : status == 200 && (resp.expectedContentLength == p->size || resp.expectedContentLength < 0);
	ok(good ? NSURLSessionResponseAllow : NSURLSessionResponseCancel);
}

- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveData:(NSData *)data {
	TTAPart *p = &_p[t.taskDescription.integerValue];
	if (_dead || !_buf) return;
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
		if (_next < _parts.count) [self fetch:_next++];
		if (++_done == _parts.count) [self finish];
		return;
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
	TTALog(@"v1 %@: %lu parts, %.1f MB, streaming after %.1f s", _dest.lastPathComponent, (unsigned long)_parts.count, total / 1e6, CFAbsoluteTimeGetCurrent() - _t0);
	if (!_flac) _len = total, _ready(_uri), _ready = nil;
	for (; _next < MIN(kWindow, _parts.count); _next++) [self fetch:_next];
	[self advance];
}

// ponytail: parts come in order, so a seek past the downloaded part waits for it; fetch from the seek point if that hurts
- (void)advance {
	while (_head < _parts.count && _p[_head].got == _p[_head].size) _head++;
	_avail = _head < _parts.count ? _p[_head].start + _p[_head].got : (long long)_buf.length;
	if (_flac) {
		long long len = TTFlacFeed(_flac, _buf.bytes, _buf.length, _avail);
		if (len < 0) return [self fail:@"can't remux the FLAC"];
		if (len && !_len) _len = len, _ready(_uri), _ready = nil;
		_avail = TTFlacAvail(_flac);
	}
	for (AVAssetResourceLoadingRequest *r in [_waiting copy])
		if (r.isCancelled || (_len && TTAFill(r, _len, _avail, ^(NSRange g) { return [self read:g]; }))) [_waiting removeObject:r];
}

- (NSData *)read:(NSRange)g {
	if (!_flac) return [_buf subdataWithRange:g];
	NSMutableData *d = [NSMutableData dataWithLength:g.length];
	TTFlacRead(_flac, _buf.bytes, g.location, d.mutableBytes, g.length);
	return d;
}

- (void)add:(AVAssetResourceLoadingRequest *)r {
	if (!_len || !TTAFill(r, _len, _avail, ^(NSRange g) { return [self read:g]; })) [_waiting addObject:r];
}

- (void)drop:(AVAssetResourceLoadingRequest *)r { [_waiting removeObject:r]; }

- (void)finish {
	[self advance];
	[gStreams removeObjectForKey:_dest.lastPathComponent];
	[_session finishTasksAndInvalidate];
	BOOL saved = _flac ? TTFlacSave(_flac, _buf.bytes, _dest.fileSystemRepresentation) : [_buf writeToURL:_dest atomically:YES];
	TTALog(@"v1 %@: %.1f MB in %.1f s%@", _dest.lastPathComponent, _buf.length / 1e6, CFAbsoluteTimeGetCurrent() - _t0, saved ? @"" : @", not cached");
	TTAPrune(_dest.URLByDeletingLastPathComponent, 6);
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
	TTAFill(r, file.length, file.length, ^(NSRange g) { return [file subdataWithRange:g]; });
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

#pragma mark - Interception

@interface TTAProtocol : NSURLProtocol
@property (atomic) BOOL stopped;
@end

@implementation TTAProtocol {
	NSMutableArray<NSURLSessionTask *> *_tasks;
	id _runLoop;
	NSArray *_modes;
}

+ (BOOL)canInitWithRequest:(NSURLRequest *)r { return ![NSURLProtocol propertyForKey:kHandled inRequest:r] && TTAManifest(r); }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)r { return r; }

- (void)startLoading {
	_tasks = [NSMutableArray array];
	_runLoop = (__bridge id)CFRunLoopGetCurrent();
	NSString *mode = CFBridgingRelease(CFRunLoopCopyCurrentMode(CFRunLoopGetCurrent()));
	_modes = mode ? @[ mode, NSRunLoopCommonModes ] : @[ NSRunLoopCommonModes ];

	NSMutableURLRequest *req = [self.request mutableCopy];
	[NSURLProtocol setProperty:@YES forKey:kHandled inRequest:req];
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
	[TTAStream open:parts dest:dest remux:remux ready:^(NSURL *uri) {
		if (uri) return answer(uri);
		TTALog(@"stream failed for %@, using TIDAL's answer", name);
		fallback();
	}];
}

- (void)v1:(NSString *)track original:(NSURLRequest *)orig {
	TTV1Token(^(NSString *t) {
		if (!t) {
			TTALog(@"%@: no Secondary Login, playing TIDAL's stream", track);
			return [self send:orig];
		}
		NSString *url = [NSString stringWithFormat:@"https://api.tidal.com/v1/tracks/%@/playbackinfo?audioquality=%@&playbackmode=STREAM&assetpresentation=FULL", track,
		                                           TTAQuality(orig.URL)];
		NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
		[req setValue:[@"Bearer " stringByAppendingString:t] forHTTPHeaderField:@"Authorization"];
		if (self.stopped) return;
		[self run:[TTASession() dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
			NSInteger status = TTAAs(r, NSHTTPURLResponse.class) ? ((NSHTTPURLResponse *)r).statusCode : 0;
			NSDictionary *info = TTAAs(status == 200 && d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil, NSDictionary.class);
			NSString *b64 = TTAAs(info[@"manifest"], NSString.class), *quality = TTAAs(info[@"audioQuality"], NSString.class), *mime = TTAAs(info[@"manifestMimeType"], NSString.class);
			NSData *raw = b64 ? [[NSData alloc] initWithBase64EncodedString:b64 options:0] : nil;
			NSArray<NSURL *> *parts = !raw ? nil : [mime isEqualToString:@"application/dash+xml"] ? TTAParts(raw) : [mime isEqualToString:@"application/vnd.tidal.bts"] ? TTABTS(raw) : nil;
			if (!parts || !quality) {
				TTALog(@"v1 failed for %@ (%ld %@ %@ %@), using TIDAL's stream", track, (long)status, quality, mime, e.localizedDescription ?: @"");
				return [self send:orig];
			}
			NSString *ext = parts.count > 1 ? @"m4a" : parts[0].pathExtension.length ? parts[0].pathExtension : @"mp4";
			[self play:track parts:parts info:info name:[NSString stringWithFormat:@"%@-%@.%@", track, quality, ext] remux:NO original:orig fallback:^{ [self send:orig]; }];
		}]];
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
	t->ch = f->mChannelsPerFrame;
	t->rate = f->mSampleRate, t->len = 0, t->holding = false;
	t->ok = (f->mFormatFlags & kAudioFormatFlagIsFloat) && f->mBitsPerChannel == 32 && t->ch && t->ch <= kMaxChannels && t->rate > 0;
	if (!t->ok) return TTALog(@"tap: can't process %u-bit %u ch audio (flags %x)", (unsigned)f->mBitsPerChannel, t->ch, (unsigned)f->mFormatFlags);
	t->cap = (size_t)MAX(2 * max, 8192);
	for (unsigned c = 0; c < t->ch; c++) t->done[c] = calloc(t->cap, sizeof(float));
	for (unsigned i = 0; i < gCount; i++) t->ctx[i] = gStages[i].prepare((__bridge NSString *)t->uri, f->mSampleRate, t->ch, (unsigned)max);
}

static void TTATapProcess(MTAudioProcessingTapRef tap, CMItemCount n, MTAudioProcessingTapFlags flags, AudioBufferList *bufs, CMItemCount *outN, MTAudioProcessingTapFlags *outFlags) {
	CMTimeRange range = kCMTimeRangeInvalid;
	if (MTAudioProcessingTapGetSourceAudio(tap, n, bufs, outFlags, &range, outN)) return;
	TTATap *t = MTAudioProcessingTapGetStorage(tap);
	if (!t->ok) return;
	double time = CMTIME_IS_NUMERIC(range.start) ? CMTimeGetSeconds(range.start) : NAN;
	long long s = isfinite(time) ? llround(time * t->rate) : t->head, frames = *outN, skip = 0;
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
	NSString *uri = objc_getAssociatedObject(item, &kURIKey);
	AVAssetTrack *track = objc_getAssociatedObject(item, &kTrackKey);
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
	AVMutableAudioMixInputParameters *p = [mix.inputParameters.firstObject mutableCopy] ?: [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:track];
	p.trackID = track.trackID;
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
			if (!it) return;
			if (!track) return TTALog(@"tap: no audio track (%@)", e.localizedDescription);
			objc_setAssociatedObject(it, &kTrackKey, track, OBJC_ASSOCIATION_RETAIN);
			it.audioMix = it.audioMix;
			TTALog(@"tap: attached to track %d", track.trackID);
		});
	}];
}

@interface TTAFormatGroup : AVDateRangeMetadataGroup
@end

@implementation TTAFormatGroup
- (NSString *)classifyingLabel { return @"com.tidal.format"; }
@end

static char kCollectorKey, kObserverKey, kMetaKey;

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
	__block double runAt = NAN, soundAt = NAN;
	__block dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
	dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 2 * NSEC_PER_MSEC, NSEC_PER_MSEC);
	dispatch_source_set_event_handler(timer, ^{
		double now = TTANow();
		Float64 rate = 0;
		CMTime ta, ha;
		if (isnan(runAt) && !CMSyncGetRelativeRateAndAnchorTime(tb, CMClockGetHostTimeClock(), &rate, &ta, &ha) && rate > 0)
			runAt = now, soundAt = CMTimeGetSeconds(ha) + (pos - CMTimeGetSeconds(ta)) / rate;
		if (now - t0 < 1.5) return;
		dispatch_source_cancel(timer);
		timer = nil;
		TTALog(@"resume at %.3f: clock runs +%.0f ms, sound from +%.0f ms", pos, (runAt - t0) * 1000, (soundAt - t0) * 1000);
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
static void (*orig_play)(AVPlayer *, SEL);
static void hook_play(AVPlayer *self, SEL _cmd) {
	AVPlayerItem *item = self.currentItem;
	TTAPaused(self, false);
	if (item && (objc_getAssociatedObject(item, &kURIKey) || objc_getAssociatedObject(item, &kMetaKey))) TTADeliver(item, YES);
	int replays = atomic_exchange(&gReplays, 0);
	if (replays) TTALog(@"tap: %d chunks replayed while paused", replays);
	if (item.timebase && self.rate == 0 && objc_getAssociatedObject(item, &kURIKey)) TTAWatchResume(self, item.timebase);
	orig_play(self, _cmd);
}

@interface TTACurrent : NSObject
@end

@implementation TTACurrent
- (void)observeValueForKeyPath:(NSString *)path ofObject:(AVQueuePlayer *)player change:(NSDictionary *)change context:(void *)ctx {
	AVPlayerItem *item = TTAAs(change[NSKeyValueChangeNewKey], AVPlayerItem.class);
	if (item) TTADeliverSoon(item);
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
	if (v1) {
		objc_setAssociatedObject(item, &kURIKey, uri, OBJC_ASSOCIATION_COPY);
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
		TTALog(@"ready");
	});
}

void TTAudioAdd(const TTAudioStage *stage) {
	if (!stage || gCount >= kMaxStages) return;
	gStages[gCount++] = *stage;
	TTASetup();
}

void TTAudioSetSource(TTAudioSourceFn source) {
	gSource = source;
	TTASetup();
}
