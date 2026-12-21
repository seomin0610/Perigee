#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <MediaPlayer/MediaPlayer.h>
#import <mach/mach_time.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <os/log.h>
#import <stdatomic.h>
#import "../Core/TTAudio.h"

static void QSLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void QSLog(NSString *fmt, ...) {
	va_list args;
	va_start(args, fmt);
	NSString *line = [[NSString alloc] initWithFormat:fmt arguments:args];
	va_end(args);
	os_log(OS_LOG_DEFAULT, "[TidalQuickSeek] %{public}@", line);
}

enum { kCh = 2, kChunk = 4096 };
static const double kRate = 48000, kPre = 0.25, kTail = 1.5, kFade = 0.03, kFadeIn = 0.004, kStopFade = 0.01, kStartIn = 0.06, kQuiet = 1;
static NSString *const kLeadKey = @"qs.margin", *const kTrimKey = @"qs.trimMs";

static TTAudioChainNewFn gChainNew;
static TTAudioChainRunFn gChainRun;
static TTAudioChainFreeFn gChainFree;
static NSURL *(*gFile)(NSURL *);
static TTAudioHeadFn gHead;
static dispatch_queue_t gQueue;
static double gLead = 0.7, gTrim;
static __thread BOOL tBuilding;
static __thread int tDepth;

static double QSHost(uint64_t ticks) {
	static mach_timebase_info_data_t tb;
	if (!tb.denom) mach_timebase_info(&tb);
	return (double)ticks * tb.numer / tb.denom / 1e9;
}

static double QSNow(void) { return QSHost(mach_absolute_time()); }

#pragma mark - Song

@interface QSSong : NSObject {
  @public
	NSString *uri;
	void *chain;
	double lat;
	AVURLAsset *asset;
	AVAssetTrack *track;
}
@end

@implementation QSSong
@end

static QSSong *gSong;

static QSSong *QSCurrentSong(void) {
	@synchronized (QSSong.class) {
		return gSong;
	}
}

static AVAssetTrack *QSTrack(AVURLAsset *asset) {
	__block AVAssetTrack *track;
	dispatch_semaphore_t sem = dispatch_semaphore_create(0);
	[asset loadTracksWithMediaType:AVMediaTypeAudio completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *e) {
		track = tracks.firstObject;
		dispatch_semaphore_signal(sem);
	}];
	dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC));
	return track;
}

static BOOL QSLoad(QSSong *s) {
	@synchronized (s) {
		if (s->track) return YES;
		NSURL *file = gFile([NSURL URLWithString:s->uri]);
		if (!file) return NO;
		s->asset = [AVURLAsset URLAssetWithURL:file options:nil];
		s->track = QSTrack(s->asset);
		return s->track != nil;
	}
}

static double QSMeasure(void *chain) {
	enum { kN = 19200 };
	float *l = calloc(kN, sizeof(float)), *r = calloc(kN, sizeof(float));
	l[0] = r[0] = 0.25f;
	for (size_t off = 0; off < kN; off += kChunk) {
		float *p[kCh] = { l + off, r + off };
		gChainRun(chain, p, 1, MIN((size_t)kChunk, kN - off), off == 0);
	}
	size_t best = 0;
	float peak = 0;
	for (size_t i = 0; i < kN; i++)
		if (fabsf(l[i]) > peak) peak = fabsf(l[i]), best = i;
	free(l), free(r);
	return best / kRate;
}

#pragma mark - Bridge

enum { QSWarm, QSPlay, QSDone };

typedef struct {
	float *pcm[kCh];
	size_t cap, pre, pos;
	_Atomic size_t filled;
	double t, tp, lat, begin, start, at, gain, stopGain, shift;
	_Atomic double first, handoff;
	_Atomic int state;
	_Atomic bool stop;
	bool reset;
	void *chain;
	const void *item;
} QSBridge;

static _Atomic(QSBridge *) gCur;
static _Atomic double gGateAt = NAN;
static _Atomic bool gGateSeen;
static _Atomic double gOutLat;

static void QSFreeLater(void *chain) {
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), gQueue, ^{
		QSBridge *b = atomic_load(&gCur);
		if (b && b->chain == chain && atomic_load(&b->state) != QSDone) return QSFreeLater(chain);
		gChainFree(chain);
	});
}

static void QSRetire(QSBridge *b) {
	if (!b) return;
	atomic_store(&b->stop, true);
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), gQueue, ^{
		for (unsigned c = 0; c < kCh; c++) free(b->pcm[c]);
		free(b);
	});
}

static OSStatus QSRender(BOOL *silence, const AudioTimeStamp *ts, AVAudioFrameCount n, AudioBufferList *abl) {
	QSBridge *b = atomic_load(&gCur);
	float *out[kCh];
	for (unsigned c = 0; c < kCh; c++) out[c] = abl->mNumberBuffers >= kCh ? abl->mBuffers[c].mData : NULL;
	if (!b || !out[0] || !out[1] || atomic_load(&b->state) == QSDone) {
		for (UInt32 i = 0; i < abl->mNumberBuffers; i++)
			if (abl->mBuffers[i].mData) memset(abl->mBuffers[i].mData, 0, abl->mBuffers[i].mDataByteSize);
		*silence = YES;
		return noErr;
	}
	double out0 = ((ts->mFlags & kAudioTimeStampHostTimeValid) ? QSHost(ts->mHostTime) : QSNow()) + atomic_load(&gOutLat);
	if (atomic_load(&b->state) == QSWarm) {
		if (out0 + n / kRate <= b->start) {
			for (unsigned c = 0; c < kCh; c++) memset(out[c], 0, n * sizeof(float));
			return noErr;
		}
		long k0 = MAX(0L, MIN((long)atomic_load(&b->filled), (long)b->pre + lround((out0 - b->start) * kRate)));
		for (long off = 0; off < k0; off += kChunk) {
			float *p[kCh] = { b->pcm[0] + off, b->pcm[1] + off };
			gChainRun(b->chain, p, 1, MIN((long)kChunk, k0 - off), off == 0);
		}
		b->pos = k0, b->reset = k0 == 0;
		atomic_store(&b->state, QSPlay);
	}
	double first = atomic_load(&b->first);
	if (isnan(first)) atomic_store(&b->first, first = out0);
	size_t filled = atomic_load(&b->filled);
	for (AVAudioFrameCount i = 0; i < n; i++) {
		size_t k = b->pos + i;
		for (unsigned c = 0; c < kCh; c++) out[c][i] = k < filled ? b->pcm[c][k] : 0;
	}
	b->pos += n;
	for (AVAudioFrameCount off = 0; off < n; off += kChunk) {
		float *p[kCh] = { out[0] + off, out[1] + off };
		gChainRun(b->chain, p, 1, MIN((AVAudioFrameCount)kChunk, n - off), b->reset);
		b->reset = false;
	}
	double back = atomic_load(&b->handoff);
	bool stop = atomic_load(&b->stop);
	double loud = 0;
	for (AVAudioFrameCount i = 0; i < n; i++) {
		double at = out0 + i / kRate, g = b->gain * MIN(1.0, (at - first) / kFadeIn);
		if (!isnan(back)) g *= MAX(0.0, MIN(1.0, 1 - (at - back) / kFade));
		if (stop) b->stopGain = MAX(0.0, b->stopGain - 1 / (kStopFade * kRate)), g *= b->stopGain;
		for (unsigned c = 0; c < kCh; c++) out[c][i] *= g;
		loud = MAX(loud, g);
	}
	if (loud <= 0 && (stop || !isnan(back))) atomic_store(&b->state, QSDone);
	return noErr;
}

#pragma mark - Engine

static AVAudioEngine *gEngine;
static NSHashTable<AVPlayer *> *gPlayers;

static void QSAddPlayer(AVPlayer *p) {
	if (!p) return;
	@synchronized (gPlayers) {
		[gPlayers addObject:p];
	}
}

static AVPlayer *QSPlayerFor(AVPlayerItem *item) {
	@synchronized (gPlayers) {
		for (AVPlayer *p in gPlayers)
			if (p.currentItem == item) return p;
	}
	return nil;
}

static BOOL QSOurs(NSURL *u) { return [u.scheme isEqualToString:@"perigee"] || [u.path containsString:@"/TidalCore/v1/"] || [u.path containsString:@"/TidalOffline/"]; }

static NSString *QSURI(AVPlayerItem *item) {
	AVURLAsset *asset = [item.asset isKindOfClass:AVURLAsset.class] ? (AVURLAsset *)item.asset : nil;
	return QSOurs(asset.URL) ? asset.URL.absoluteString : nil;
}

static BOOL QSPlaying(void) {
	@synchronized (gPlayers) {
		for (AVPlayer *p in gPlayers)
			if (p.rate > 0 && QSURI(p.currentItem)) return YES;
	}
	return NO;
}

static void QSEngineUp(BOOL start) {
	@synchronized (AVAudioEngine.class) {
		for (int attempt = 0; attempt < 2; attempt++) {
			if (!gEngine) {
				gEngine = [AVAudioEngine new];
				AVAudioFormat *f = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:kRate channels:kCh interleaved:NO];
				AVAudioSourceNode *src = [[AVAudioSourceNode alloc] initWithFormat:f renderBlock:^OSStatus(BOOL *silence, const AudioTimeStamp *ts, AVAudioFrameCount n, AudioBufferList *abl) {
					return QSRender(silence, ts, n, abl);
				}];
				[gEngine attachNode:src];
				[gEngine connect:src to:gEngine.mainMixerNode format:f];
				[NSNotificationCenter.defaultCenter addObserverForName:AVAudioEngineConfigurationChangeNotification object:gEngine queue:nil usingBlock:^(NSNotification *note) {
					QSLog(@"engine: output changed");
				}];
				[gEngine prepare];
			}
			if (!start || gEngine.isRunning) return;
			double t0 = QSNow();
			NSError *e;
			if (![gEngine startAndReturnError:&e]) {
				QSLog(@"engine: %@%@", e.localizedDescription, attempt ? @"" : @", rebuilding");
				gEngine = nil;
				continue;
			}
			double lat = AVAudioSession.sharedInstance.outputLatency;
			atomic_store(&gOutLat, lat);
			QSLog(@"engine: up in %.0f ms, output latency %.1f ms (engine says %.1f ms, buffer %.1f ms)", (QSNow() - t0) * 1000, lat * 1000,
			      gEngine.outputNode.presentationLatency * 1000, AVAudioSession.sharedInstance.IOBufferDuration * 1000);
			return;
		}
	}
}

static QSSong *QSBuild(NSString *uri) {
	QSSong *cur = QSCurrentSong();
	if (cur && [cur->uri isEqualToString:uri]) return cur;
	double t0 = QSNow();
	QSSong *s = [QSSong new];
	s->uri = [uri copy];
	tBuilding = YES;
	s->chain = gChainNew(uri, kRate, kCh, kChunk);
	tBuilding = NO;
	if (!s->chain) {
		QSLog(@"%@: no audio chain", uri.lastPathComponent);
		return nil;
	}
	s->lat = QSMeasure(s->chain);
	BOOL file = QSLoad(s);
	@synchronized (QSSong.class) {
		gSong = s;
	}
	if (cur && cur->chain) QSFreeLater(cur->chain);
	QSLog(@"%@: ready in %.0f ms, stages delay %.1f ms%@", uri.lastPathComponent, (QSNow() - t0) * 1000, s->lat * 1000, file ? @"" : @", file still downloading");
	dispatch_async(dispatch_get_main_queue(), ^{ QSEngineUp(NO); });
	return s;
}

static void QSWarmUp(NSString *uri) {
	dispatch_async(gQueue, ^{ QSBuild(uri); });
}

#pragma mark - Stage

typedef struct {
	double rate;
	unsigned ch;
} QSTap;

static void *QSPrepare(NSString *uri, double rate, unsigned ch, unsigned max) {
	if (tBuilding || !QSOurs([NSURL URLWithString:uri])) return NULL;
	QSWarmUp(uri);
	QSTap *q = calloc(1, sizeof *q);
	q->rate = rate, q->ch = ch;
	return q;
}

static void QSProcess(void *ctx, float **p, unsigned stride, size_t n, BOOL start, double time) {
	double at = atomic_load(&gGateAt);
	if (isnan(at) || !isfinite(time)) return;
	QSTap *q = ctx;
	if (time >= at - 0.05 && time <= at + 0.5) atomic_store(&gGateSeen, true);
	if (time >= at + kFade) {
		if (atomic_load(&gGateSeen)) atomic_compare_exchange_strong(&gGateAt, &at, NAN);
		return;
	}
	for (size_t i = 0; i < n; i++) {
		float g = (float)MAX(0.0, MIN(1.0, (time + i / q->rate - at) / kFade));
		if (g >= 1) break;
		for (unsigned c = 0; c < q->ch; c++) p[c][i * stride] *= g;
	}
}

static void QSFree(void *ctx) { free(ctx); }

#pragma mark - Seek

static BOOL QSAirPlay(void) {
	for (AVAudioSessionPortDescription *o in AVAudioSession.sharedInstance.currentRoute.outputs)
		if ([o.portType isEqualToString:AVAudioSessionPortAirPlay]) return YES;
	return NO;
}

static AVAssetReaderTrackOutput *QSOutput(AVAssetTrack *track) {
	return [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:@{
		AVFormatIDKey: @(kAudioFormatLinearPCM), AVSampleRateKey: @(kRate), AVNumberOfChannelsKey: @(kCh), AVLinearPCMBitDepthKey: @32,
		AVLinearPCMIsFloatKey: @YES, AVLinearPCMIsNonInterleaved: @NO, AVLinearPCMIsBigEndianKey: @NO
	}];
}

static BOOL QSFill(QSBridge *b, AVAssetReaderTrackOutput *out, double from, size_t until) {
	while (atomic_load(&b->filled) < until && !atomic_load(&b->stop)) {
		CMSampleBufferRef sb = [out copyNextSampleBuffer];
		if (!sb) return NO;
		long at = lround((CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb)) - from) * kRate);
		CMBlockBufferRef bb = CMSampleBufferGetDataBuffer(sb);
		size_t len = bb ? CMBlockBufferGetDataLength(bb) : 0, frames = len / (kCh * sizeof(float));
		float *tmp = malloc(len ?: 1);
		if (len) CMBlockBufferCopyDataBytes(bb, 0, len, tmp);
		for (size_t i = 0; i < frames; i++) {
			long k = at + (long)i;
			if (k < 0 || (size_t)k >= b->cap) continue;
			b->pcm[0][k] = tmp[2 * i], b->pcm[1][k] = tmp[2 * i + 1];
		}
		free(tmp);
		CFRelease(sb);
		long end = MIN((long)b->cap, at + (long)frames);
		if (end > (long)atomic_load(&b->filled)) atomic_store(&b->filled, (size_t)end);
		if (end >= (long)b->cap) return NO;
	}
	return YES;
}

static void QSWatch(QSBridge *b, CMTimebaseRef tb) {
	CFRetain(tb);
	__block double seen = NAN;
	__block dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gQueue);
	dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 4 * NSEC_PER_MSEC, NSEC_PER_MSEC);
	dispatch_source_set_event_handler(timer, ^{
		double now = QSNow();
		BOOL gone = atomic_load(&b->stop) || atomic_load(&gCur) != b;
		Float64 rate = 0;
		CMTime ta, ha;
		if (!gone && !CMSyncGetRelativeRateAndAnchorTime(tb, CMClockGetHostTimeClock(), &rate, &ta, &ha) && rate > 0) {
			double back = CMTimeGetSeconds(ha) + (b->tp - CMTimeGetSeconds(ta)) / rate;
			if (CMTimeGetSeconds(ha) > b->begin || fabs(back - b->at) < 0.05) seen = back;
		}
		if (seen > b->at + 0.002 && now < atomic_load(&b->handoff)) atomic_store(&b->handoff, seen + b->shift + b->lat);
		if (!gone && now < b->at + 0.15) return;
		if (gone) QSLog(@"seek %.2f: replaced before TIDAL came back", b->t);
		else if (isnan(seen)) {
			atomic_store(&b->stop, true);
			QSLog(@"seek %.2f: TIDAL's clock never restarted", b->t);
		} else {
			double late = seen - b->at;
			if (late > 0.002) {
				gLead = MIN(1.5, gLead + late + 0.05);
				[NSUserDefaults.standardUserDefaults setDouble:gLead forKey:kLeadKey];
			}
			QSLog(@"seek %.2f: own audio at +%.0f ms, TIDAL started %+.1f ms from plan, margin %.0f ms", b->t,
			      (atomic_load(&b->first) - b->begin) * 1000, late * 1000, gLead * 1000);
		}
		dispatch_source_cancel(timer);
		timer = nil;
	});
	dispatch_source_set_cancel_handler(timer, ^{ CFRelease(tb); });
	dispatch_resume(timer);
}

static void QSQuiet(QSBridge *b, NSString *what) {
	size_t f = (size_t)(kFade * kRate), k0 = b->pre + (size_t)lround((b->tp - b->t) * kRate), end = atomic_load(&b->filled);
	size_t room = f + (size_t)((b->lat + fmax(0, gTrim) + 0.01) * kRate);
	if (atomic_load(&gCur) != b || atomic_load(&b->stop) || QSNow() > b->at - 0.5) return;
	double best = INFINITY, here = 0;
	size_t at = k0;
	for (size_t k = k0; k <= k0 + (size_t)(kQuiet * kRate) && k + room <= end; k += 120) {
		double e = 0;
		for (size_t i = k; i < k + f; i++) e += b->pcm[0][i] * b->pcm[0][i] + b->pcm[1][i] * b->pcm[1][i];
		if (k == k0) here = e;
		if (e < best) best = e, at = k;
	}
	double shift = (double)(at - k0) / kRate, tp = b->tp;
	if (!shift || !atomic_compare_exchange_strong(&gGateAt, &tp, b->tp + shift)) return;
	b->shift = shift;
	atomic_store(&b->handoff, atomic_load(&b->handoff) + shift);
	QSLog(@"%@: hands over at %.2f, %.0f dB quieter than at %.2f", what, b->tp + shift, 10 * log10((best + 1e-9) / (here + 1e-9)), b->tp);
}

static AVURLAsset *QSHeadAsset(NSString *uri) {
	NSURL *f = gHead ? gHead([NSURL URLWithString:uri]) : nil;
	return f ? [AVURLAsset URLAssetWithURL:f options:nil] : nil;
}

static NSUInteger gGen;
static BOOL gWaitsSaved, gWaits;
static _Atomic(const void *) gHeldItem;
static _Atomic double gHeldAt;
static _Atomic unsigned gHeldGen;
static double QSVirtual(const void *item);

static BOOL QSBegin(AVPlayer *player, AVPlayerItem *item, CMTime time, void (^done)(BOOL), BOOL start) {
	NSString *uri = QSURI(item);
	if (!uri) return NO;
	QSRetire(atomic_exchange(&gCur, NULL));
	atomic_store(&gGateAt, NAN);
	if (!CMTIME_IS_NUMERIC(time)) return NO;
	double t = CMTimeGetSeconds(time), begin = QSNow(), lead = gLead;
	BOOL top = start && !t;
	__block QSSong *s = QSCurrentSong();
	if (start && (!s || ![s->uri isEqualToString:uri])) dispatch_sync(gQueue, ^{ s = QSBuild(uri); });
	CMTimebaseRef tb = item.timebase;
	double dur = CMTimeGetSeconds(item.duration);
	float rate = start ? 1 : player.rate;
	AVURLAsset *asset = nil;
	AVAssetTrack *track = nil;
	NSString *skip = nil;
	if (!player) skip = @"no player";
	else if (!s || ![s->uri isEqualToString:uri]) skip = @"song not ready yet";
	else if (!start && (!tb || CMTimebaseGetEffectiveRate(tb) <= 0 || rate <= 0)) skip = @"paused";
	else if (fabsf(rate - 1) > 0.001f) skip = @"not at normal speed";
	else if (player.muted || player.externalPlaybackActive || QSAirPlay()) skip = @"AirPlay or muted";
	else if (t < 0 || (isfinite(dur) ? t + lead + 1 > dur : !start)) skip = @"too close to the end";
	else if (QSLoad(s)) asset = s->asset, track = s->track;
	else if (!top || !(asset = QSHeadAsset(uri)) || !(track = QSTrack(asset))) skip = @"still downloading";
	if (!skip && !gEngine.isRunning) QSEngineUp(YES);
	if (!skip && !gEngine.isRunning) skip = @"no audio engine";
	NSString *what = top ? @"start" : [NSString stringWithFormat:@"%@ %.2f", start ? @"resume" : @"seek", t];
	if (skip) {
		QSLog(@"%@: %@, plain %@", what, skip, start ? @"play" : @"seek");
		return NO;
	}
	double from = MAX(0, t - kPre);
	AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:nil];
	AVAssetReaderTrackOutput *out = QSOutput(track);
	out.alwaysCopiesSampleData = NO;
	double checked = QSNow();
	if (!reader || ![reader canAddOutput:out]) {
		QSLog(@"%@: can't read %@", what, asset.URL.lastPathComponent);
		return NO;
	}
	[reader addOutput:out];
	reader.timeRange = CMTimeRangeMake(CMTimeMakeWithSeconds(from, (int32_t)kRate), CMTimeMakeWithSeconds(t - from + lead + kTail, (int32_t)kRate));
	if (![reader startReading]) {
		QSLog(@"%@: reader failed (%@)", what, reader.error.localizedDescription);
		return NO;
	}
	double opened = QSNow();
	QSBridge *b = calloc(1, sizeof *b);
	b->pre = (size_t)lround((t - from) * kRate);
	b->cap = b->pre + (size_t)((lead + kTail) * kRate);
	for (unsigned c = 0; c < kCh; c++) b->pcm[c] = calloc(b->cap, sizeof(float));
	b->t = t, b->tp = t + lead, b->lat = s->lat, b->begin = begin;
	b->gain = player.volume, b->stopGain = 1;
	b->chain = s->chain, b->item = (__bridge const void *)item;
	atomic_init(&b->filled, 0);
	atomic_init(&b->first, NAN);
	atomic_init(&b->state, QSWarm);
	atomic_init(&b->stop, false);
	size_t need = b->pre + (size_t)((top ? lead + s->lat + kFade + 0.05 : 0.15) * kRate);
	BOOL more = QSFill(b, out, from, need);
	if (atomic_load(&b->filled) < (top ? need : b->pre + 1)) {
		QSLog(@"%@: %@ (%.2f s decoded, %@)", what, top ? @"too little of the song here" : @"nothing decoded", atomic_load(&b->filled) / kRate, reader.error.localizedDescription);
		for (unsigned c = 0; c < kCh; c++) free(b->pcm[c]);
		free(b);
		return NO;
	}
	double filled = QSNow(), ready = 0;
	if (start) {
		double w = QSNow();
		while ((item.status != AVPlayerItemStatusReadyToPlay || !item.timebase) && QSNow() - begin < 0.25) usleep(4000);
		tb = item.timebase, ready = QSNow() - w;
		if (item.status != AVPlayerItemStatusReadyToPlay || !tb) {
			QSLog(@"start: item not ready after %.0f ms, plain start", (QSNow() - begin) * 1000);
			for (unsigned c = 0; c < kCh; c++) free(b->pcm[c]);
			free(b);
			return NO;
		}
	}
	b->start = QSNow() + kStartIn, b->at = b->start + lead + gTrim;
	atomic_init(&b->handoff, b->at + b->lat);
	if (!gWaitsSaved) gWaits = player.automaticallyWaitsToMinimizeStalling, gWaitsSaved = YES;
	@try {
		player.automaticallyWaitsToMinimizeStalling = NO;
		[player setRate:rate time:CMTimeMakeWithSeconds(b->tp, 1000000) atHostTime:CMTimeMakeWithSeconds(b->at, 1000000000)];
	} @catch (NSException *e) {
		player.automaticallyWaitsToMinimizeStalling = gWaits, gWaitsSaved = NO;
		QSLog(@"%@: scheduled start refused (%@), plain %@", what, e.reason, start ? @"play" : @"seek");
		[reader cancelReading];
		for (unsigned c = 0; c < kCh; c++) free(b->pcm[c]);
		free(b);
		return NO;
	}
	atomic_store(&gGateSeen, false);
	atomic_store(&gGateAt, b->tp);
	atomic_store(&gCur, b);
	dispatch_async(gQueue, ^{
		if (more) QSFill(b, out, from, b->cap);
		[reader cancelReading];
		QSQuiet(b, what);
	});
	QSWatch(b, tb);
	NSUInteger mine = ++gGen;
	if (done) dispatch_async(dispatch_get_main_queue(), ^{ done(YES); });
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((b->at - QSNow() + 0.05) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		if (mine == gGen && gWaitsSaved) player.automaticallyWaitsToMinimizeStalling = gWaits, gWaitsSaved = NO;
	});
	QSLog(@"%@: bridging%@, TIDAL starts at %.2f in %.0f ms, decoded in %.0f ms (checks %.0f, reader %.0f, decode %.0f), waited %.0f ms for TIDAL's item", what,
	      asset == s->asset ? @"" : @" from the stream's head", b->tp, (b->at - begin) * 1000, (b->start - kStartIn - begin - ready) * 1000, (checked - begin) * 1000,
	      (opened - checked) * 1000, (filled - opened) * 1000, ready * 1000);
	return YES;
}

static CMTime (*orig_itemTime)(AVPlayerItem *, SEL);

static void QSTrace(AVPlayer *player) {
	static NSUInteger gen;
	static double lastE = NAN, lastR = NAN;
	NSUInteger mine = ++gen;
	double t0 = QSNow();
	__weak AVPlayer *weak = player;
	for (int i = 0; i <= 30; i++)
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, i * 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
			if (mine != gen) return;
			NSDictionary *info = MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo;
			double e = [info[MPNowPlayingInfoPropertyElapsedPlaybackTime] doubleValue], r = [info[MPNowPlayingInfoPropertyPlaybackRate] doubleValue];
			if (e == lastE && r == lastR && i % 5) return;
			lastE = e, lastR = r;
			CMTimebaseRef tb = weak.currentItem.timebase;
			QSLog(@"  +%.0f ms: now playing %.2f at rate %.1f, player says %.2f, clock %.2f", (QSNow() - t0) * 1000, e, r, CMTimeGetSeconds(weak.currentTime),
			      tb ? CMTimeGetSeconds(CMTimebaseGetTime(tb)) : NAN);
		});
}

static void QSCancel(NSString *why) {
	QSBridge *b = atomic_exchange(&gCur, NULL);
	if (!b) return;
	atomic_store(&gGateAt, NAN);
	QSLog(@"seek %.2f: bridge stopped, %@", b->t, why);
	QSRetire(b);
}

static BOOL QSEnter(AVPlayer *player, AVPlayerItem *item, CMTime time, id done, id obj, SEL sel) {
	if (tDepth++) return NO;
	atomic_store(&gHeldItem, NULL);
	QSLog(@"%@ %@ %.2f (was %.2f)", NSStringFromClass([obj class]), NSStringFromSelector(sel), CMTimeGetSeconds(time), item ? CMTimeGetSeconds(orig_itemTime(item, @selector(currentTime))) : NAN);
	QSTrace(player);
	return QSBegin(player, item, time, done, NO);
}

static _Atomic int gStarting;

static BOOL QSStart(id player) {
	AVPlayer *p = player;
	QSAddPlayer(p);
	atomic_fetch_add(&gStarting, 1);
	__block BOOL ok = NO;
	dispatch_block_create_with_qos_class(DISPATCH_BLOCK_ENFORCE_QOS_CLASS, QOS_CLASS_USER_INTERACTIVE, 0, ^{
		CMTime t = orig_itemTime(p.currentItem, @selector(currentTime));
		double held = atomic_load(&gHeldAt);
		if (atomic_exchange(&gHeldItem, NULL) == (__bridge const void *)p.currentItem && CMTimeGetSeconds(t) >= 0.05) t = CMTimeMakeWithSeconds(held, 1000000);
		ok = !tDepth++ && QSBegin(p, p.currentItem, CMTimeGetSeconds(t) >= 0.05 ? t : kCMTimeZero, nil, YES);
		tDepth--;
	})();
	atomic_fetch_sub(&gStarting, 1);
	return ok;
}

// Paused before the handoff, AVPlayer sits at the handoff point: report the heard time until the seek back lands (~0.5 s when paused).
static unsigned QSHold(const void *item, double heard) {
	if (isnan(heard)) return 0;
	unsigned gen = atomic_fetch_add(&gHeldGen, 1) + 1;
	atomic_store(&gHeldAt, heard);
	atomic_store(&gHeldItem, item);
	return gen;
}

static void QSSeekBack(AVPlayer *p, double heard, unsigned gen) {
	if (!gen) return;
	const void *item = (__bridge const void *)p.currentItem;
	tDepth++;
	[p seekToTime:CMTimeMakeWithSeconds(heard, 1000000) toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero completionHandler:^(BOOL finished) {
		const void *mine = item;
		if (atomic_load(&gHeldGen) == gen) atomic_compare_exchange_strong(&gHeldItem, &mine, NULL);
	}];
	tDepth--;
	QSLog(@"paused at %.2f before the handoff, TIDAL put back there", heard);
}

static void (*orig_setRate)(AVPlayer *, SEL, float);
static void hook_setRate(AVPlayer *self, SEL _cmd, float rate) {
	QSBridge *b = atomic_load(&gCur);
	double heard = NAN;
	unsigned gen = 0;
	if (b && b->item == (__bridge const void *)self.currentItem && atomic_load(&b->state) != QSDone) {
		if (rate > 0 && fabsf(rate - self.rate) < 0.001f && QSNow() < b->at) return QSLog(@"seek %.2f: kept the scheduled start, TIDAL asked for rate %.1f", b->t, rate);
		if (rate <= 0) gen = QSHold(b->item, heard = QSVirtual(b->item));
		QSCancel([NSString stringWithFormat:@"TIDAL set rate %.1f", rate]);
	}
	orig_setRate(self, _cmd, rate);
	QSSeekBack(self, heard, gen);
}

static void (*orig_p1)(AVPlayer *, SEL, CMTime);
static void hook_p1(AVPlayer *self, SEL _cmd, CMTime t) {
	QSAddPlayer(self);
	if (!QSEnter(self, self.currentItem, t, nil, self, _cmd)) orig_p1(self, _cmd, t);
	tDepth--;
}

static void (*orig_p2)(AVPlayer *, SEL, CMTime, id);
static void hook_p2(AVPlayer *self, SEL _cmd, CMTime t, id done) {
	QSAddPlayer(self);
	if (!QSEnter(self, self.currentItem, t, done, self, _cmd)) orig_p2(self, _cmd, t, done);
	tDepth--;
}

static void (*orig_p3)(AVPlayer *, SEL, CMTime, CMTime, CMTime);
static void hook_p3(AVPlayer *self, SEL _cmd, CMTime t, CMTime before, CMTime after) {
	QSAddPlayer(self);
	if (!QSEnter(self, self.currentItem, t, nil, self, _cmd)) orig_p3(self, _cmd, t, before, after);
	tDepth--;
}

static void (*orig_p4)(AVPlayer *, SEL, CMTime, CMTime, CMTime, id);
static void hook_p4(AVPlayer *self, SEL _cmd, CMTime t, CMTime before, CMTime after, id done) {
	QSAddPlayer(self);
	if (!QSEnter(self, self.currentItem, t, done, self, _cmd)) orig_p4(self, _cmd, t, before, after, done);
	tDepth--;
}

static void (*orig_i1)(AVPlayerItem *, SEL, CMTime);
static void hook_i1(AVPlayerItem *self, SEL _cmd, CMTime t) {
	if (!QSEnter(QSPlayerFor(self), self, t, nil, self, _cmd)) orig_i1(self, _cmd, t);
	tDepth--;
}

static void (*orig_i2)(AVPlayerItem *, SEL, CMTime, id);
static void hook_i2(AVPlayerItem *self, SEL _cmd, CMTime t, id done) {
	if (!QSEnter(QSPlayerFor(self), self, t, done, self, _cmd)) orig_i2(self, _cmd, t, done);
	tDepth--;
}

static void (*orig_i3)(AVPlayerItem *, SEL, CMTime, CMTime, CMTime);
static void hook_i3(AVPlayerItem *self, SEL _cmd, CMTime t, CMTime before, CMTime after) {
	if (!QSEnter(QSPlayerFor(self), self, t, nil, self, _cmd)) orig_i3(self, _cmd, t, before, after);
	tDepth--;
}

static void (*orig_i4)(AVPlayerItem *, SEL, CMTime, CMTime, CMTime, id);
static void hook_i4(AVPlayerItem *self, SEL _cmd, CMTime t, CMTime before, CMTime after, id done) {
	if (!QSEnter(QSPlayerFor(self), self, t, done, self, _cmd)) orig_i4(self, _cmd, t, before, after, done);
	tDepth--;
}

#pragma mark - Settings

static NSString *QSL(NSString *en) {
	static NSString *(*core)(NSString *);
	if (!core) core = (NSString *(*)(NSString *))dlsym(RTLD_DEFAULT, "TTLang");
	return core ? core(en) : en;
}

@interface QSSettings : NSObject
@end
@implementation QSSettings
+ (NSArray *)ttSections {
	return @[ @{ @"items": @[ @{ @"type": @"stepper", @"key": kTrimKey, @"default": @0, @"title": QSL(@"Handoff timing"), @"min": @-30, @"max": @30, @"step": @5,
	                              @"format": ^NSString *(double ms) { return ms ? [NSString stringWithFormat:@"%@%.0f ms", ms > 0 ? @"+" : @"−", fabs(ms)] : QSL(@"None"); },
	                              @"set": ^(id v) { gTrim = [v integerValue] / 1000.0; } } ],
	             @"footer": QSL(@"A song start, a lyric tap or a seek plays from Perigee first and hands over to TIDAL about a second later. "
	                            @"If you hear a tiny skip there, try other values. If the skip is easy to hear, we recommend turning this feature off.") } ];
}
@end

#pragma mark - Clock

static double QSVirtual(const void *item) {
	QSBridge *b = atomic_load(&gCur);
	if (!b || b->item != item || atomic_load(&b->state) == QSDone) return item && atomic_load(&gHeldItem) == item ? atomic_load(&gHeldAt) : NAN;
	double now = QSNow(), back = atomic_load(&b->handoff);
	if (!isnan(back) && now >= back) return NAN;
	return MIN(b->tp + b->shift, b->t + MAX(0.0, now - b->start));
}

static id (*orig_addPeriodic)(AVPlayer *, SEL, CMTime, dispatch_queue_t, void (^)(CMTime));
static id hook_addPeriodic(AVPlayer *self, SEL _cmd, CMTime interval, dispatch_queue_t queue, void (^block)(CMTime)) {
	if (!block) return orig_addPeriodic(self, _cmd, interval, queue, block);
	__weak AVPlayer *weak = self;
	return orig_addPeriodic(self, _cmd, interval, queue, ^(CMTime time) {
		double v = QSVirtual((__bridge const void *)weak.currentItem);
		block(isnan(v) ? time : CMTimeMakeWithSeconds(v, 1000000));
	});
}

static CMTime (*orig_playerTime)(AVPlayer *, SEL);
static CMTime hook_playerTime(AVPlayer *self, SEL _cmd) {
	double v = QSVirtual((__bridge const void *)self.currentItem);
	return isnan(v) ? orig_playerTime(self, _cmd) : CMTimeMakeWithSeconds(v, 1000000);
}

static CMTime hook_itemTime(AVPlayerItem *self, SEL _cmd) {
	double v = QSVirtual((__bridge const void *)self);
	return isnan(v) ? orig_itemTime(self, _cmd) : CMTimeMakeWithSeconds(v, 1000000);
}

static void QSSwap(Class c, SEL sel, IMP imp, void *orig) {
	Method m = class_getInstanceMethod(c, sel);
	if (!m) return QSLog(@"missing %@ %@", c, NSStringFromSelector(sel));
	if (class_addMethod(c, sel, imp, method_getTypeEncoding(m))) *(IMP *)orig = method_getImplementation(m);
	else *(IMP *)orig = method_setImplementation(m, imp);
}

__attribute__((constructor)) static void QSInit(void) {
	id enabled = [NSUserDefaults.standardUserDefaults objectForKey:@"tt.TidalQuickSeek.enabled"];
	if (enabled && ![enabled boolValue] && NSClassFromString(@"TTCore")) return QSLog(@"turned off in TidalCore's settings");
	TTAudioAddFn add = dlsym(RTLD_DEFAULT, "TTAudioAdd");
	gChainNew = dlsym(RTLD_DEFAULT, "TTAudioChainNew");
	gChainRun = dlsym(RTLD_DEFAULT, "TTAudioChainRun");
	gChainFree = dlsym(RTLD_DEFAULT, "TTAudioChainFree");
	gFile = dlsym(RTLD_DEFAULT, "TTAudioFile");
	gHead = dlsym(RTLD_DEFAULT, "TTAudioHead");
	TTAudioSetStartFn setStart = dlsym(RTLD_DEFAULT, "TTAudioSetStart");
	if (!add || !gChainNew || !gChainRun || !gChainFree || !gFile) return QSLog(@"needs TidalCore");
	gQueue = dispatch_queue_create("TidalQuickSeek", DISPATCH_QUEUE_SERIAL);
	gPlayers = [NSHashTable weakObjectsHashTable];
	id lead = [NSUserDefaults.standardUserDefaults objectForKey:kLeadKey];
	if (lead) gLead = MIN(1.5, MAX(0.6, [lead doubleValue]));
	gTrim = [NSUserDefaults.standardUserDefaults integerForKey:kTrimKey] / 1000.0;
	static const TTAudioStage stage = { NULL, NULL, QSPrepare, QSProcess, QSFree };
	add(&stage);
	if (setStart) setStart(QSStart);
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), gQueue, ^{
		double t0 = QSNow();
		tBuilding = YES;
		void *chain = gChainNew(@"perigee://warm", kRate, kCh, kChunk);
		tBuilding = NO;
		if (chain) gChainFree(chain);
		QSLog(@"warmed up in %.0f ms", (QSNow() - t0) * 1000);
	});
	QSSwap(AVPlayer.class, @selector(seekToTime:), (IMP)hook_p1, &orig_p1);
	QSSwap(AVPlayer.class, @selector(seekToTime:completionHandler:), (IMP)hook_p2, &orig_p2);
	QSSwap(AVPlayer.class, @selector(seekToTime:toleranceBefore:toleranceAfter:), (IMP)hook_p3, &orig_p3);
	QSSwap(AVPlayer.class, @selector(seekToTime:toleranceBefore:toleranceAfter:completionHandler:), (IMP)hook_p4, &orig_p4);
	QSSwap(AVPlayerItem.class, @selector(seekToTime:), (IMP)hook_i1, &orig_i1);
	QSSwap(AVPlayerItem.class, @selector(seekToTime:completionHandler:), (IMP)hook_i2, &orig_i2);
	QSSwap(AVPlayerItem.class, @selector(seekToTime:toleranceBefore:toleranceAfter:), (IMP)hook_i3, &orig_i3);
	QSSwap(AVPlayerItem.class, @selector(seekToTime:toleranceBefore:toleranceAfter:completionHandler:), (IMP)hook_i4, &orig_i4);
	QSSwap(AVPlayer.class, @selector(currentTime), (IMP)hook_playerTime, &orig_playerTime);
	QSSwap(AVPlayer.class, @selector(setRate:), (IMP)hook_setRate, &orig_setRate);
	QSSwap(AVPlayer.class, @selector(addPeriodicTimeObserverForInterval:queue:usingBlock:), (IMP)hook_addPeriodic, &orig_addPeriodic);
	QSSwap(AVPlayerItem.class, @selector(currentTime), (IMP)hook_itemTime, &orig_itemTime);
	if (class_getMethodImplementation(AVQueuePlayer.class, @selector(seekToTime:completionHandler:)) != (IMP)hook_p2) QSLog(@"AVQueuePlayer has its own seek");
	// queue:nil and a hop to main: with queue:main the posting thread waits for main, a deadlock when it holds a lock main wants
	[NSNotificationCenter.defaultCenter addObserverForName:AVPlayerRateDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
		AVPlayer *p = [note.object isKindOfClass:AVPlayer.class] ? note.object : nil;
		dispatch_async(dispatch_get_main_queue(), ^{
			QSAddPlayer(p);
			QSBridge *b = atomic_load(&gCur);
			if (p && p.rate == 0 && b && b->item == (__bridge const void *)p.currentItem) {
				double heard = QSVirtual(b->item);
				unsigned gen = QSHold(b->item, heard);
				QSCancel(@"TIDAL paused");
				QSSeekBack(p, heard, gen);
			}
			if (QSPlaying() || !gEngine.isRunning || atomic_load(&gStarting)) return;
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
				if (QSPlaying() || !gEngine.isRunning || atomic_load(&gStarting)) return;
				@synchronized (AVAudioEngine.class) {
					[gEngine pause];
				}
				QSLog(@"engine: paused with TIDAL");
			});
		});
	}];
	QSLog(@"loaded, lead %.0f ms", gLead * 1000);
}
