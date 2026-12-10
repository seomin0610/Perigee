#import <WatchConnectivity/WatchConnectivity.h>
#import "RL.h"

@interface RLWatchLink : NSObject <WCSessionDelegate>
@end

@interface NSObject (RLPlayQueue)
+ (instancetype)sharedInstance;
@property (nonatomic, readonly) NSArray *items;
@property (nonatomic, readonly) long long currentPosition;
- (void)setPositionAndPlay:(long long)position interaction:(long long)interaction;
@end

static RLWatchLink *gLink;
static NSDictionary *gSent;
static BOOL gPending;

static void RLWatchSend(void) {
	gPending = NO;
	WCSession *s = WCSession.defaultSession;
	if (s.activationState != WCSessionActivationStateActivated || !s.paired || !s.watchAppInstalled) return;
	NSMutableDictionary *d = [NSMutableDictionary dictionary];
	[RLDefaults.dictionaryRepresentation enumerateKeysAndObjectsUsingBlock:^(NSString *k, id v, BOOL *stop) {
		if (RLWatchSynced(k)) d[k] = v;
	}];
	if ([d isEqualToDictionary:gSent]) return;
	NSError *e;
	if ([s updateApplicationContext:d error:&e]) gSent = d;
	else RLLog(@"watch settings: %@", e);
}

static void RLWatchSoon(void) {
	if (gPending) return;
	gPending = YES;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ RLWatchSend(); });
}

static NSObject *RLQueue(void) {
	Class c = NSClassFromString(@"_TtC4WiMP16PlayQueueManager");
	return [c respondsToSelector:@selector(sharedInstance)] ? [c sharedInstance] : nil;
}

static NSString *RLText(id item, NSString *key) {
	id v = [item respondsToSelector:NSSelectorFromString(key)] ? [item valueForKey:key] : nil;
	return [v isKindOfClass:NSString.class] ? v : @"";
}

static NSDictionary *RLQueueReply(NSDictionary *msg) {
	NSObject *q = RLQueue();
	NSArray *items = [q respondsToSelector:@selector(items)] ? q.items : nil;
	long long pos = [q respondsToSelector:@selector(currentPosition)] ? q.currentPosition : -1;
	if (![items isKindOfClass:NSArray.class]) return @{ @"on" : @NO };
	NSUInteger from = (NSUInteger)MAX(0LL, MIN(pos, (long long)items.count) - 20), to = MIN(items.count, from + 200);
	NSMutableArray *rows = [NSMutableArray array];
	NSMutableString *sig = [NSMutableString stringWithFormat:@"%lu", (unsigned long)from];
	for (NSUInteger i = from; i < to; i++) {
		[rows addObject:@[ RLText(items[i], @"title"), RLText(items[i], @"artistTitle") ]];
		[sig appendFormat:@"\n%@", RLText(items[i], @"uuid")];
	}
	NSNumber *hash = @(sig.hash);
	NSMutableDictionary *r = [@{ @"on" : @(items.count > 0), @"pos" : @(pos), @"from" : @(from), @"sig" : hash } mutableCopy];
	if (![msg[@"sig"] isEqual:hash]) r[@"items"] = rows;
	return r;
}

@implementation RLWatchLink
- (void)session:(WCSession *)s activationDidCompleteWithState:(WCSessionActivationState)state error:(NSError *)error {
	dispatch_async(dispatch_get_main_queue(), ^{
		gSent = nil;
		RLWatchSoon();
	});
}

- (void)sessionDidBecomeInactive:(WCSession *)s {
}

- (void)sessionDidDeactivate:(WCSession *)s {
	[s activateSession];
}

- (void)sessionWatchStateDidChange:(WCSession *)s {
	dispatch_async(dispatch_get_main_queue(), ^{
		gSent = nil;
		RLWatchSoon();
	});
}

- (void)session:(WCSession *)s didReceiveMessage:(NSDictionary<NSString *, id> *)msg replyHandler:(void (^)(NSDictionary<NSString *, id> *))reply {
	dispatch_async(dispatch_get_main_queue(), ^{
		NSNumber *play = msg[@"play"];
		NSObject *q = RLQueue();
		if ([play isKindOfClass:NSNumber.class] && [q respondsToSelector:@selector(setPositionAndPlay:interaction:)]) {
			RLLog(@"watch: play queue item %@", play);
			[q setPositionAndPlay:play.longLongValue interaction:0];
		}
		reply(RLQueueReply(msg));
	});
}
@end

__attribute__((constructor)) static void RLWatchInit(void) {
	if (!WCSession.isSupported) return;
	dispatch_async(dispatch_get_main_queue(), ^{
		gLink = [RLWatchLink new];
		WCSession.defaultSession.delegate = gLink;
		[WCSession.defaultSession activateSession];
		[NSNotificationCenter.defaultCenter addObserverForName:NSUserDefaultsDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *n) { dispatch_async(dispatch_get_main_queue(), ^{ RLWatchSoon(); }); }];
	});
}
