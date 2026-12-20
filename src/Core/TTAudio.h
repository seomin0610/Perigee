#import <Foundation/Foundation.h>

// Shared by TidalCore (host) and the tweaks that add stages; keep the layout in sync.
typedef struct {
	BOOL (*wantsV1)(void);
	NSData *(*manifest)(NSData *json, BOOL v1);
	void *(*prepare)(NSString *uri, double rate, unsigned ch, unsigned maxFrames);
	void (*process)(void *ctx, float **p, unsigned stride, size_t frames, BOOL start, double time);
	void (*free)(void *ctx);
} TTAudioStage;

typedef void (*TTAudioAddFn)(const TTAudioStage *stage);

typedef void (*TTAudioSourceFn)(NSString *track, NSURLRequest *manifest, void (^done)(NSArray<NSURL *> *parts, NSDictionary *info));
typedef void (*TTAudioSetSourceFn)(TTAudioSourceFn source);

typedef void (*TTAudioSetCacheFn)(long long bytes, int headTracks, BOOL wifiOnly);

typedef void *(*TTAudioChainNewFn)(NSString *uri, double rate, unsigned ch, unsigned maxFrames);
typedef void (*TTAudioChainRunFn)(void *chain, float **p, unsigned stride, size_t frames, BOOL start);
typedef void (*TTAudioChainFreeFn)(void *chain);

typedef BOOL (*TTAudioStartFn)(id player);
typedef void (*TTAudioSetStartFn)(TTAudioStartFn start);
typedef NSURL *(*TTAudioHeadFn)(NSURL *url);
typedef NSDictionary *(*TTAudioOfflineFn)(NSString *uri);
