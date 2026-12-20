#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <os/log.h>
#import <stdatomic.h>
#import "DSP.h"
#import "../Core/TTAudio.h"

static NSString *const kOffset = @"ld.offset";
static NSString *const kBoost = @"ld.boost";
static NSString *const kEQ = @"ld.eq";
static NSString *const kCompare = @"ld.compare";
static const double kTidalPreAmp = 4, kMaxGain = 4, kTargetLufs = -14;
static NSMutableDictionary<NSString *, NSNumber *> *gBoost;

static void LDLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void LDLog(NSString *fmt, ...) {
	va_list args;
	va_start(args, fmt);
	NSString *line = [[NSString alloc] initWithFormat:fmt arguments:args];
	va_end(args);
	os_log(OS_LOG_DEFAULT, "[TidalLoudness] %{public}@", line);
}

static NSString *LDL(NSString *en) {
	static NSString *(*core)(NSString *);
	if (!core) core = (NSString *(*)(NSString *))dlsym(RTLD_DEFAULT, "TTLang");
	return core ? core(en) : en;
}

static id LDAs(id v, Class c) { return [v isKindOfClass:c] ? v : nil; }

static double LDTotal(double gain) {
	return MIN(pow(10, (gain + kTidalPreAmp + [NSUserDefaults.standardUserDefaults doubleForKey:kOffset]) / 20), kMaxGain);
}

static BOOL LDBoostOn(void) {
	id v = [NSUserDefaults.standardUserDefaults objectForKey:kBoost];
	return v ? [v boolValue] : YES;
}

// TIDAL's player only reads the album gain, so tracks of one album keep their own loudness: hand it the track gain instead.
// It can only turn down, so DRM-free v1 streams get no gain from TIDAL and the tap below does it all, raising quiet songs too.
static NSData *LDRewrite(NSData *body, BOOL v1) {
	NSMutableDictionary *doc = LDAs(body ? [NSJSONSerialization JSONObjectWithData:body options:NSJSONReadingMutableContainers error:nil] : nil, NSMutableDictionary.class);
	NSMutableDictionary *attrs = LDAs(LDAs(doc[@"data"], NSDictionary.class)[@"attributes"], NSMutableDictionary.class);
	NSDictionary *track = LDAs(attrs[@"trackAudioNormalizationData"], NSDictionary.class);
	NSDictionary *album = LDAs(attrs[@"albumAudioNormalizationData"], NSDictionary.class);
	NSNumber *gain = LDAs(track[@"replayGain"], NSNumber.class);
	NSString *uri = LDAs(attrs[@"uri"], NSString.class);
	if (!gain) return nil;
	BOOL boost = v1 && uri && LDBoostOn();
	double offset = [NSUserDefaults.standardUserDefaults doubleForKey:kOffset];
	double total = LDTotal(gain.doubleValue);
	if (boost) {
		@synchronized (gBoost) {
			gBoost[uri] = @(total);
		}
		[attrs removeObjectForKey:@"albumAudioNormalizationData"];
	} else
		attrs[@"albumAudioNormalizationData"] = @{ @"replayGain": @(gain.doubleValue + offset), @"peakAmplitude": track[@"peakAmplitude"] ?: album[@"peakAmplitude"] ?: @1 };
	LDLog(@"%@%@: album %@ dB -> track %@ %+g dB, peak %@, x%.2f", boost ? @"v1 " : @"", doc[@"data"][@"id"], album[@"replayGain"], gain, offset, track[@"peakAmplitude"],
	      boost ? total : MIN(total, 1));
	return [NSJSONSerialization dataWithJSONObject:doc options:0 error:nil];
}

#pragma mark - Tap

static _Atomic(float) gVolume = 1;
static _Atomic(bool) gEQ = true, gCompare;
static _Atomic(float) gNowGain = 1, gNowBass, gNowTreble, gNowLift = 1, gSqueeze = 1;
static _Atomic(double) gNowAt;

typedef struct {
	LDDSP dsp;
	float target, eqVolume, tidal;
	BOOL logged, compared;
} LDTap;

@interface LDVolume : NSObject
@end
@implementation LDVolume
- (void)observeValueForKeyPath:(NSString *)k ofObject:(id)o change:(NSDictionary *)c context:(void *)ctx {
	atomic_store(&gVolume, AVAudioSession.sharedInstance.outputVolume);
}
@end

static void LDFree(void *ctx) {
	LDTap *t = ctx;
	LDDSPFree(&t->dsp);
	free(t);
}

// TIDAL still turns downloads down by the stored album gain (preAmp 4, AirPlay's 0 not handled)
static NSNumber *LDOffline(NSString *uri, float *tidal) {
	static TTAudioOfflineFn get;
	if (!get) get = (TTAudioOfflineFn)dlsym(RTLD_DEFAULT, "TTAudioOffline");
	NSDictionary *meta = get && LDBoostOn() ? get(uri) : nil;
	NSNumber *track = LDAs(LDAs(meta[@"trackNormalizationData"], NSDictionary.class)[@"replayGain"], NSNumber.class);
	NSNumber *album = LDAs(LDAs(meta[@"albumNormalizationData"], NSDictionary.class)[@"replayGain"], NSNumber.class);
	if (!track) return nil;
	*tidal = album ? MIN(pow(10, (album.doubleValue + kTidalPreAmp) / 20), 1) : 1;
	return @(LDTotal(track.doubleValue));
}

static void *LDPrepare(NSString *uri, double rate, unsigned ch, unsigned maxFrames) {
	NSNumber *gain;
	@synchronized (gBoost) {
		gain = gBoost[uri];
	}
	float tidal = 1;
	if (!gain) gain = LDOffline(uri, &tidal);
	if (!gain) return NULL;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		dispatch_async(dispatch_get_main_queue(), ^{
			static LDVolume *watch;
			watch = [LDVolume new];
			[AVAudioSession.sharedInstance addObserver:watch forKeyPath:@"outputVolume" options:NSKeyValueObservingOptionInitial context:NULL];
		});
	});
	LDTap *t = calloc(1, sizeof *t);
	if (!LDDSPInit(&t->dsp, rate, ch, gain.floatValue / tidal)) {
		LDLog(@"tap: can't process %u ch audio", ch);
		LDFree(t);
		return NULL;
	}
	t->tidal = tidal, t->dsp.ceiling /= tidal;
	t->target = kTargetLufs + [NSUserDefaults.standardUserDefaults doubleForKey:kOffset];
	t->eqVolume = -1;
	return t;
}

static void LDProcess(void *ctx, float **p, unsigned stride, size_t frames, BOOL start, double time) {
	LDTap *t = ctx;
	if (start) LDDSPReset(&t->dsp);
	BOOL eq = atomic_load(&gEQ);
	float vol = atomic_load(&gVolume);
	if (eq && vol != t->eqVolume) LDDSPSetEQ(&t->dsp, t->eqVolume = vol, t->target);
	if (!t->logged) {
		t->logged = YES;
		float gain = t->dsp.gain * t->tidal;
		float bass = t->dsp.bassDb, treble = t->dsp.trebleDb, lift = 20 * log10f(t->dsp.lift);
		float tidal = t->tidal;
		dispatch_async(dispatch_get_main_queue(), ^{
			if (tidal < 1) LDLog(@"tap: download, TIDAL turns it down x%.2f", tidal);
			LDLog(@"tap: x%.2f, EQ %@ at volume %.2f (bass %+.1f, treble %+.1f, lift %+.1f dB)", gain, eq ? @"on" : @"off", vol, bass, treble, lift);
		});
	}
	atomic_store(&gNowAt, CFAbsoluteTimeGetCurrent());
	atomic_store(&gNowGain, t->dsp.gain * t->tidal);
	atomic_store(&gNowBass, eq ? t->dsp.bassDb : 0);
	atomic_store(&gNowTreble, eq ? t->dsp.trebleDb : 0);
	atomic_store(&gNowLift, eq ? t->dsp.lift : 1);
	if (atomic_load(&gCompare)) return (void)(t->compared = YES);
	if (t->compared) LDDSPReset(&t->dsp), t->compared = NO;
	LDDSPRun(&t->dsp, p, stride, frames, eq);
	if (t->dsp.squeeze < atomic_load(&gSqueeze)) atomic_store(&gSqueeze, t->dsp.squeeze);
	t->dsp.squeeze = 1;
}

static NSString *LDStatus(void) {
	if (CFAbsoluteTimeGetCurrent() - atomic_load(&gNowAt) > 2)
		return LDL(@"This song isn't playing through Perigee's audio (paused or no Secondary Login), so it's only turned down.");
	float squeeze = 20 * log10f(atomic_exchange(&gSqueeze, 1)), bass = atomic_load(&gNowBass), treble = atomic_load(&gNowTreble);
	NSMutableString *s = [NSMutableString stringWithFormat:LDL(@"This song %+.1f dB"), 20 * log10f(atomic_load(&gNowGain))];
	if (squeeze < -0.1f) [s appendFormat:LDL(@", limiter up to %.1f dB"), squeeze];
	if (bass > 0.05f || treble > 0.05f)
		[s appendFormat:LDL(@", EQ bass %+.1f, treble %+.1f, lift %+.1f dB"), bass, treble, 20 * log10f(atomic_load(&gNowLift))];
	return s;
}

#pragma mark - Hooks

// TIDAL's Normalize volume only sets one AVPlayer volume per song; keep it on so the track gain above is applied
static NSString *const kTidalKey = @"prefs_using_loudness_normalization";

static BOOL LDTidalKey(NSString *key) {
	if (![key isEqualToString:kTidalKey]) return NO;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ LDLog(@"TIDAL asked for Normalize volume: on"); });
	return YES;
}

static BOOL (*orig_boolForKey)(NSUserDefaults *, SEL, NSString *);
static BOOL hook_boolForKey(NSUserDefaults *self, SEL _cmd, NSString *key) {
	return LDTidalKey(key) ?: orig_boolForKey(self, _cmd, key);
}

static id (*orig_objectForKey)(NSUserDefaults *, SEL, NSString *);
static id hook_objectForKey(NSUserDefaults *self, SEL _cmd, NSString *key) {
	return LDTidalKey(key) ? @YES : orig_objectForKey(self, _cmd, key);
}

static void LDSwap(Class c, SEL sel, IMP imp, void *orig) {
	*(IMP *)orig = method_setImplementation(class_getInstanceMethod(c, sel), imp);
}

@interface LDSettings : NSObject
@end
@implementation LDSettings
+ (NSArray *)ttSections {
	return @[
		@{ @"header": LDL(@"Now playing"),
		   @"items": @[ @{ @"type": @"switch", @"key": kCompare, @"default": @NO, @"title": LDL(@"Play original"), @"detail": LDStatus(),
		                   @"set": ^(id v) { atomic_store(&gCompare, [v boolValue]); } } ],
		   @"footer": LDL(@"Turns this tweak off for the song that's playing, right away, so you can hear the difference. Off again when TIDAL restarts.") },
		@{ @"items": @[
			   @{ @"type": @"switch", @"key": kBoost, @"default": @YES, @"title": LDL(@"Raise quiet songs"),
			      @"detail": LDL(@"Plays the DRM-free stream from Secondary Login") },
			   @{ @"type": @"switch", @"key": kEQ, @"default": @YES, @"title": LDL(@"Volume-aware EQ"), @"indent": @YES,
			      @"detail": LDL(@"Keeps bass and treble at low phone volume"), @"visible": ^BOOL { return LDBoostOn(); },
			      @"set": ^(id v) { atomic_store(&gEQ, [v boolValue]); } },
			   @{ @"type": @"number", @"key": kOffset, @"default": @0, @"title": LDL(@"Level"),
			      @"format": ^NSString *(double v) { return v ? [NSString stringWithFormat:@"%@%g dB", v > 0 ? @"+" : @"−", fabs(v)] : LDL(@"TIDAL default"); } },
		   ],
		   @"footer": LDL(@"Each song gets one fixed volume, from the next song on; nothing changes inside a song. "
		                  @"Raising quiet songs needs Secondary Login (Advanced), and a limiter catches only the moments that would clip; without it, loud songs are only turned down. "
		                  @"Volume-aware EQ adds back the bass and treble you hear less at low phone volume.") },
	];
}
@end

__attribute__((constructor)) static void LDInit(void) {
	if (NSClassFromString(@"TTCore") && ![NSUserDefaults.standardUserDefaults boolForKey:@"tt.TidalLoudness.enabled"]) return LDLog(@"turned off in TidalCore's settings");
	[NSUserDefaults.standardUserDefaults removeObjectForKey:kCompare];
	id eq = [NSUserDefaults.standardUserDefaults objectForKey:kEQ];
	atomic_store(&gEQ, eq ? [eq boolValue] : YES);
	gBoost = [NSMutableDictionary dictionary];
	TTAudioAddFn add = dlsym(RTLD_DEFAULT, "TTAudioAdd");
	if (!add) return LDLog(@"needs TidalCore");
	static const TTAudioStage stage = { LDBoostOn, LDRewrite, LDPrepare, LDProcess, LDFree };
	add(&stage);
	LDSwap(NSUserDefaults.class, @selector(boolForKey:), (IMP)hook_boolForKey, &orig_boolForKey);
	LDSwap(NSUserDefaults.class, @selector(objectForKey:), (IMP)hook_objectForKey, &orig_objectForKey);
	LDLog(@"loaded");
}
