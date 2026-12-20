#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>
#import <os/log.h>
#import <dlfcn.h>

static inline void LLLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static inline void LLLog(NSString *fmt, ...) {
	va_list args;
	va_start(args, fmt);
	NSString *line = [[NSString alloc] initWithFormat:fmt arguments:args];
	va_end(args);
	os_log(OS_LOG_DEFAULT, "[TidalLockLyrics] %{public}@", line);
}

static inline BOOL LLOn(NSString *k) {
	id v = [NSUserDefaults.standardUserDefaults objectForKey:[@"ll." stringByAppendingString:k]];
	return v ? [v boolValue] : ![k isEqualToString:@"full"] && ![k isEqualToString:@"moving"];
}

static inline id LLAs(id v, Class c) { return [v isKindOfClass:c] ? v : nil; }

static inline NSString *LLL(NSString *en) {
	static NSString *(*core)(NSString *);
	if (!core) core = (NSString *(*)(NSString *))dlsym(RTLD_DEFAULT, "TTLang");
	return core ? core(en) : en;
}

extern NSMutableDictionary<NSString *, NSArray<NSString *> *> *gTidalTitles;
extern NSURLRequest *gTidalReq;
NSMutableURLRequest *LLTidalRequest(NSString *path, NSArray<NSURLQueryItem *> *query);
void LLSend(BOOL force);
BOOL LLScreenOff(void);

NSDictionary *LLArtFor(NSDictionary *info);
BOOL LLArtAvailable(void);
void LLArtReset(BOOL files);
unsigned long long LLArtCacheBytes(void);
NSString *LLTallKey(void);
id LLCard(NSDictionary *info, NSString *now, NSString *tr, NSString *next, NSInteger dots, double at, BOOL shown);
void LLCardInto(NSMutableDictionary *d, id card);

void LLSettingsInit(void);
