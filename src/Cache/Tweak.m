#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <os/log.h>
#import "../Core/TTAudio.h"

static NSString *const kSize = @"ca.size";
static NSString *const kHead = @"ca.head";
static NSString *const kWifi = @"ca.wifi";
static TTAudioSetCacheFn gSet;

static void CALog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void CALog(NSString *fmt, ...) {
	va_list args;
	va_start(args, fmt);
	NSString *line = [[NSString alloc] initWithFormat:fmt arguments:args];
	va_end(args);
	os_log(OS_LOG_DEFAULT, "[TidalCache] %{public}@", line);
}

static NSString *CAL(NSString *en, NSString *ko) {
	NSInteger lang = [NSUserDefaults.standardUserDefaults integerForKey:@"rl.lang"];
	return (lang ? lang == 2 : [NSLocale.preferredLanguages.firstObject hasPrefix:@"ko"]) ? ko : en;
}

static long long CABytes(void) {
	id v = [NSUserDefaults.standardUserDefaults objectForKey:kSize];
	return (long long)((v ? [v doubleValue] : 2) * 1e9);
}

static BOOL CAHead(void) {
	id head = [NSUserDefaults.standardUserDefaults objectForKey:kHead];
	return !head || [head boolValue];
}

static void CAApply(void) {
	gSet(CABytes(), CAHead() ? 8 : 0, [NSUserDefaults.standardUserDefaults boolForKey:kWifi]);
}

static NSArray<NSURL *> *CAFiles(void) {
	NSURL *dir = [[NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"TidalCore/v1" isDirectory:YES];
	return [NSFileManager.defaultManager contentsOfDirectoryAtURL:dir includingPropertiesForKeys:@[ NSURLFileSizeKey, NSURLContentModificationDateKey ] options:0 error:nil] ?: @[];
}

static NSString *CAUsage(void) {
	long long total = 0;
	NSUInteger songs = 0;
	for (NSURL *u in CAFiles()) {
		if ([u.pathExtension isEqualToString:@"json"]) continue;
		NSNumber *n;
		[u getResourceValue:&n forKey:NSURLFileSizeKey error:nil];
		total += n.longLongValue, songs++;
	}
	return [NSString stringWithFormat:CAL(@"%@, %lu songs", @"%@, %lu곡"), [NSByteCountFormatter stringFromByteCount:total countStyle:NSByteCountFormatterCountStyleFile], (unsigned long)songs];
}

static void CAClear(void) {
	NSDate *recent = [NSDate dateWithTimeIntervalSinceNow:-600];
	NSUInteger n = 0;
	for (NSURL *u in CAFiles()) {
		NSDate *d;
		[u getResourceValue:&d forKey:NSURLContentModificationDateKey error:nil];
		if ([d compare:recent] == NSOrderedDescending) continue;
		n += [NSFileManager.defaultManager removeItemAtURL:u error:nil];
	}
	CALog(@"cleared %lu files", (unsigned long)n);
}

static BOOL CAWantsV1(void) { return YES; }
static void *CAPrepare(NSString *uri, double rate, unsigned ch, unsigned maxFrames) { return NULL; }

@interface CASettings : NSObject
@end
@implementation CASettings
+ (NSArray *)ttSections {
	NSString *(*user)(void) = dlsym(RTLD_DEFAULT, "TTV1User");
	void (*login)(void) = dlsym(RTLD_DEFAULT, "TTV1Login");
	return @[ @{ @"items": @[
		@{ @"type": @"number", @"key": kSize, @"default": @2, @"title": CAL(@"Size", @"최대 용량"),
		   @"format": ^NSString *(double v) { return [NSString stringWithFormat:@"%g GB", v]; },
		   @"set": ^(id v) { CAApply(); } },
		@{ @"type": @"switch", @"key": kHead, @"default": @YES, @"title": CAL(@"Fetch Ahead", @"미리 받기"),
		   @"set": ^(id v) { CAApply(); } },
		@{ @"type": @"switch", @"key": kWifi, @"default": @NO, @"title": CAL(@"Wi-Fi Only", @"Wi-Fi에서만 받기"),
		   @"visible": ^BOOL { return CAHead(); }, @"set": ^(id v) { CAApply(); } },
		@{ @"type": @"action", @"title": CAL(@"Clear Cache", @"캐시 비우기"), @"destructive": @YES, @"value": ^NSString * { return CAUsage(); },
		   @"set": ^{ CAClear(); } },
		@{ @"type": @"action", @"title": CAL(@"Secondary Login", @"보조 로그인"), @"set": ^{ if (login) login(); },
		   @"visible": ^BOOL { return login && user && !user(); } },
	] } ];
}
@end

__attribute__((constructor)) static void CAInit(void) {
	id enabled = [NSUserDefaults.standardUserDefaults objectForKey:@"tt.TidalCache.enabled"];
	if (enabled && ![enabled boolValue] && NSClassFromString(@"TTCore")) return CALog(@"turned off in TidalCore's settings");
	TTAudioAddFn add = dlsym(RTLD_DEFAULT, "TTAudioAdd");
	gSet = dlsym(RTLD_DEFAULT, "TTAudioSetCache");
	if (!add || !gSet) return CALog(@"needs TidalCore");
	static const TTAudioStage stage = { CAWantsV1, NULL, CAPrepare, NULL, NULL };
	add(&stage);
	CAApply();
	CALog(@"loaded, up to %lld MB", CABytes() / 1000000);
}
