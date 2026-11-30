#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <dlfcn.h>
#import <mach-o/getsect.h>
#import <os/log.h>
#import <stdatomic.h>
#import "DSP.h"
#import "../Core/TTAudio.h"

static NSString *const kOn = @"he.on";
static NSString *const kRoutes = @"he.routes";
static NSString *const kRaw = @"https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/";

static void HELog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void HELog(NSString *fmt, ...) {
	va_list args;
	va_start(args, fmt);
	NSString *line = [[NSString alloc] initWithFormat:fmt arguments:args];
	va_end(args);
	os_log(OS_LOG_DEFAULT, "[TidalHeadphoneEQ] %{public}@", line);
}

static NSString *HEL(NSString *en, NSString *ko) {
	NSInteger lang = [NSUserDefaults.standardUserDefaults integerForKey:@"rl.lang"];
	return (lang ? lang == 2 : [NSLocale.preferredLanguages.firstObject hasPrefix:@"ko"]) ? ko : en;
}

static id HEAs(id v, Class c) { return [v isKindOfClass:c] ? v : nil; }

static BOOL HEOn(void) {
	id v = [NSUserDefaults.standardUserDefaults objectForKey:kOn];
	return v ? [v boolValue] : YES;
}

static NSDictionary *HERoutes(void) { return [NSUserDefaults.standardUserDefaults dictionaryForKey:kRoutes] ?: @{}; }

static NSURL *HEDir(void) {
	NSURL *u = [[NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"TidalHeadphoneEQ"];
	[NSFileManager.defaultManager createDirectoryAtURL:u withIntermediateDirectories:YES attributes:nil error:nil];
	return u;
}

static void HESetRoute(NSString *uid, NSDictionary *entry) {
	NSMutableDictionary *r = [HERoutes() mutableCopy];
	NSString *old = HEAs(r[uid], NSDictionary.class)[@"file"];
	if ([old hasPrefix:@"import-"] && ![old isEqualToString:entry[@"file"]]) [NSFileManager.defaultManager removeItemAtURL:[HEDir() URLByAppendingPathComponent:old] error:nil];
	r[uid] = entry;
	[NSUserDefaults.standardUserDefaults setObject:r forKey:kRoutes];
}

static NSString *HEForm(NSString *form) {
	if ([form isEqualToString:@"over-ear"]) return HEL(@"Over-ear", @"오버이어");
	if ([form isEqualToString:@"in-ear"]) return HEL(@"In-ear", @"인이어");
	return HEL(@"Earbud", @"이어버드");
}

static NSString *HEBy(NSDictionary *e) {
	return e[@"by"] ? [NSString stringWithFormat:HEL(@"measured by %@", @"%@ 측정"), e[@"by"]] : HEL(@"Imported from a file", @"파일에서 가져옴");
}

// [name, form, measured by, path under AutoEq results/], made from AutoEq's INDEX.md at build time by models.py
static NSArray<NSArray<NSString *> *> *HEModels(void) {
	static NSArray *models;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		Dl_info info;
		unsigned long size = 0;
		uint8_t *p = dladdr((void *)HEModels, &info) ? getsectiondata(info.dli_fbase, "__TEXT", "__autoeq", &size) : NULL;
		models = HEAs(p ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytesNoCopy:p length:size freeWhenDone:NO] options:0 error:nil] : nil, NSArray.class) ?: @[];
		HELog(@"%lu models", (unsigned long)models.count);
	});
	return models;
}

#pragma mark - Route

static NSString *gUID, *gPort, *gType, *gShown;
// ponytail: a replaced profile is never freed (the tap may still hold it), ~700 B per change
static _Atomic(HEProfile *) gActive;
static _Atomic(bool) gOn;
static _Atomic(double) gNowAt;

static BOOL HEHeadphone(void) {
	return [@[ AVAudioSessionPortHeadphones, AVAudioSessionPortBluetoothA2DP, AVAudioSessionPortBluetoothLE, AVAudioSessionPortBluetoothHFP, AVAudioSessionPortUSBAudio ] containsObject:gType ?: @""];
}

static NSDictionary *HEEntry(void) { return gUID && HEHeadphone() ? HEAs(HERoutes()[gUID], NSDictionary.class) : nil; }

static void HEApply(void);

static void HEFetch(NSString *path, void (^done)(NSString *file)) {
	NSCharacterSet *safe = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/"];
	NSString *rel = [NSString stringWithFormat:@"%@/%@ ParametricEQ.txt", path, path.lastPathComponent];
	NSURL *url = [NSURL URLWithString:[kRaw stringByAppendingString:[rel stringByAddingPercentEncodingWithAllowedCharacters:safe]]];
	[[NSURLSession.sharedSession dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *r, NSError *err) {
		NSString *text = [(NSHTTPURLResponse *)r statusCode] == 200 && data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
		HEProfile p;
		NSString *file = [[path stringByReplacingOccurrencesOfString:@"/" withString:@" ~ "] stringByAppendingString:@".txt"];
		BOOL ok = text && HEParse(text.UTF8String, &p) > 0 && [data writeToURL:[HEDir() URLByAppendingPathComponent:file] atomically:YES];
		HELog(@"fetch %@: %@", path, ok ? @"ok" : [NSString stringWithFormat:@"failed (%ld %@)", (long)[(NSHTTPURLResponse *)r statusCode], err.localizedDescription ?: @""]);
		dispatch_async(dispatch_get_main_queue(), ^{ done(ok ? file : nil); });
	}] resume];
}

static void HEApply(void) {
	AVAudioSessionPortDescription *out = AVAudioSession.sharedInstance.currentRoute.outputs.firstObject;
	gUID = out.UID, gPort = out.portName, gType = out.portType;
	NSDictionary *e = HEEntry();
	static NSString *loaded;
	HEProfile *p = atomic_load(&gActive);
	if (!p || ![loaded isEqualToString:e[@"file"]]) {
		NSString *text = e ? [NSString stringWithContentsOfURL:[HEDir() URLByAppendingPathComponent:e[@"file"]] encoding:NSUTF8StringEncoding error:nil] : nil;
		p = NULL;
		if (text) {
			p = malloc(sizeof *p);
			if (HEParse(text.UTF8String, p) <= 0) free(p), p = NULL;
		} else if (e[@"path"]) {
			HEFetch(e[@"path"], ^(NSString *file) {
				if (file) HEApply();
			});
		}
		loaded = e[@"file"];
		atomic_store(&gActive, p);
	}
	NSString *shown = p ? [NSString stringWithFormat:@"route %@ (%@) -> %@ (%@), preamp %.1f dB, %d filters", gUID, gType, e[@"model"], e[@"by"] ?: @"file", p->preamp, p->n]
	                    : [NSString stringWithFormat:@"route %@ (%@) -> %@", gUID, gType, e ? [e[@"model"] stringByAppendingString:@" (no profile yet)"] : @"none"];
	if (![shown isEqualToString:gShown]) HELog(@"%@", gShown = shown);
	[NSNotificationCenter.defaultCenter postNotificationName:@"TTSettingsChanged" object:nil];
}

#pragma mark - Tap

typedef struct {
	HEDSP dsp;
	const HEProfile *prof;
	double rate;
	unsigned ch;
} HETap;

static BOOL HEWantsV1(void) { return atomic_load(&gOn) && HERoutes().count; }

static void *HEPrepare(NSString *uri, double rate, unsigned ch, unsigned maxFrames) {
	HETap *t = calloc(1, sizeof *t);
	t->rate = rate, t->ch = ch;
	return t;
}

static void HEProcess(void *ctx, float **p, unsigned stride, size_t frames, BOOL start, double time) {
	HETap *t = ctx;
	HEProfile *prof = atomic_load(&gActive);
	if (prof != t->prof) {
		t->prof = prof;
		if (prof) HEDSPSet(&t->dsp, prof, t->rate, t->ch);
		double rate = t->rate, preamp = prof ? prof->preamp : 0;
		int n = prof ? t->dsp.n : 0;
		unsigned ch = t->ch;
		dispatch_async(dispatch_get_main_queue(), ^{
			HELog(@"tap: %@ at %.0f Hz, %u ch, preamp %.1f dB, %d filters", gShown, rate, ch, preamp, n);
		});
	} else if (start)
		memset(t->dsp.z, 0, sizeof t->dsp.z);
	atomic_store(&gNowAt, CFAbsoluteTimeGetCurrent());
	if (prof && atomic_load(&gOn)) HEDSPRun(&t->dsp, p, stride, frames);
}

static void HEFree(void *ctx) { free(ctx); }

#pragma mark - Picker

static UIViewController *HETop(void) {
	UIViewController *vc;
	for (UIScene *s in UIApplication.sharedApplication.connectedScenes)
		for (UIWindow *w in ((UIWindowScene *)HEAs(s, UIWindowScene.class)).windows)
			if (w.isKeyWindow) vc = w.rootViewController;
	while (vc.presentedViewController) vc = vc.presentedViewController;
	return vc;
}

static void HEAlert(NSString *title, NSString *message) {
	UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
	[ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
	[HETop() presentViewController:ac animated:YES completion:nil];
}

static NSString *const kForms[] = { @"over-ear", @"in-ear", @"earbud" };

@interface HEPicker : UITableViewController <UISearchResultsUpdating>
@end

@implementation HEPicker {
	NSString *_uid, *_port, *_busy;
	NSArray<NSArray<NSArray<NSString *> *> *> *_shown;
}

- (instancetype)initWithUID:(NSString *)uid port:(NSString *)port {
	if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
		_uid = uid, _port = port;
		self.title = HEL(@"Headphone Model", @"헤드폰 모델");
		self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
	}
	return self;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.tableView.backgroundColor = UIColor.systemGroupedBackgroundColor;
	UISearchController *sc = [[UISearchController alloc] initWithSearchResultsController:nil];
	sc.searchResultsUpdater = self;
	sc.obscuresBackgroundDuringPresentation = NO;
	sc.searchBar.placeholder = HEL(@"Search models", @"모델 검색");
	self.navigationItem.searchController = sc;
	self.navigationItem.hidesSearchBarWhenScrolling = NO;
	[self updateSearchResultsForSearchController:sc];
}

- (void)tableView:(UITableView *)tv willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)ip {
	UIBackgroundConfiguration *b = UIBackgroundConfiguration.listGroupedCellConfiguration;
	b.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
	cell.backgroundConfiguration = b;
}

- (void)updateSearchResultsForSearchController:(UISearchController *)sc {
	NSArray *words = [sc.searchBar.text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
	NSMutableArray *shown = [NSMutableArray array];
	for (int i = 0; i < 3; i++) {
		NSString *form = kForms[i];
		[shown addObject:[HEModels() filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSArray *m, id b) {
			if (![m[1] isEqualToString:form]) return NO;
			for (NSString *w in words)
				if (w.length && ![m[0] localizedCaseInsensitiveContainsString:w]) return NO;
			return YES;
		}]]];
	}
	_shown = shown;
	[self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return _shown.count; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return _shown[s].count; }
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s { return _shown[s].count ? HEForm(kForms[s]) : nil; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
	UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"m"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"m"];
	NSArray<NSString *> *m = _shown[ip.section][ip.row];
	UIListContentConfiguration *c = UIListContentConfiguration.subtitleCellConfiguration;
	c.text = m[0];
	c.secondaryText = HEBy(@{ @"by": m[2] });
	c.secondaryTextProperties.color = UIColor.secondaryLabelColor;
	cell.contentConfiguration = c;
	if ([m[3] isEqualToString:_busy]) {
		UIActivityIndicatorView *spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
		[spin startAnimating];
		cell.accessoryView = spin;
	} else {
		cell.accessoryView = nil;
		cell.accessoryType = [m[3] isEqualToString:HEAs(HERoutes()[_uid], NSDictionary.class)[@"path"]] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
	}
	return cell;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
	[tv deselectRowAtIndexPath:ip animated:YES];
	if (_busy) return;
	NSArray<NSString *> *m = _shown[ip.section][ip.row];
	_busy = m[3];
	[tv reloadData];
	__weak HEPicker *ws = self;
	NSString *uid = _uid, *port = _port;
	HEFetch(m[3], ^(NSString *file) {
		HEPicker *s = ws;
		if (s) s->_busy = nil;
		[s.tableView reloadData];
		if (!file) return HEAlert(HEL(@"Couldn't get this curve", @"보정 곡선을 받지 못했어요"), HEL(@"Check the connection and try again.", @"연결을 확인하고 다시 해 보세요."));
		HESetRoute(uid, @{ @"device": port, @"model": m[0], @"form": m[1], @"by": m[2], @"path": m[3], @"file": file });
		HEApply();
		[s.navigationController popViewControllerAnimated:YES];
	});
}
@end

@interface HEImporter : NSObject <UIDocumentPickerDelegate>
@property (copy) NSString *uid, *port;
@end

@implementation HEImporter
- (void)documentPicker:(UIDocumentPickerViewController *)dp didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
	NSURL *u = urls.firstObject;
	NSString *text = [NSString stringWithContentsOfURL:u usedEncoding:NULL error:nil] ?: [NSString stringWithContentsOfURL:u encoding:NSISOLatin1StringEncoding error:nil];
	HEProfile p;
	int n = text ? HEParse(text.UTF8String, &p) : -1;
	HELog(@"import %@: %d filters", u.lastPathComponent, n);
	if (n <= 0)
		return HEAlert(HEL(@"Not a ParametricEQ file", @"ParametricEQ 파일이 아니에요"),
		               HEL(@"Needs \"Preamp:\" and \"Filter N: ON PK Fc … Hz Gain … dB Q …\" lines, as Equalizer APO, AutoEq and squig.link export them.",
		                   @"Equalizer APO, AutoEq, squig.link가 내보내는 \"Preamp:\", \"Filter N: ON PK Fc … Hz Gain … dB Q …\" 형식이어야 해요."));
	NSString *file = [NSString stringWithFormat:@"import-%@.txt", NSUUID.UUID.UUIDString];
	[text writeToURL:[HEDir() URLByAppendingPathComponent:file] atomically:YES encoding:NSUTF8StringEncoding error:nil];
	HESetRoute(self.uid, @{ @"device": self.port, @"model": [u.lastPathComponent.stringByDeletingPathExtension stringByReplacingOccurrencesOfString:@" ParametricEQ" withString:@""], @"file": file });
	HEApply();
}
@end

static void HEImport(void) {
	static HEImporter *imp;
	imp = [HEImporter new];
	imp.uid = gUID, imp.port = gPort;
	UIDocumentPickerViewController *dp = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ UTTypeText ] asCopy:YES];
	dp.delegate = imp;
	[HETop() presentViewController:dp animated:YES completion:nil];
}

#pragma mark - Settings

static NSString *HEStatus(void) {
	NSString *(*user)(void) = dlsym(RTLD_DEFAULT, "TTV1User");
	HEProfile *p = atomic_load(&gActive);
	if (!user || !user()) return HEL(@"Needs Secondary Login (Advanced)", @"보조 로그인(고급)이 필요해요");
	if (!p) return HEL(@"No model for this device", @"이 기기에 고른 모델이 없어요");
	if (CFAbsoluteTimeGetCurrent() - atomic_load(&gNowAt) > 2)
		return HEL(@"This song isn't playing through Perigee's audio (paused or downloaded song)", @"지금 곡은 Perigee 오디오를 안 거쳐요(일시정지, 저장한 곡)");
	return [NSString stringWithFormat:HEL(@"Now: preamp %.1f dB, %d filters", @"지금: 프리앰프 %.1f dB, 필터 %d개"), p->preamp, p->n];
}

@interface HESettings : NSObject
@end
@implementation HESettings
+ (NSArray *)ttSections {
	NSDictionary *e = HEEntry();
	BOOL hp = HEHeadphone();
	NSString *uid = gUID, *port = gPort;
	return @[
		@{ @"items": @[ @{ @"type": @"switch", @"key": kOn, @"default": @YES, @"title": HEL(@"Headphone EQ", @"헤드폰 보정"), @"detail": HEStatus(),
		                   @"set": ^(id v) { atomic_store(&gOn, v ? [v boolValue] : true); } } ] },
		@{ @"header": HEL(@"Connected", @"현재 기기"),
		   @"items": @[
			   @{ @"type": @"page", @"title": hp ? port : HEL(@"No headphones", @"헤드폰 없음"),
			      @"detail": e ? [NSString stringWithFormat:@"%@, %@", e[@"model"], HEBy(e)]
			                   : hp ? HEL(@"Pick a model", @"모델을 골라 주세요") : HEL(@"Connect headphones to pick a model", @"헤드폰을 연결하면 모델을 고를 수 있어요"),
			      @"enabled": ^BOOL { return hp; }, @"page": ^UIViewController *{ return [[HEPicker alloc] initWithUID:uid port:port]; } },
			   @{ @"type": @"action", @"title": HEL(@"Import from File…", @"파일에서 가져오기…"), @"enabled": ^BOOL { return hp; }, @"set": ^{ HEImport(); } },
			   @{ @"type": @"action", @"title": HEL(@"Remove Model", @"모델 해제"), @"destructive": @YES, @"visible": ^BOOL { return e != nil; },
			      @"set": ^{
				      HESetRoute(uid, nil);
				      HEApply();
			      } },
		   ],
		   @"footer": HEL(@"Each headphone remembers its own model and switches on when it connects. Needs Secondary Login (Advanced); applies from the next song. "
		                  @"Curves: AutoEq, MIT License, Copyright (c) 2018-2022 Jaakko Pasanen.",
		                  @"헤드폰마다 고른 모델을 기억해서 연결되면 바로 켜져요. 보조 로그인(고급)이 필요하고 다음 곡부터 적용돼요. "
		                  @"보정 곡선: AutoEq, MIT License, Copyright (c) 2018-2022 Jaakko Pasanen.") },
	];
}
@end

__attribute__((constructor)) static void HEInit(void) {
	if (NSClassFromString(@"TTCore") && ![NSUserDefaults.standardUserDefaults boolForKey:@"tt.TidalHeadphoneEQ.enabled"]) return HELog(@"turned off in TidalCore's settings");
	atomic_store(&gOn, HEOn());
	TTAudioAddFn add = dlsym(RTLD_DEFAULT, "TTAudioAdd");
	if (!add) return HELog(@"needs TidalCore");
	static const TTAudioStage stage = { HEWantsV1, NULL, HEPrepare, HEProcess, HEFree };
	add(&stage);
	dispatch_async(dispatch_get_main_queue(), ^{
		[NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionRouteChangeNotification object:nil queue:NSOperationQueue.mainQueue
		                                            usingBlock:^(NSNotification *n) { HEApply(); }];
		HEApply();
	});
	HELog(@"loaded");
}
