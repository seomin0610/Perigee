#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreML/CoreML.h>
#import <dlfcn.h>
#import <mach-o/getsect.h>
#import <objc/runtime.h>
#import <stdatomic.h>
#import "RL.h"
#import "RLDuet.h"

@interface RLDuetRun : NSObject {
@public
	_Atomic(bool) cancelled;
	const float *chunk;
}
@property (nonatomic, copy) NSString *name;
@end
@implementation RLDuetRun
@end

static RLDuetRun *gRun;
static NSMutableSet<NSString *> *gFailed;
static char kChecked;

static NSString *RLDuetPath(NSString *name) {
	static NSString *dir;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		dir = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"RLDuet"];
		[NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
		RLPruneDisk(dir, 300);
	});
	return [dir stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"v2"]];
}

static OSStatus RLDuetFeed(void *ref, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts, UInt32 bus, UInt32 n, AudioBufferList *io) {
	RLDuetRun *run = (__bridge RLDuetRun *)ref;
	for (UInt32 b = 0; b < io->mNumberBuffers; b++) {
		if (io->mBuffers[b].mData) memcpy(io->mBuffers[b].mData, run->chunk, n * sizeof(float));
		else io->mBuffers[b].mData = (void *)run->chunk;
		io->mBuffers[b].mDataByteSize = n * sizeof(float);
	}
	return noErr;
}

static AudioUnit RLIsolator(double rate, UInt32 max, RLDuetRun *run, double *latency) {
	if (@available(iOS 16.0, *)) {
		AudioComponentDescription desc = { kAudioUnitType_Effect, kAudioUnitSubType_AUSoundIsolation, kAudioUnitManufacturer_Apple, 0, 0 };
		AudioComponent comp = AudioComponentFindNext(NULL, &desc);
		AudioUnit au = NULL;
		if (!comp || AudioComponentInstanceNew(comp, &au)) return NULL;
		AudioStreamBasicDescription f = { rate, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved, 4, 1, 4, 1, 32, 0 };
		UInt32 off = 1;
		AURenderCallbackStruct cb = { RLDuetFeed, (__bridge void *)run };
		AudioUnitSetProperty(au, kAudioUnitProperty_OfflineRender, kAudioUnitScope_Global, 0, &off, sizeof off);
		OSStatus e = AudioUnitSetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof f);
		if (!e) e = AudioUnitSetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &f, sizeof f);
		if (!e) e = AudioUnitSetProperty(au, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &max, sizeof max);
		if (!e) e = AudioUnitSetProperty(au, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, sizeof cb);
		if (!e) {
			if (@available(iOS 18.0, *)) AudioUnitSetParameter(au, kAUSoundIsolationParam_SoundToIsolate, kAudioUnitScope_Global, 0, kAUSoundIsolationSoundType_HighQualityVoice, 0);
			AudioUnitSetParameter(au, kAUSoundIsolationParam_WetDryMixPercent, kAudioUnitScope_Global, 0, 100, 0);
			e = AudioUnitInitialize(au);
		}
		if (e) {
			AudioComponentInstanceDispose(au);
			return NULL;
		}
		Float64 lat = 0;
		UInt32 size = sizeof lat;
		AudioUnitGetProperty(au, kAudioUnitProperty_Latency, kAudioUnitScope_Global, 0, &lat, &size);
		*latency = lat;
		return au;
	}
	return NULL;
}

static MLModel *RLSpeakerModel(void) {
	static MLModel *model;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		Dl_info info;
		unsigned long size = 0;
		uint8_t *p = dladdr((void *)RLSpeakerModel, &info) ? getsectiondata(info.dli_fbase, "__TEXT", "__rlspk", &size) : NULL;
		if (!p) return RLLog(@"duet: no speaker model in the dylib");
		NSFileManager *fm = NSFileManager.defaultManager;
		NSString *dir = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"RLSpeaker"];
		NSURL *compiled = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%lu.mlmodelc", size]]];
		NSError *e;
		if (![fm fileExistsAtPath:compiled.path]) {
			[fm removeItemAtPath:dir error:nil];
			[fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
			NSURL *raw = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"RLSpeaker.mlmodel"]];
			[[NSData dataWithBytesNoCopy:p length:size freeWhenDone:NO] writeToURL:raw atomically:YES];
			NSURL *tmp = [MLModel compileModelAtURL:raw error:&e];
			[fm removeItemAtURL:raw error:nil];
			if (!tmp || ![fm moveItemAtURL:tmp toURL:compiled error:&e]) return RLLog(@"duet: can't compile the speaker model (%@)", e.localizedDescription);
		}
		model = [MLModel modelWithContentsOfURL:compiled configuration:[MLModelConfiguration new] error:&e];
		if (!model) RLLog(@"duet: can't load the speaker model (%@)", e.localizedDescription);
	});
	return model;
}

static NSData *RLDuetEmbed(const float *voice, size_t n, double offset, RLDuetRun *run) {
	MLModel *model = RLSpeakerModel();
	size_t chunks = n / 1600, frames = RLFbankFrames(n);
	if (!model || !chunks || !frames) return model ? [NSData data] : nil;
	float *rms = malloc(chunks * sizeof(float)), *sorted = malloc(chunks * sizeof(float)), *fb = malloc(frames * RL_FB_BINS * sizeof(float));
	for (size_t c = 0; c < chunks; c++) {
		double e = 0;
		for (size_t i = c * 1600; i < (c + 1) * 1600; i++) e += voice[i] * voice[i];
		sorted[c] = rms[c] = sqrtf((float)(e / 1600));
	}
	qsort_b(sorted, chunks, sizeof(float), ^int(const void *a, const void *b) { float x = *(const float *)a, y = *(const float *)b; return (x > y) - (x < y); });
	float loud = sorted[(size_t)(chunks * 0.9)];
	RLFbank(voice, n, fb);
	MLMultiArray *in = [[MLMultiArray alloc] initWithShape:@[ @1, @RL_SPK_FRAMES, @RL_FB_BINS ] dataType:MLMultiArrayDataTypeFloat32 error:nil];
	NSMutableData *result = [NSMutableData data];
	BOOL failed = NO;
	for (size_t s = 0; (s + 2) * RL_SPK_RATE <= n && s * 100 + RL_SPK_FRAMES <= frames && !atomic_load(&run->cancelled); s++) {
		unsigned voiced = 0;
		for (size_t c = s * 10; c < s * 10 + 20 && c < chunks; c++) voiced += rms[c] > loud * 0.1f;
		if (voiced < 10) continue;
		const float *w = fb + s * 100 * RL_FB_BINS;
		float mean[RL_FB_BINS] = { 0 }, *dst = in.dataPointer;
		for (unsigned f = 0; f < RL_SPK_FRAMES; f++)
			for (unsigned b = 0; b < RL_FB_BINS; b++) mean[b] += w[f * RL_FB_BINS + b] / RL_SPK_FRAMES;
		for (unsigned f = 0; f < RL_SPK_FRAMES; f++)
			for (unsigned b = 0; b < RL_FB_BINS; b++) dst[f * RL_FB_BINS + b] = w[f * RL_FB_BINS + b] - mean[b];
		NSError *e;
		id<MLFeatureProvider> out = [model predictionFromFeatures:[[MLDictionaryFeatureProvider alloc] initWithDictionary:@{ @"fbank": in } error:nil] error:&e];
		MLMultiArray *em = [out featureValueForName:@"embedding"].multiArrayValue;
		if (em.count < RL_SPK_DIM) {
			RLLog(@"duet: speaker model failed (%@)", e.localizedDescription ?: @"no embedding");
			failed = YES;
			break;
		}
		float rec[RL_SPK_DIM + 1], norm = 0;
		rec[0] = (float)(offset + s + 1);
		for (unsigned d = 0; d < RL_SPK_DIM; d++) rec[d + 1] = em[d].floatValue, norm += rec[d + 1] * rec[d + 1];
		norm = sqrtf(norm);
		for (unsigned d = 0; d < RL_SPK_DIM && norm > 0; d++) rec[d + 1] /= norm;
		[result appendBytes:rec length:sizeof rec];
	}
	free(rms), free(sorted), free(fb);
	return failed || atomic_load(&run->cancelled) ? nil : result;
}

static NSData *RLDuetAnalyze(NSURL *url, RLDuetRun *run) {
	enum { kChunk = 1024 };
	const double rate = 44100;
	AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:nil];
	__block AVAssetTrack *track;
	dispatch_semaphore_t sem = dispatch_semaphore_create(0);
	[asset loadTracksWithMediaType:AVMediaTypeAudio completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *e) {
		track = tracks.firstObject;
		dispatch_semaphore_signal(sem);
	}];
	dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
	AVAssetReader *reader = track ? [AVAssetReader assetReaderWithAsset:asset error:nil] : nil;
	AVAssetReaderTrackOutput *out = track ? [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:@{
		AVFormatIDKey: @(kAudioFormatLinearPCM), AVSampleRateKey: @(rate), AVNumberOfChannelsKey: @1, AVLinearPCMBitDepthKey: @32,
		AVLinearPCMIsFloatKey: @YES, AVLinearPCMIsNonInterleaved: @NO, AVLinearPCMIsBigEndianKey: @NO
	}] : nil;
	if (!reader || ![reader canAddOutput:out]) return nil;
	[reader addOutput:out];
	double latency = 0;
	AudioUnit au = RLIsolator(rate, kChunk, run, &latency);
	AVAudioFormat *inFormat = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:rate channels:1 interleaved:NO];
	AVAudioFormat *outFormat = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:RL_SPK_RATE channels:1 interleaved:NO];
	AVAudioConverter *conv = [[AVAudioConverter alloc] initFromFormat:inFormat toFormat:outFormat];
	AVAudioPCMBuffer *inBuf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:inFormat frameCapacity:kChunk], *outBuf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:outFormat frameCapacity:kChunk];
	if (!au || !conv || ![reader startReading]) {
		if (au) AudioUnitUninitialize(au), AudioComponentInstanceDispose(au);
		return nil;
	}
	double origin = NAN;
	unsigned fill = 0;
	uint64_t done = 0;
	float buf[kChunk], vocalCopy[kChunk];
	NSMutableData *pcm = [NSMutableData data], *voice = [NSMutableData data];
	BOOL failed = NO;
	while (!atomic_load(&run->cancelled) && !failed) {
		CMSampleBufferRef sb = [out copyNextSampleBuffer];
		if (!sb) break;
		if (isnan(origin)) {
			CMTime pts = CMSampleBufferGetPresentationTimeStamp(sb);
			origin = CMTIME_IS_NUMERIC(pts) ? CMTimeGetSeconds(pts) : 0;
		}
		CMBlockBufferRef bb = CMSampleBufferGetDataBuffer(sb);
		size_t len = bb ? CMBlockBufferGetDataLength(bb) : 0;
		pcm.length = len;
		if (len && !CMBlockBufferCopyDataBytes(bb, 0, len, pcm.mutableBytes)) {
			const float *x = pcm.bytes;
			for (size_t i = 0; i < len / sizeof(float) && !failed; i++) {
				buf[fill++] = x[i];
				if (fill < kChunk) continue;
				fill = 0;
				run->chunk = buf;
				AudioUnitRenderActionFlags flags = 0;
				AudioTimeStamp ts = { .mSampleTime = done, .mFlags = kAudioTimeStampSampleTimeValid };
				AudioBufferList abl = { 1, { { 1, sizeof vocalCopy, vocalCopy } } };
				if (AudioUnitRender(au, &flags, &ts, 0, kChunk, &abl)) {
					failed = YES;
					break;
				}
				memcpy(inBuf.floatChannelData[0], abl.mBuffers[0].mData, sizeof vocalCopy);
				inBuf.frameLength = kChunk;
				__block BOOL given = NO;
				outBuf.frameLength = 0;
				[conv convertToBuffer:outBuf error:nil withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount count, AVAudioConverterInputStatus *status) {
					*status = given ? AVAudioConverterInputStatus_NoDataNow : AVAudioConverterInputStatus_HaveData;
					if (given) return nil;
					given = YES;
					return inBuf;
				}];
				[voice appendBytes:outBuf.floatChannelData[0] length:outBuf.frameLength * sizeof(float)];
				done += kChunk;
			}
		}
		CFRelease(sb);
	}
	BOOL complete = reader.status == AVAssetReaderStatusCompleted;
	[reader cancelReading];
	AudioUnitUninitialize(au), AudioComponentInstanceDispose(au);
	if (!complete || failed || atomic_load(&run->cancelled) || !done) return nil;
	return RLDuetEmbed(voice.bytes, voice.length / sizeof(float), origin - latency, run);
}

static void RLDuetStart(NSURL *file) {
	NSString *name = file.lastPathComponent;
	if ([gRun.name isEqualToString:name] || [gFailed containsObject:name]) return;
	if (gRun) atomic_store(&gRun->cancelled, true);
	RLDuetRun *run = [RLDuetRun new];
	run.name = name;
	gRun = run;
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
		double t0 = CACurrentMediaTime();
		NSData *v = RLDuetAnalyze(file, run);
		if (v) [v writeToFile:RLDuetPath(name) atomically:YES];
		double took = CACurrentMediaTime() - t0;
		dispatch_async(dispatch_get_main_queue(), ^{
			if (gRun == run) gRun = nil;
			if (atomic_load(&run->cancelled)) return;
			if (!v) [gFailed addObject:name];
			RLLog(@"duet: %@ %@ in %.1f s, %lu voice windows", name, v ? @"analysed" : @"can't be analysed", took, (unsigned long)(v.length / ((RL_SPK_DIM + 1) * sizeof(float))));
		});
	});
}

static NSURL *RLDuetFile(NSArray<AVPlayer *> *players, double duration) {
	static NSURL *(*file)(NSURL *);
	if (!file) file = dlsym(RTLD_DEFAULT, "TTAudioFile");
	if (!file) return nil;
	for (AVPlayer *p in players) {
		AVPlayerItem *item = p.currentItem;
		if (!item || p.muted || item.presentationSize.width || ![item.asset isKindOfClass:AVURLAsset.class]) continue;
		double d = CMTimeGetSeconds(item.duration);
		if (duration > 0 && isfinite(d) && d > 0 && fabs(d - duration) > 2) continue;
		NSURL *u = file(((AVURLAsset *)item.asset).URL);
		if (u.isFileURL) return u;
	}
	return nil;
}

static BOOL RLDuetMulti(NSString *title, NSString *artist) {
	NSStringCompareOptions o = NSRegularExpressionSearch | NSCaseInsensitiveSearch;
	return [artist ?: @"" rangeOfString:@"(, | & | x | × | feat| ft\\.| with )" options:o].location != NSNotFound
		|| [title ?: @"" rangeOfString:@"(\\(feat|\\[feat|\\(ft\\.|\\(with | feat\\. | ft\\. )" options:o].location != NSNotFound;
}

static BOOL RLDuetSkip(NSArray *lines, NSString *why) {
	objc_setAssociatedObject(lines, &kChecked, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	if (why) RLLog(@"duet: skipped, %@", why);
	return NO;
}

BOOL RLDuetTick(NSArray<AVPlayer *> *players) {
	RLStore *st = RLStore.shared;
	NSArray<RLLine *> *lines = st.lines;
	if (!RLBool(@"duetVoice", YES) || lines.count < 8 || objc_getAssociatedObject(lines, &kChecked) || st.between) return NO;
	for (RLLine *l in lines)
		if (l.right) return RLDuetSkip(lines, nil);
	NSURL *file = RLDuetFile(players, st.duration);
	if (!file) return NO;
	if (!gFailed) gFailed = [NSMutableSet set];
	NSString *name = file.lastPathComponent;
	if ([gFailed containsObject:name]) return RLDuetSkip(lines, @"audio can't be read");
	NSData *voice = [NSData dataWithContentsOfFile:RLDuetPath(name)];
	if (!voice) return RLDuetStart(file), NO;
	size_t n = lines.count, w = voice.length / ((RL_SPK_DIM + 1) * sizeof(float));
	double *start = malloc(n * sizeof(double)), *end = malloc(n * sizeof(double));
	float *times = malloc((w ? w : 1) * sizeof(float)), *emb = malloc((w ? w : 1) * RL_SPK_DIM * sizeof(float)), cos = 1;
	unsigned char *side = calloc(n, 1);
	const float *rec = voice.bytes;
	for (size_t i = 0; i < w; i++) times[i] = rec[i * (RL_SPK_DIM + 1)], memcpy(emb + i * RL_SPK_DIM, rec + i * (RL_SPK_DIM + 1) + 1, RL_SPK_DIM * sizeof(float));
	for (size_t i = 0; i < n; i++) start[i] = lines[i].start, end[i] = lines[i].end;
	int ok = RLDuetSplit(emb, times, w, start, end, n, side, &cos);
	float cut = RLDuetMulti(st.title, st.artist) ? 0.6f : 0.45f;
	ok = ok && cos < cut;
	NSUInteger right = 0;
	if (ok)
		for (size_t i = 0; i < n; i++) lines[i].right = side[i], right += side[i];
	free(start), free(end), free(times), free(emb), free(side);
	RLDuetSkip(lines, nil);
	RLLog(@"duet: %@ voice similarity %.2f (split under %.2f), %lu of %lu lines right%@", name, cos, cut, (unsigned long)right, (unsigned long)n, ok ? @"" : @" (one voice, not split)");
	return right > 0;
}
