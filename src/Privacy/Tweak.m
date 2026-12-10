#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#include <stdatomic.h>

#define PVLog(fmt, ...) NSLog(@"[TidalPrivacy] " fmt, ##__VA_ARGS__)

static NSString *PVL(NSString *en) {
	static NSString *(*core)(NSString *);
	if (!core) core = (NSString *(*)(NSString *))dlsym(RTLD_DEFAULT, "TTLang");
	return core ? core(en) : en;
}

enum { PVDatadog, PVReplay, PVCrash, PVBraze, PVTidal, PVCount };
static atomic_uint gBlocked[PVCount];

// Settings key, on by default, rules: "host" or ".suffix", optionally followed by a path prefix
static NSArray<NSArray *> *PVGroups(void) {
	static NSArray *groups;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		NSArray *datadog = @[ @"browser-intake-datadoghq.com", @"browser-intake-us3-datadoghq.com", @"browser-intake-us5-datadoghq.com",
		                      @"browser-intake-datadoghq.eu", @"browser-intake-ap1-datadoghq.com", @"browser-intake-ap2-datadoghq.com",
		                      @"browser-intake-uk1-datadoghq.com", @"browser-intake-ddog-gov.com", @"browser-intake-us2-ddog-gov.com" ];
		NSMutableArray *replay = [NSMutableArray array];
		for (NSString *h in datadog) [replay addObject:[h stringByAppendingString:@"/api/v2/replay"]];
		groups = @[
			@[ @"tt.privacy.datadog", @YES, datadog ],
			@[ @"tt.privacy.replay", @YES, replay ],
			@[ @"tt.privacy.crashlytics", @YES, @[ @".crashlytics.com", @"crashlyticsreports-pa.googleapis.com", @"firebaselogging.googleapis.com",
			                                      @"firebaselogging-pa.googleapis.com", @"firebaseinstallations.googleapis.com" ] ],
			@[ @"tt.privacy.braze", @YES, @[ @".braze.com" ] ],
			@[ @"tt.privacy.tidal", @NO, @[ @"ec.tidal.com", @"et.tidal.com", @"api.tidal.com/v1/report/offlineplays" ] ],
		];
	});
	return groups;
}

static BOOL PVOn(NSInteger g) {
	id v = [NSUserDefaults.standardUserDefaults objectForKey:PVGroups()[g][0]];
	return v ? [v boolValue] : [PVGroups()[g][1] boolValue];
}

static NSInteger PVGroup(NSURL *url) {
	NSString *host = url.host.lowercaseString, *path = url.path ?: @"";
	if (!host) return -1;
	for (NSInteger g = 0; g < PVCount; g++) {
		if (!PVOn(g)) continue;
		for (NSString *rule in PVGroups()[g][2]) {
			NSRange slash = [rule rangeOfString:@"/"];
			NSString *h = slash.location == NSNotFound ? rule : [rule substringToIndex:slash.location];
			if ([h hasPrefix:@"."] ? ![host hasSuffix:h] : ![host isEqualToString:h]) continue;
			if (slash.location == NSNotFound || [path hasPrefix:[rule substringFromIndex:slash.location]]) return g;
		}
	}
	return -1;
}

// EventProducer deletes only events whose Id comes back in an SQS SendMessageBatchResponse; the rest stay queued and go out once unblocked
static NSData *PVEventBatchAck(NSURLRequest *r) {
	NSData *body = r.HTTPBody;
	if (!body && r.HTTPBodyStream) {
		NSMutableData *d = [NSMutableData data];
		NSInputStream *s = r.HTTPBodyStream;
		uint8_t buf[16384];
		NSInteger n;
		[s open];
		while ((n = [s read:buf maxLength:sizeof buf]) > 0) [d appendBytes:buf length:n];
		[s close];
		body = d;
	}
	NSMutableString *xml = [@"<SendMessageBatchResponse><SendMessageBatchResult>" mutableCopy];
	for (NSString *pair in [[[NSString alloc] initWithData:body ?: NSData.data encoding:NSUTF8StringEncoding] componentsSeparatedByString:@"&"]) {
		NSRange eq = [pair rangeOfString:@"="];
		if (eq.location == NSNotFound || ![[pair substringToIndex:eq.location] hasSuffix:@".Id"]) continue;
		[xml appendFormat:@"<SendMessageBatchResultEntry><Id>%@</Id></SendMessageBatchResultEntry>", [pair substringFromIndex:NSMaxRange(eq)].stringByRemovingPercentEncoding];
	}
	[xml appendString:@"</SendMessageBatchResult></SendMessageBatchResponse>"];
	return [xml dataUsingEncoding:NSUTF8StringEncoding];
}

@interface PVProtocol : NSURLProtocol
@end

@implementation PVProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)r { return PVGroup(r.URL) >= 0; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)r { return r; }
- (void)startLoading {
	NSURL *url = self.request.URL;
	NSInteger g = PVGroup(url);
	if (g >= 0 && atomic_fetch_add(&gBlocked[g], 1) == 0) PVLog(@"blocking %@", url.host);
	BOOL sqs = [url.host.lowercaseString isEqualToString:@"ec.tidal.com"];
	NSHTTPURLResponse *r = [[NSHTTPURLResponse alloc] initWithURL:url statusCode:200 HTTPVersion:@"HTTP/1.1"
	                                                 headerFields:@{ @"Content-Type": sqs ? @"text/xml" : @"application/json" }];
	[self.client URLProtocol:self didReceiveResponse:r cacheStoragePolicy:NSURLCacheStorageNotAllowed];
	[self.client URLProtocol:self didLoadData:sqs ? PVEventBatchAck(self.request) : [@"{}" dataUsingEncoding:NSUTF8StringEncoding]];
	[self.client URLProtocolDidFinishLoading:self];
}
- (void)stopLoading {}
@end

static NSArray *(*orig_protocolClasses)(NSURLSessionConfiguration *, SEL);
static NSArray *hook_protocolClasses(NSURLSessionConfiguration *self, SEL _cmd) {
	NSArray *a = orig_protocolClasses(self, _cmd) ?: @[];
	return [a containsObject:PVProtocol.class] ? a : [@[ PVProtocol.class ] arrayByAddingObjectsFromArray:a];
}

static NSDictionary *PVSwitch(NSInteger g, NSString *title, NSString *detail) {
	return @{ @"type": @"switch", @"key": PVGroups()[g][0], @"default": PVGroups()[g][1], @"title": title, @"detail": detail };
}

static NSString *(^PVFooter(NSString *text, NSRange groups))(void) {
	return ^NSString * {
		unsigned n = 0;
		for (NSUInteger g = groups.location; g < NSMaxRange(groups); g++) n += atomic_load(&gBlocked[g]);
		NSString *count = [NSString stringWithFormat:PVL(@"Blocked since TIDAL started: %u"), n];
		return text ? [NSString stringWithFormat:@"%@\n%@", text, count] : count;
	};
}

@interface PVSettings : NSObject
@end
@implementation PVSettings
+ (NSArray *)ttSections {
	NSMutableDictionary *replay = [PVSwitch(PVReplay, PVL(@"Session Replay only"),
	                                        PVL(@"Datadog's recording of the screen")) mutableCopy];
	replay[@"indent"] = @YES;
	replay[@"visible"] = ^BOOL { return !PVOn(PVDatadog); };
	NSMutableDictionary *tidal = [PVSwitch(PVTidal, PVL(@"Usage and play reports"),
	                                       PVL(@"TIDAL's own event collector and offline play reports")) mutableCopy];
	tidal[@"confirm"] = @[ PVL(@"Block play reports?"),
	                       PVL(@"TIDAL pays artists from these reports: your plays may not count toward their payouts. Recently Played and recommendations may also stop following what you listen to."),
	                       PVL(@"Block") ];
	return @[
		@{ @"header": PVL(@"Trackers"),
		   @"items": @[
			   PVSwitch(PVDatadog, PVL(@"App monitoring"),
			            PVL(@"Datadog: screens, taps, requests, errors, crashes, Session Replay")),
			   replay,
			   PVSwitch(PVCrash, PVL(@"Crash reports"),
			            PVL(@"Firebase Crashlytics: with the list of loaded tweaks")),
			   PVSwitch(PVBraze, PVL(@"Marketing"),
			            PVL(@"Braze: sessions, events, push token, device info")),
		   ],
		   @"footer": PVFooter(PVL(@"Applies right away. With Braze blocked, TIDAL's messages and banners sent through it stop too."), NSMakeRange(PVDatadog, PVTidal)) },
		@{ @"header": @"TIDAL",
		   @"items": @[ tidal ],
		   @"footer": PVFooter(nil, NSMakeRange(PVTidal, 1)) },
	];
}
@end

__attribute__((constructor)) static void PVInit(void) {
	id enabled = [NSUserDefaults.standardUserDefaults objectForKey:@"tt.TidalPrivacy.enabled"];
	if (enabled && ![enabled boolValue] && NSClassFromString(@"TTCore")) return PVLog(@"turned off in TidalCore's settings");
	[NSURLProtocol registerClass:PVProtocol.class];
	Class cfg = object_getClass(NSURLSessionConfiguration.defaultSessionConfiguration);
	Method m = class_getInstanceMethod(cfg, @selector(protocolClasses));
	if (!m) return PVLog(@"no protocolClasses on %s", class_getName(cfg));
	if (class_addMethod(cfg, @selector(protocolClasses), (IMP)hook_protocolClasses, method_getTypeEncoding(m))) orig_protocolClasses = (void *)method_getImplementation(m);
	else orig_protocolClasses = (void *)method_setImplementation(m, (IMP)hook_protocolClasses);
	PVLog(@"loaded");
}
