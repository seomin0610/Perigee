#import <UIKit/UIKit.h>
#import <dlfcn.h>

#define RLLog(fmt, ...) RLLogLine([NSString stringWithFormat:fmt, ##__VA_ARGS__])
void RLLogLine(NSString *line);

#define RLDefaults [NSUserDefaults standardUserDefaults]
static inline BOOL RLBool(NSString *k, BOOL d) { id v = [RLDefaults objectForKey:[@"rl." stringByAppendingString:k]]; return v ? [v boolValue] : d; }
static inline double RLNum(NSString *k, double d) { id v = [RLDefaults objectForKey:[@"rl." stringByAppendingString:k]]; return v ? [v doubleValue] : d; }
static inline void RLSet(NSString *k, id v) { [RLDefaults setObject:v forKey:[@"rl." stringByAppendingString:k]]; }

@interface RLSyl : NSObject
@property (nonatomic, copy) NSString *text; // may end with a space = word boundary
@property (nonatomic) double start, end;
@property (nonatomic, copy) NSArray *ruby;
@end

@interface RLLine : NSObject
@property (nonatomic) double start, end;
@property (nonatomic, copy) NSArray<RLSyl *> *main, *bg;
@property (nonatomic, copy) NSArray<RLSyl *> *tr, *ro;
@property (nonatomic) NSMutableDictionary<NSString *, NSArray<RLSyl *> *> *mx;
@property (nonatomic, copy) NSString *key, *lang;
@property (nonatomic) BOOL right, trOwn;
@end

typedef NS_ENUM(NSInteger, RLStatus) { RLStatusIdle, RLStatusLoading, RLStatusOK, RLStatusMissing };

NSInteger RLGet(NSString *url, NSDictionary *headers, NSTimeInterval timeout, NSData **out);
NSInteger RLGetFull(NSString *url, NSDictionary *headers, NSTimeInterval timeout, NSData **out, NSHTTPURLResponse **resp);
NSInteger RLPost(NSString *url, NSDictionary *headers, NSData *body, NSTimeInterval timeout, NSData **out);
NSString *RLEnc(NSString *s);
void RLPruneDisk(NSString *dir, NSUInteger max);
NSString *RLLineKey(NSString *s);
NSArray<RLSyl *> *RLWords(NSString *text, double t);
void RLTranslate(NSArray<RLLine *> *lines, NSString *title, NSString *artist, NSString *lang, NSString *(^trackId)(void), void (^done)(BOOL found));
NSString *RLTrLabel(NSString *source);
NSString *RLTrPicked(NSString *title, NSString *artist, NSString *lang);
void RLTrPick(NSString *title, NSString *artist, NSString *lang, NSString *source);
void RLTrProviders(NSArray<RLLine *> *lines, NSString *title, NSString *artist, NSString *lang, NSString *trackId, void (^done)(NSArray<NSArray *> *items));
void RLTrAuto(NSArray<RLLine *> *lines, NSString *title, NSString *artist, NSString *lang, void (^done)(NSString *source));
BOOL RLTranslateKeep(NSString *title, NSString *artist, NSString *trackId, NSString *dir);
NSString *RLCacheBase(NSString *key);
BOOL RLInLang(RLLine *l, NSString *lang);

#define kRLTrLangs (@[ @"ko", @"en", @"ja", @"zh", @"es", @"fr", @"de", @"pt", @"it", @"ru", @"vi", @"th", @"id", @"tr", @"tl", @"nl", @"pl", @"ar", @"hi" ])

static inline NSString *RLTrLang(void) {
	NSString *l = [RLDefaults stringForKey:@"rl.trLang"] ?: [NSLocale.preferredLanguages.firstObject substringToIndex:MIN(2, NSLocale.preferredLanguages.firstObject.length)];
	return [kRLTrLangs containsObject:l] ? l : @"en";
}

static inline NSArray<RLSyl *> *RLTrFor(RLLine *l) {
	NSString *lang = RLTrLang();
	if (!RLBool(@"tr", NO) || RLInLang(l, lang)) return nil;
	// a TTML source's English translation vs. VIBE/Musixmatch/NetEase's
	NSArray *api = [lang isEqualToString:@"en"] ? l.tr : nil, *own = l.mx[lang];
	return l.trOwn || (own.count && !api.count) ? own : api;
}
void RLFetch(NSString *title, NSString *artist, NSString *isrc, double duration, BOOL flush, void (^done)(NSArray<RLLine *> *lines));
void RLFetchKeep(NSString *title, NSString *artist, NSString *isrc, double duration, NSString *keep, dispatch_block_t settled);
double RLISODuration(NSString *s);
NSString *RLOfflineDir(NSString *title, NSString *artist, double duration);
NSDictionary *RLOfflineTrack(NSString *trackId);
void RLOfflineTasks(NSData *data);
BOOL RLCanvasKeep(NSString *title, NSString *artist, double duration, NSArray *seen, NSString *file);
BOOL RLCoverKeep(NSString *album, NSString *artist, NSString *title, NSString *file, NSString *covers);
NSString *RLSourceName(NSArray<RLLine *> *lines);
NSString *RLSourceLabel(NSString *source);
NSString *RLPicked(NSString *title, NSString *artist);
void RLPick(NSString *title, NSString *artist, NSString *source);
void RLProviders(NSString *title, NSString *artist, void (^done)(NSArray<NSString *> *sources, NSString *autoSource));
void RLCompareLyrics(NSString *title, NSString *artist, void (^done)(NSArray<NSDictionary *> *items));
void RLTrCompare(NSArray<RLLine *> *lines, NSString *title, NSString *artist, NSString *lang, void (^done)(NSArray<NSArray *> *items));
UIViewController *RLComparePage(dispatch_block_t picked);
NSAttributedString *RLCredit(NSArray<RLLine *> *lines);
NSArray<NSNumber *> *RLSides(NSArray *singers, NSDictionary<NSString *, NSString *> *types);
RLSyl *RLMakeSyl(NSString *text, double start, double end);
RLLine *RLMakeLine(double start, double end, NSMutableArray<RLSyl *> *main, NSMutableArray<RLSyl *> *bg, NSString *keyText, BOOL right);
NSString *RLCollapse(NSString *s);
double RLClock(NSString *s);
NSDictionary *RLMxm(NSString *method, NSString *query, NSInteger *status);
NSString *RLMxmToken(NSString *rejected);
NSData *RLUnisonGet(NSString *title, NSString *artist, double duration);
NSData *RLBiniGet(NSString *title, NSString *artist, NSString *isrc, double duration);
NSData *RLMxmGet(NSString *title, NSString *artist, NSString *isrc, double duration);
NSData *RLSpicyGet(NSString *title, NSString *artist, NSString *isrc, double duration);
BOOL RLHasDefaultSpicyKey(void);
NSData *RLLrclibGet(NSString *title, NSString *artist, double duration);
NSData *RLBetterGet(NSString *title, NSString *artist, double duration);
NSData *RLYoulyGet(NSString *title, NSString *artist, NSString *isrc, double duration);
NSData *RLPaxGet(NSString *title, NSString *artist, double duration);
NSData *RLKugouGet(NSString *title, NSString *artist, double duration);
NSArray<RLLine *> *RLParseYouly(NSData *d);
NSArray<RLLine *> *RLParsePax(NSData *d, BOOL romanize);
NSArray<RLLine *> *RLParseLrclib(NSData *d);
NSArray<RLLine *> *RLParseTTML(NSData *d, BOOL romanize);
NSArray<RLLine *> *RLParseMxm(NSData *d);
NSArray<RLLine *> *RLParseSpicy(NSData *d, BOOL romanize, NSAttributedString **credit);
NSArray<RLLine *> *RLParseUnison(NSData *d, BOOL romanize, NSAttributedString **credit);
NSMutableAttributedString *RLProvidedBy(NSString *name, NSURL *url);
void RLRomanize(NSArray<RLLine *> *lines, BOOL below);
void RLFurigana(NSArray<RLLine *> *lines);
NSArray<RLSyl *> *RLUnits(RLLine *l, double next, BOOL split, double *end);

@protocol RLStage <NSObject>
- (void)tick:(double)t playing:(BOOL)playing;
@end
UIView<RLStage> *RLStarsMake(NSArray<RLLine *> *lines, CGRect frame);
UIView<RLStage> *RLInkMake(NSArray<RLLine *> *lines, CGRect frame, double duration, NSString *key);
void RLCoverTrack(NSString *title, NSString *artist, NSString *album, double duration);
void RLTrackSeen(NSString *title, NSString *isrc, double duration, NSString *trackId);
void RLCoverSync(UIView *player);
CALayer *RLCoverLayer(UIView *player);
void RLCoverSetting(void);
NSArray *RLSeen(NSString *title, double duration);
void RLTidalSeen(NSURLRequest *req);
BOOL RLArtistURL(NSURL *url);
void RLArtistPatch(NSURL *url, NSData *data, void (^done)(NSData *patched));
Class RLArtProtocolClass(void);
NSString *RLSpicyKey(void);
void RLCanvasTrack(NSString *title, NSString *artist, double duration);
void RLCanvasSetting(void);
void RLCanvasReload(void);
BOOL RLCanvasCovering(void);
BOOL RLCanvasShowing(void);
BOOL RLCanvasHas(void);
UIColor *RLCanvasTint(void);
@class AVPlayer;
BOOL RLDuetTick(NSArray<AVPlayer *> *players);

@interface RLStore : NSObject
+ (instancetype)shared;
@property (nonatomic, readonly, copy) NSString *title, *artist;
@property (nonatomic, readonly) NSArray<RLLine *> *lines;
@property (nonatomic, readonly) RLStatus status;
@property (nonatomic, readonly) UIImage *artwork;
@property (nonatomic, readonly) BOOL playing;
@property (nonatomic, readonly) BOOL between;
- (double)now;
- (double)duration;
- (void)refetch;
- (void)refetch:(BOOL)flush;
- (void)refresh;
- (void)translate;
- (void)translate:(BOOL)force;
- (void)seek:(double)t;
@end

UIView *RLPlayerView(void);

@interface RLLyricsView : UIView
@property (nonatomic, weak, readonly) UIScrollView *tidal;
+ (instancetype)attachTo:(UIScrollView *)tidal;
- (void)detach;
- (void)reload;
- (void)rebuild;
- (void)retranslate;
- (void)restart;
@end

@interface RLBackdrop : UIView
@property (nonatomic, weak) UIView *follow;
@property (nonatomic, readonly) BOOL ready;
@property (nonatomic, readonly) BOOL hasFrame;
@property (nonatomic) BOOL plain;
@property (nonatomic, readonly) UIColor *avgColor;
- (void)setCover:(UIImage *)cover;
- (void)tick;
- (void)restart;
@end

void RLCanvasSync(RLBackdrop *backdrop, UIView *player, BOOL lyrics);

void RLOpenSettings(UIViewController *from);
RLLyricsView *RLLyricsPrebuild(void);
void RLSettingsChanged(NSString *key);
@class UIFont;
typedef NS_ENUM(NSInteger, RLFontRole) { RLFontMain, RLFontBg, RLFontTr, RLFontCredit };
UIFont *RLLyricFont(RLFontRole role, CGFloat size);
NSString *RLFontName(RLFontRole role);
UIViewController *RLFontPage(void);
void RLResetSettings(void);
static inline BOOL RLCoreOff(void) { id v = [RLDefaults objectForKey:@"tt.PerigeeLyrics.enabled"]; return v && ![v boolValue] && NSClassFromString(@"TTCore"); }
BOOL RLLoopMayPlay(void);
void RLClearCache(void);
void RLReplay(void);

static inline BOOL RLWatchSynced(NSString *k) { return [k hasPrefix:@"rl."] && ![k hasPrefix:@"rl.font"] && ![k isEqualToString:@"rl.mxmToken"] && ![k isEqualToString:@"rl.romanBelow"] && ![k isEqualToString:@"rl.furigana"]; }

static inline NSString *RLL(NSString *en) {
	static NSString *(*core)(NSString *);
	if (!core) core = (NSString *(*)(NSString *))dlsym(RTLD_DEFAULT, "TTLang");
	return core ? core(en) : en;
}
