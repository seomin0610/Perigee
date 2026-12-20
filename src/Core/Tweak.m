#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <WebKit/WebKit.h>
#import <AuthenticationServices/AuthenticationServices.h>
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/getsect.h>
#import <dlfcn.h>
#import <OSLog/OSLog.h>
#import <os/log.h>
#import <mach/mach.h>
#import <stdatomic.h>

static void TTLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void TTLog(NSString *fmt, ...) {
	va_list args;
	va_start(args, fmt);
	NSString *line = [[NSString alloc] initWithFormat:fmt arguments:args];
	va_end(args);
	os_log(OS_LOG_DEFAULT, "[TidalCore] %{public}@", line);
}

#ifndef TT_BUILD
#define TT_BUILD @"dev"
#endif
#define TT_DEV [TT_BUILD hasPrefix:@"dev"]
static NSString *const kRepo = @"seomin0610/Perigee";

static id TTAs(id v, Class c) { return [v isKindOfClass:c] ? v : nil; }

static NSObject *gLangLock;
static NSDictionary<NSString *, NSData *> *gLangFiles;
static NSString *gLangAuto, *gLangCode;
static NSDictionary<NSString *, NSString *> *gLang;

static NSString *TTLangPick(NSArray<NSString *> *have) {
	for (NSString *pref in NSLocale.preferredLanguages) {
		NSMutableArray *parts = [[pref componentsSeparatedByString:@"-"] mutableCopy];
		for (; parts.count; [parts removeLastObject]) {
			NSString *code = [parts componentsJoinedByString:@"-"];
			if ([code isEqualToString:@"en"] || [have containsObject:code]) return code;
		}
	}
	return @"en";
}

static NSArray<NSString *> *TTLangSpecs(NSString *s) {
	static NSRegularExpression *re;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ re = [NSRegularExpression regularExpressionWithPattern:@"%(?:(\\d+)\\$)?([-+ #0']*\\d*(?:\\.\\d+)?(?:hh|h|ll|l|q|z|t|j|L)?[@a-zA-Z])" options:0 error:nil]; });
	NSMutableDictionary *byPos = [NSMutableDictionary dictionary];
	NSUInteger i = 0;
	for (NSTextCheckingResult *m in [re matchesInString:s options:0 range:NSMakeRange(0, s.length)]) {
		NSRange p = [m rangeAtIndex:1];
		byPos[@(p.location == NSNotFound ? ++i : (NSUInteger)[s substringWithRange:p].integerValue)] = [s substringWithRange:[m rangeAtIndex:2]];
	}
	return [byPos objectsForKeys:[byPos.allKeys sortedArrayUsingSelector:@selector(compare:)] notFoundMarker:@""];
}

static NSDictionary *TTLangRead(NSData *data) {
	NSDictionary *d = data ? TTAs([NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL], NSDictionary.class) : nil;
	NSMutableDictionary *strings = [NSMutableDictionary dictionary];
	[d enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) {
		if ([k isKindOfClass:NSString.class] && [v isKindOfClass:NSString.class] && [v length] && [TTLangSpecs(k) isEqualToArray:TTLangSpecs(v)]) strings[k] = v;
	}];
	return strings;
}

NSString *TTLang(NSString *en) {
	@synchronized (gLangLock) {
		NSInteger lang = [NSUserDefaults.standardUserDefaults integerForKey:@"rl.lang"];
		NSString *code = lang == 1 ? @"en" : lang == 2 ? @"ko" : gLangAuto;
		if (!code || [code isEqualToString:@"en"]) return en;
		if (![code isEqualToString:gLangCode]) {
			gLangCode = code;
			gLang = TTLangRead(gLangFiles[code]);
		}
		return gLang[en] ?: en;
	}
}
static NSString *TTL(NSString *en) { return TTLang(en); }

static void TTLangLoad(void) {
	gLangLock = [NSObject new];
	Dl_info info;
	unsigned long size = 0;
	uint8_t *p = dladdr((void *)TTLangLoad, &info) ? getsectiondata(info.dli_fbase, "__TEXT", "__lang", &size) : NULL;
	gLangFiles = TTAs(p ? [NSPropertyListSerialization propertyListWithData:[NSData dataWithBytesNoCopy:p length:size freeWhenDone:NO] options:0 format:NULL error:NULL] : nil, NSDictionary.class);
	gLangAuto = TTLangPick(gLangFiles.allKeys);
}

// dylib, name, class with +ttSections, icon, can be turned off, what it does, on by default, prefix of its settings keys
static NSArray<NSArray *> *TTTweaks(void) {
	return @[
		@[ @"PerigeeLyrics", TTL(@"Perigee Lyrics"), @"RLSettings", @"music.note.list", @YES,
		   TTL(@"Synced lyrics, translations and a moving backdrop"), @YES, @"rl." ],
		@[ @"TidalLockLyrics", TTL(@"Lock Screen"), @"LLSettings", @"lock.iphone", @YES,
		   TTL(@"Lyrics and moving covers on the lock screen"), @NO, @"ll." ],
		@[ @"TidalMeanings", TTL(@"Lyrics Meanings"), @"MTSettings", @"quote.bubble", @YES,
		   TTL(@"Genius annotations for lyric lines"), @NO, @"mt." ],
		@[ @"TidalHaptics", TTL(@"Music Haptics"), @"HTSettings", @"iphone.radiowaves.left.and.right", @YES,
		   TTL(@"Taps along with the song"), @NO, @"ht." ],
		@[ @"TidalKoreanSearch", TTL(@"Korean Search"), @"KSSettings", @"magnifyingglass", @YES,
		   TTL(@"Find songs by their Korean names"), @NO, @"ks." ],
		@[ @"TidalLiquidTab", TTL(@"Liquid Glass Tab Bar"), @"LTSettings", @"dock.rectangle", @YES,
		   TTL(@"iOS 26 floating tab bar"), @NO, @"lt." ],
		@[ @"TidalDesign", TTL(@"Design"), @"AHSettings", @"paintbrush", @YES,
		   TTL(@"Restyles TIDAL screens"), @YES, @"ah." ],
		@[ @"TidalPrivacy", TTL(@"Privacy"), @"PVSettings", @"hand.raised", @YES,
		   TTL(@"Blocks TIDAL's trackers"), @YES, @"tt.privacy." ],
		@[ @"TidalOffline", TTL(@"Offline Download"), @"OFSettings", @"arrow.down.circle", @YES,
		   TTL(@"Pick v1 or v2 for each download"), @NO, @"tt.offline." ],
		@[ @"TidalLoudness", TTL(@"Even Volume"), @"LDSettings", @"speaker.wave.2", @YES,
		   TTL(@"Same volume from song to song"), @NO, @"ld." ],
		@[ @"TidalKaraoke", TTL(@"Karaoke"), @"KRSettings", @"music.mic", @YES,
		   TTL(@"Turns the vocals down"), @NO, @"kr." ],
		@[ @"TidalHeadphoneEQ", TTL(@"Headphone EQ"), @"HESettings", @"headphones", @YES,
		   TTL(@"AutoEq curve for your headphone model"), @NO, @"he." ],
		@[ @"TidalQuickSeek", TTL(@"Instant Seek"), @"QSSettings", @"forward.end", @YES,
		   TTL(@"Songs, lyric taps and the seek bar play right away"), @YES, @"qs." ],
		@[ @"TidalCache", TTL(@"Song Cache"), @"CASettings", @"internaldrive", @YES,
		   TTL(@"Songs you've played start right away"), @YES, @"ca." ],
		@[ @"TidalMonochrome", TTL(@"Unavailable Songs"), @"MCSettings", @"lock.open", @YES,
		   TTL(@"Plays songs TIDAL won't stream from Monochrome or YouTube Music"), @YES, @"mc." ],
		@[ @"TidalSideloadFix", TTL(@"Sideload Fix"), @"", @"key", @NO, // login breaks without it
		   TTL(@"Keeps you signed in after sideloading"), @YES, @"" ],
	];
}

static NSString *const kHomePress = @"tt.homePress";
static NSString *const kSeenBuild = @"tt.seenBuild";
static NSString *TTKey(NSString *dylib) { return [NSString stringWithFormat:@"tt.%@.enabled", dylib]; }
static BOOL TTOn(NSArray *t) {
	id v = [NSUserDefaults.standardUserDefaults objectForKey:TTKey(t[0])];
	return v ? [v boolValue] : [t[6] boolValue];
}

static NSDictionary<NSString *, NSString *> *gVersions;
static NSArray<NSString *> *gLoaded;
static NSDictionary<NSString *, NSNumber *> *gLaunchOn;

static NSString *TTVersion(const struct mach_header_64 *h) {
	const struct load_command *lc = (const void *)(h + 1);
	for (uint32_t i = 0; i < h->ncmds; i++, lc = (const void *)((const char *)lc + lc->cmdsize)) {
		if (lc->cmd != LC_ID_DYLIB) continue;
		uint32_t v = ((const struct dylib_command *)lc)->dylib.current_version;
		return [NSString stringWithFormat:@"%u.%u.%u", v >> 16, (v >> 8) & 0xff, v & 0xff];
	}
	return @"?";
}

static void TTScan(void) {
	NSMutableDictionary *found = [NSMutableDictionary dictionary];
	NSMutableSet *names = [NSMutableSet set]; // not valueForKey:@"firstObject": KVC on an array of arrays goes into the inner arrays too
	for (NSArray *t in TTTweaks()) [names addObject:t[0]];
	NSMutableArray *loaded = [NSMutableArray array];
	for (uint32_t i = 0; i < _dyld_image_count(); i++) {
		NSString *name = [@(_dyld_get_image_name(i)).lastPathComponent stringByDeletingPathExtension];
		name = [name componentsSeparatedByString:@"_"].lastObject;
		if (![names containsObject:name]) continue;
		found[name] = TTVersion((const struct mach_header_64 *)_dyld_get_image_header(i));
		[loaded addObject:name];
	}
	gVersions = found;
	gLoaded = loaded;
}

static NSArray<NSArray *> *TTInstalled(void) {
	if (!gVersions) TTScan();
	return [TTTweaks() filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSArray *t, id b) { return gVersions[t[0]] != nil; }]];
}

static UIViewController *TTTop(void) {
	for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
		for (UIWindow *w in ((UIWindowScene *)TTAs(scene, UIWindowScene.class)).windows) {
			if (!w.isKeyWindow) continue;
			UIViewController *vc = w.rootViewController;
			while (vc.presentedViewController) vc = vc.presentedViewController;
			return vc;
		}
	return nil;
}

#pragma mark - Update notice

static void TTAlert(NSString *title, NSString *message, NSArray<UIAlertAction *> *actions) {
	UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
	for (UIAlertAction *a in actions) [ac addAction:a];
	if (!actions.count) [ac addAction:[UIAlertAction actionWithTitle:TTL(@"OK") style:UIAlertActionStyleCancel handler:nil]];
	[TTTop() presentViewController:ac animated:YES completion:nil];
}

static void TTAskRestart(void) {
	TTAlert(TTL(@"Restart TIDAL to apply this change."), nil, @[
		[UIAlertAction actionWithTitle:TTL(@"Later") style:UIAlertActionStyleCancel handler:nil],
		[UIAlertAction actionWithTitle:TTL(@"Restart") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
			[NSUserDefaults.standardUserDefaults synchronize];
			[UIApplication.sharedApplication performSelector:@selector(suspend)];
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ exit(0); });
		}],
	]);
}

typedef NS_ENUM(NSInteger, TTUpdateState) { TTUpdateUnknown, TTUpdateChecking, TTUpdateLatest, TTUpdateFailed, TTUpdateAvailable };
static TTUpdateState gUpdate;
static NSString *gLatest;

static void TTSetUpdate(TTUpdateState state) {
	gUpdate = state;
	[NSNotificationCenter.defaultCenter postNotificationName:@"TTUpdateChanged" object:nil];
}

// Release notes are Markdown: blocks handled per line, inline styles from the parser's presentation intents
static NSAttributedString *TTNotes(NSString *md) {
	NSAttributedStringMarkdownParsingOptions *o = [NSAttributedStringMarkdownParsingOptions new];
	o.interpretedSyntax = NSAttributedStringMarkdownInterpretedSyntaxInlineOnlyPreservingWhitespace;
	UIFont *body = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
	UIFont *mono = [UIFont monospacedSystemFontOfSize:body.pointSize * 0.9 weight:UIFontWeightRegular];
	NSMutableAttributedString *out = [NSMutableAttributedString new];
	BOOL fence = NO;
	for (NSString *raw in [[md stringByReplacingOccurrencesOfString:@"\r" withString:@""] componentsSeparatedByString:@"\n"]) {
		if ([[raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] hasPrefix:@"```"]) {
			fence = !fence;
			continue;
		}
		if (fence) {
			[out appendAttributedString:[[NSAttributedString alloc] initWithString:[raw stringByAppendingString:@"\n"] attributes:@{ NSFontAttributeName: mono, NSForegroundColorAttributeName: UIColor.labelColor }]];
			continue;
		}
		if ([raw rangeOfString:@"^\\s*([-*_]\\s*){3,}$" options:NSRegularExpressionSearch].location != NSNotFound) continue;
		NSString *line = raw;
		UIFont *font = body;
		UIColor *color = UIColor.labelColor;
		NSRange h = [line rangeOfString:@"^#{1,6}\\s+" options:NSRegularExpressionSearch];
		NSRange q = [line rangeOfString:@"^\\s*>\\s?" options:NSRegularExpressionSearch];
		if (h.location != NSNotFound) {
			line = [line substringFromIndex:NSMaxRange(h)];
			font = [UIFont preferredFontForTextStyle:h.length > 3 ? UIFontTextStyleHeadline : UIFontTextStyleTitle3];
			font = [UIFont fontWithDescriptor:[font.fontDescriptor fontDescriptorWithSymbolicTraits:UIFontDescriptorTraitBold] ?: font.fontDescriptor size:0];
		} else if (q.location != NSNotFound) {
			line = [line substringFromIndex:NSMaxRange(q)];
			color = UIColor.secondaryLabelColor;
		}
		line = [line stringByReplacingOccurrencesOfString:@"^(\\s*)[-*+] " withString:@"$1• " options:NSRegularExpressionSearch range:NSMakeRange(0, line.length)];
		line = [line stringByAppendingString:@"\n"];
		NSMutableAttributedString *a = [[[NSAttributedString alloc] initWithMarkdownString:line options:o baseURL:nil error:nil] mutableCopy] ?: [[NSMutableAttributedString alloc] initWithString:line];
		[a addAttributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: color } range:NSMakeRange(0, a.length)];
		[a enumerateAttribute:NSInlinePresentationIntentAttributeName inRange:NSMakeRange(0, a.length) options:0 usingBlock:^(NSNumber *v, NSRange r, BOOL *stop) {
			NSInlinePresentationIntent i = v.unsignedIntegerValue;
			if (i & NSInlinePresentationIntentCode) [a addAttribute:NSFontAttributeName value:mono range:r];
			else if (i & (NSInlinePresentationIntentStronglyEmphasized | NSInlinePresentationIntentEmphasized)) {
				UIFontDescriptorSymbolicTraits t = font.fontDescriptor.symbolicTraits;
				if (i & NSInlinePresentationIntentStronglyEmphasized) t |= UIFontDescriptorTraitBold;
				if (i & NSInlinePresentationIntentEmphasized) t |= UIFontDescriptorTraitItalic;
				[a addAttribute:NSFontAttributeName value:[UIFont fontWithDescriptor:[font.fontDescriptor fontDescriptorWithSymbolicTraits:t] ?: font.fontDescriptor size:0] range:r];
			}
			if (i & NSInlinePresentationIntentStrikethrough) [a addAttribute:NSStrikethroughStyleAttributeName value:@(NSUnderlineStyleSingle) range:r];
		}];
		[out appendAttributedString:a];
	}
	return out;
}

static void TTShowUpdate(NSString *latest, NSArray<NSArray<NSString *> *> *notes) {
	UIViewController *vc = [UIViewController new];
	vc.title = TTL(@"Update Available");
	vc.view.backgroundColor = UIColor.systemBackgroundColor;
	__weak UIViewController *wvc = vc;
	vc.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
		[wvc dismissViewControllerAnimated:YES completion:nil];
	}]];

	NSString *current = TT_DEV ? TT_BUILD : [@"v" stringByAppendingString:TT_BUILD];
	UIFont *title = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2];
	NSDictionary *head = @{
		NSFontAttributeName: [UIFont fontWithDescriptor:[title.fontDescriptor fontDescriptorWithSymbolicTraits:UIFontDescriptorTraitBold] size:0],
		NSForegroundColorAttributeName: UIColor.labelColor };
	NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:[NSString stringWithFormat:@"%@ → v%@\n\n", current, latest] attributes:head];
	[notes enumerateObjectsUsingBlock:^(NSArray<NSString *> *n, NSUInteger i, BOOL *stop) {
		if (notes.count > 1) [text appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"%@v%@\n", i ? @"\n" : @"", n[0]] attributes:head]];
		[text appendAttributedString:TTNotes(n[1])];
	}];
	UITextView *tv = [UITextView new];
	tv.attributedText = text;
	tv.editable = NO;
	tv.dataDetectorTypes = UIDataDetectorTypeLink;
	tv.backgroundColor = UIColor.clearColor;
	tv.textContainerInset = UIEdgeInsetsMake(8, 0, 16, 0);
	tv.textContainer.lineFragmentPadding = 0;

	UIButtonConfiguration *gc = UIButtonConfiguration.filledButtonConfiguration;
	if (@available(iOS 26.0, *)) gc = UIButtonConfiguration.prominentGlassButtonConfiguration;
	gc.title = TTL(@"Get It on GitHub");
	gc.buttonSize = UIButtonConfigurationSizeLarge;
	gc.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
	UIButton *get = [UIButton buttonWithConfiguration:gc primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
		[UIApplication.sharedApplication openURL:[NSURL URLWithString:[NSString stringWithFormat:@"https://github.com/%@/releases/latest", kRepo]] options:@{} completionHandler:nil];
		[wvc dismissViewControllerAnimated:YES completion:nil];
	}]];
	UIButtonConfiguration *sc = UIButtonConfiguration.plainButtonConfiguration;
	sc.title = TTL(@"Skip This Version");
	sc.buttonSize = UIButtonConfigurationSizeLarge;
	UIButton *skip = [UIButton buttonWithConfiguration:sc primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
		[NSUserDefaults.standardUserDefaults setObject:latest forKey:@"tt.skip"];
		[wvc dismissViewControllerAnimated:YES completion:nil];
	}]];

	UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[ tv, get, skip ]];
	stack.axis = UILayoutConstraintAxisVertical;
	stack.spacing = 4;
	[stack setCustomSpacing:12 afterView:tv];
	stack.translatesAutoresizingMaskIntoConstraints = NO;
	[vc.view addSubview:stack];
	UILayoutGuide *g = vc.view.layoutMarginsGuide;
	[NSLayoutConstraint activateConstraints:@[
		[stack.leadingAnchor constraintEqualToAnchor:g.leadingAnchor],
		[stack.trailingAnchor constraintEqualToAnchor:g.trailingAnchor],
		[stack.topAnchor constraintEqualToAnchor:vc.view.safeAreaLayoutGuide.topAnchor],
		[stack.bottomAnchor constraintEqualToAnchor:g.bottomAnchor],
	]];

	UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
	nav.sheetPresentationController.detents = @[ UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent ];
	nav.sheetPresentationController.prefersGrabberVisible = YES;
	[TTTop() presentViewController:nav animated:YES completion:nil];
}

static void TTCheckUpdate(BOOL manual) {
	if (!manual && TT_DEV) return;
	if (gUpdate == TTUpdateChecking) return;
	TTSetUpdate(TTUpdateChecking);
	NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://api.github.com/repos/%@/releases", kRepo]];
	NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
	[req setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
	[[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
		NSArray *list = data ? TTAs([NSJSONSerialization JSONObjectWithData:data options:0 error:nil], NSArray.class) : nil;
		NSString *latest = nil;
		NSMutableArray<NSArray<NSString *> *> *notes = [NSMutableArray new];
		for (id o in list) {
			NSDictionary *r = TTAs(o, NSDictionary.class);
			if ([TTAs(r[@"draft"], NSNumber.class) boolValue] || [TTAs(r[@"prerelease"], NSNumber.class) boolValue]) continue;
			NSString *tag = TTAs(r[@"tag_name"], NSString.class);
			NSString *v = [tag hasPrefix:@"v"] ? [tag substringFromIndex:1] : tag;
			if (!v.length) continue;
			if (!latest) latest = v;
			else if (TT_DEV) break;
			if (!TT_DEV && [v compare:TT_BUILD options:NSNumericSearch] != NSOrderedDescending) continue;
			[notes addObject:@[ v, TTAs(r[@"body"], NSString.class) ?: @"" ]];
		}
		dispatch_async(dispatch_get_main_queue(), ^{
			if (!latest.length) {
				TTLog(@"update check failed: %@", err ?: @(((NSHTTPURLResponse *)resp).statusCode));
				TTSetUpdate(TTUpdateFailed);
				return;
			}
			BOOL newer = notes.count > 0;
			gLatest = latest;
			TTSetUpdate(newer ? TTUpdateAvailable : TTUpdateLatest);
			if (newer && (manual || ![[NSUserDefaults.standardUserDefaults stringForKey:@"tt.skip"] isEqualToString:latest])) TTShowUpdate(latest, notes);
		});
	}] resume];
}

static void TTShowChanges(void) {
	BOOL dev = TT_DEV;
	NSString *path = dev ? @"latest" : [@"tags/v" stringByAppendingString:TT_BUILD];
	NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"https://api.github.com/repos/%@/releases/%@", kRepo, path]]];
	[req setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
	[[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
		NSDictionary *j = data ? TTAs([NSJSONSerialization JSONObjectWithData:data options:0 error:nil], NSDictionary.class) : nil;
		NSString *notes = TTAs(j[@"body"], NSString.class);
		NSString *tag = TTAs(j[@"tag_name"], NSString.class) ?: TT_BUILD;
		dispatch_async(dispatch_get_main_queue(), ^{
			if (!notes.length) return TTAlert(TTL(@"Couldn't load what's new"), TTL(@"Check your connection and try again."), nil);
			UIViewController *vc = [UIViewController new];
			vc.title = TTL(@"What's New");
			vc.view.backgroundColor = UIColor.systemBackgroundColor;
			__weak UIViewController *wvc = vc;
			vc.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
				[wvc dismissViewControllerAnimated:YES completion:nil];
			}]];
			UIFont *title = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2];
			NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:[NSString stringWithFormat:@"%@\n\n", tag] attributes:@{
				NSFontAttributeName: [UIFont fontWithDescriptor:[title.fontDescriptor fontDescriptorWithSymbolicTraits:UIFontDescriptorTraitBold] size:0],
				NSForegroundColorAttributeName: UIColor.labelColor }];
			[text appendAttributedString:TTNotes(notes)];
			UITextView *tv = [UITextView new];
			tv.attributedText = text;
			tv.editable = NO;
			tv.dataDetectorTypes = UIDataDetectorTypeLink;
			tv.textContainerInset = UIEdgeInsetsMake(8, 16, 16, 16);
			tv.frame = vc.view.bounds;
			tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
			[vc.view addSubview:tv];
			UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
			nav.sheetPresentationController.detents = @[ UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent ];
			nav.sheetPresentationController.prefersGrabberVisible = YES;
			[TTTop() presentViewController:nav animated:YES completion:nil];
		});
	}] resume];
}

#pragma mark - v1 login

static NSString *const kV1Scope = @"r_usr w_usr w_sub";
static NSString *const kV1Redirect = @"https://tidal.com/android/login/auth";
static NSString *const kV1AppRedirect = @"tidal://login/auth";

static NSString *TTV1Client(BOOL secret) {
	NSString *a = secret ? @"ZUdWMVVHMVpOMjVpY0ZvNVNVbGlURUZqVVQ=" : @"TmtKRVUxSmtjRXM=";
	NSString *b = secret ? @"a3pjMmhyWVRGV1RtaGxWVUZ4VGpaSlkzTjZhbFJIT0QwPQ==" : @"NWFIRkZRbFJuVlE9PQ==";
	NSMutableData *m = [[NSData alloc] initWithBase64EncodedString:a options:0].mutableCopy;
	[m appendData:[[NSData alloc] initWithBase64EncodedString:b options:0]];
	return [[NSString alloc] initWithData:[[NSData alloc] initWithBase64EncodedData:m options:0] encoding:NSUTF8StringEncoding];
}

static NSString *TTBase64URL(NSData *d) {
	NSString *s = [d base64EncodedStringWithOptions:0];
	s = [[s stringByReplacingOccurrencesOfString:@"+" withString:@"-"] stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
	return [s stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"="]];
}

static void TTV1Auth(NSString *path, NSDictionary<NSString *, NSString *> *form, void (^done)(NSDictionary *json, NSInteger status)) {
	static NSURLSession *session;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
		c.timeoutIntervalForRequest = 10;
		session = [NSURLSession sessionWithConfiguration:c];
	});
	NSCharacterSet *ok = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
	NSMutableArray *pairs = [NSMutableArray array];
	[form enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSString *v, BOOL *stop) {
		[pairs addObject:[NSString stringWithFormat:@"%@=%@", k, [v stringByAddingPercentEncodingWithAllowedCharacters:ok]]];
	}];
	NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[@"https://auth.tidal.com/v1/oauth2/" stringByAppendingString:path]]];
	r.HTTPMethod = @"POST";
	[r setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
	r.HTTPBody = [[pairs componentsJoinedByString:@"&"] dataUsingEncoding:NSUTF8StringEncoding];
	[[session dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
		done(TTAs(d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil, NSDictionary.class), TTAs(resp, NSHTTPURLResponse.class) ? ((NSHTTPURLResponse *)resp).statusCode : 0);
	}] resume];
}

static NSDictionary *TTV1KeychainItem(void) {
	return @{ (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword, (__bridge id)kSecAttrService: @"tt.offline", (__bridge id)kSecAttrAccount: @"v1" };
}

static NSDictionary *TTV1Tokens(void) {
	NSMutableDictionary *q = [TTV1KeychainItem() mutableCopy];
	q[(__bridge id)kSecReturnData] = @YES;
	CFTypeRef data = NULL;
	if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &data) != errSecSuccess) return nil;
	NSDictionary *t = TTAs([NSJSONSerialization JSONObjectWithData:CFBridgingRelease(data) options:0 error:nil], NSDictionary.class);
	return [t[@"pkce"] boolValue] ? t : nil;
}

static void TTV1Save(NSDictionary *tokens) {
	SecItemDelete((__bridge CFDictionaryRef)TTV1KeychainItem());
	if (!tokens) return (void)dispatch_async(dispatch_get_main_queue(), ^{ [NSNotificationCenter.defaultCenter postNotificationName:@"TTV1Changed" object:nil]; });
	NSMutableDictionary *q = [TTV1KeychainItem() mutableCopy];
	q[(__bridge id)kSecValueData] = [NSJSONSerialization dataWithJSONObject:tokens options:0 error:nil];
	q[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlock;
	OSStatus status = SecItemAdd((__bridge CFDictionaryRef)q, NULL);
	if (status) TTLog(@"v1 keychain save failed: %d", (int)status);
	dispatch_async(dispatch_get_main_queue(), ^{ [NSNotificationCenter.defaultCenter postNotificationName:@"TTV1Changed" object:nil]; });
}

static NSDictionary *TTV1Record(NSDictionary *j, NSString *refresh) {
	return @{ @"access": j[@"access_token"],
	          @"refresh": TTAs(j[@"refresh_token"], NSString.class) ?: refresh ?: @"",
	          @"expires": @(NSDate.date.timeIntervalSince1970 + [j[@"expires_in"] doubleValue]),
	          @"user": [NSString stringWithFormat:@"%@", j[@"user_id"] ?: @""],
	          @"pkce": @YES };
}

// Exported for TidalOffline and TidalHaptics (dlsym)
NSString *TTV1User(void) { return TTV1Tokens()[@"user"]; }

void TTV1Token(void (^done)(NSString *token)) {
	NSDictionary *t = TTV1Tokens();
	if (!t) return done(nil);
	if ([t[@"expires"] doubleValue] > NSDate.date.timeIntervalSince1970 + 60) return done(t[@"access"]);
	TTV1Auth(@"token", @{ @"grant_type": @"refresh_token", @"refresh_token": TTAs(t[@"refresh"], NSString.class) ?: @"", @"client_id": TTV1Client(NO), @"client_secret": TTV1Client(YES), @"scope": kV1Scope },
	         ^(NSDictionary *j, NSInteger status) {
		         if (!TTAs(j[@"access_token"], NSString.class)) {
			         TTLog(@"v1 login refresh failed (%ld %@)", (long)status, j[@"error"] ?: @"");
			         return done(nil);
		         }
		         TTV1Save(TTV1Record(j, t[@"refresh"]));
		         done(j[@"access_token"]);
	         });
}

static void TTV1Done(UIViewController *vc, NSString *title, NSString *message) {
	dispatch_async(dispatch_get_main_queue(), ^{
		void (^show)(void) = ^{ TTAlert(title, message, nil); };
		if (vc.presentingViewController) [vc dismissViewControllerAnimated:YES completion:show];
		else show();
	});
}

@interface TTV1LoginPage : UIViewController <WKNavigationDelegate, ASWebAuthenticationPresentationContextProviding>
@end

@implementation TTV1LoginPage {
	NSString *_verifier, *_key;
	ASWebAuthenticationSession *_session;
	BOOL _done;
}

- (NSURL *)authorizeURL:(NSString *)redirect mode:(NSString *)mode {
	uint8_t hash[CC_SHA256_DIGEST_LENGTH];
	NSData *v = [_verifier dataUsingEncoding:NSUTF8StringEncoding];
	CC_SHA256(v.bytes, (CC_LONG)v.length, hash);
	NSURLComponents *c = [NSURLComponents componentsWithString:@"https://login.tidal.com/authorize"];
	c.queryItems = @[
		[NSURLQueryItem queryItemWithName:@"response_type" value:@"code"],
		[NSURLQueryItem queryItemWithName:@"redirect_uri" value:redirect],
		[NSURLQueryItem queryItemWithName:@"client_id" value:TTV1Client(NO)],
		[NSURLQueryItem queryItemWithName:@"lang" value:@"EN"],
		[NSURLQueryItem queryItemWithName:@"appMode" value:mode],
		[NSURLQueryItem queryItemWithName:@"client_unique_key" value:_key],
		[NSURLQueryItem queryItemWithName:@"code_challenge" value:TTBase64URL([NSData dataWithBytes:hash length:sizeof hash])],
		[NSURLQueryItem queryItemWithName:@"code_challenge_method" value:@"S256"],
		[NSURLQueryItem queryItemWithName:@"restrict_signup" value:@"true"],
	];
	return c.URL;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = TTL(@"TIDAL Login");
	self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(close)];
	self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:TTL(@"Passkey") style:UIBarButtonItemStylePlain target:self action:@selector(passkey)];
	uint8_t raw[32];
	arc4random_buf(raw, sizeof raw);
	_verifier = TTBase64URL([NSData dataWithBytes:raw length:sizeof raw]);
	_key = [NSString stringWithFormat:@"%08x%08x", arc4random(), arc4random()];
	WKWebView *web = [[WKWebView alloc] initWithFrame:self.view.bounds configuration:[WKWebViewConfiguration new]];
	web.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
	web.navigationDelegate = self;
	[self.view addSubview:web];
	[web loadRequest:[NSURLRequest requestWithURL:[self authorizeURL:kV1Redirect mode:@"android"]]];
}

- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)passkey {
	__weak TTV1LoginPage *weak = self;
	_session = [[ASWebAuthenticationSession alloc] initWithURL:[self authorizeURL:kV1AppRedirect mode:@"ios"] callbackURLScheme:@"tidal"
	                                         completionHandler:^(NSURL *u, NSError *e) {
		                                         dispatch_async(dispatch_get_main_queue(), ^{
			                                         if (u) return [weak finish:u redirect:kV1AppRedirect];
			                                         TTLog(@"v1 passkey session ended: %@", e);
		                                         });
	                                         }];
	_session.presentationContextProvider = self;
	if (![_session start]) TTLog(@"v1 passkey session did not start");
}

- (ASPresentationAnchor)presentationAnchorForWebAuthenticationSession:(ASWebAuthenticationSession *)session { return self.view.window; }

- (void)webView:(WKWebView *)web decidePolicyForNavigationAction:(WKNavigationAction *)action decisionHandler:(void (^)(WKNavigationActionPolicy))decide {
	NSURL *u = action.request.URL;
	if (![u.absoluteString hasPrefix:kV1Redirect]) return decide(WKNavigationActionPolicyAllow);
	decide(WKNavigationActionPolicyCancel);
	[self finish:u redirect:kV1Redirect];
}

- (void)finish:(NSURL *)u redirect:(NSString *)redirect {
	if (_done) return;
	_done = YES;
	NSString *code, *error;
	for (NSURLQueryItem *q in [NSURLComponents componentsWithURL:u resolvingAgainstBaseURL:NO].queryItems) {
		if ([q.name isEqualToString:@"code"]) code = q.value;
		if ([q.name isEqualToString:@"error_description"] || (!error && [q.name isEqualToString:@"error"])) error = q.value;
	}
	UIViewController *nav = self.navigationController;
	if (!code) {
		TTLog(@"v1 login: no code from %@ (%@)", redirect, error ?: @"");
		return TTV1Done(nav, TTL(@"Login failed"), error);
	}
	TTV1Auth(@"token",
	         @{ @"code": code, @"client_id": TTV1Client(NO), @"grant_type": @"authorization_code", @"redirect_uri": redirect, @"scope": kV1Scope, @"code_verifier": _verifier,
	            @"client_unique_key": _key },
	         ^(NSDictionary *j, NSInteger status) {
		         if (!TTAs(j[@"access_token"], NSString.class)) {
			         TTLog(@"v1 login failed (%ld %@)", (long)status, j[@"error"] ?: @"");
			         return TTV1Done(nav, TTL(@"Login failed"), j[@"error_description"] ?: j[@"error"]);
		         }
		         TTV1Save(TTV1Record(j, nil));
		         TTLog(@"v1 login ok (%@)", redirect);
		         TTV1Done(nav, TTL(@"Logged in"),
		                  TTL(@"Offline Download (v1) and Music Haptics (song analysis) now use this login."));
	         });
}
@end

void TTV1Login(void) {
	UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[TTV1LoginPage new]];
	[TTTop() presentViewController:nav animated:YES completion:nil];
}

#pragma mark - Settings

typedef BOOL (^TTCheck)(void);
typedef NSString *(^TTText)(void);

static id TTValue(NSDictionary *item) {
	return [NSUserDefaults.standardUserDefaults objectForKey:item[@"key"]] ?: item[@"default"];
}

static void TTWrite(NSDictionary *item, id value) {
	NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
	if (!value || value == NSNull.null) [d removeObjectForKey:item[@"key"]];
	else [d setObject:value forKey:item[@"key"]];
	void (^set)(id) = item[@"set"];
	if (set) set(value == NSNull.null ? nil : value);
}

static NSString *TTString(id textOrBlock) {
	return [textOrBlock isKindOfClass:NSString.class] ? textOrBlock : textOrBlock ? ((TTText)textOrBlock)() : nil;
}

// TIDAL's own slider thumb comes in through UIAppearance, drop it for the system iOS 26 one
@interface TTSlider : UISlider
@end
@implementation TTSlider
- (void)didMoveToWindow {
	[super didMoveToWindow];
	[self setThumbImage:nil forState:UIControlStateNormal];
	[self setThumbImage:nil forState:UIControlStateHighlighted];
	self.thumbTintColor = nil;
}
@end

@interface TTSliderCell : UITableViewCell
@property (nonatomic, readonly) UILabel *title, *value;
@property (nonatomic, readonly) UISlider *slider;
@end
@implementation TTSliderCell
- (instancetype)initWithIndent:(CGFloat)indent {
	if ((self = [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil])) {
		_title = [UILabel new];
		_value = [UILabel new];
		for (UILabel *l in @[ _title, _value ]) {
			l.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
			l.adjustsFontForContentSizeCategory = YES;
		}
		_value.textColor = UIColor.secondaryLabelColor;
		[_value setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
		_slider = [TTSlider new];
		UILayoutGuide *g = self.contentView.layoutMarginsGuide;
		for (UIView *v in @[ _title, _value, _slider ]) {
			v.translatesAutoresizingMaskIntoConstraints = NO;
			[self.contentView addSubview:v];
		}
		[NSLayoutConstraint activateConstraints:@[
			[_title.topAnchor constraintEqualToAnchor:g.topAnchor],
			[_title.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:indent],
			[_value.firstBaselineAnchor constraintEqualToAnchor:_title.firstBaselineAnchor],
			[_value.leadingAnchor constraintGreaterThanOrEqualToAnchor:_title.trailingAnchor constant:8],
			[_value.trailingAnchor constraintEqualToAnchor:g.trailingAnchor],
			[_slider.topAnchor constraintEqualToAnchor:_title.bottomAnchor constant:8],
			[_slider.leadingAnchor constraintEqualToAnchor:_title.leadingAnchor],
			[_slider.trailingAnchor constraintEqualToAnchor:g.trailingAnchor],
			[_slider.bottomAnchor constraintEqualToAnchor:g.bottomAnchor],
		]];
	}
	return self;
}
@end

// Colours pinned: in an iOS 26 sheet grouped-table cells sometimes come up the same colour as the sheet
@interface TTGroupedTable : UITableViewController
- (void)refreshInPlace;
@end
@implementation TTGroupedTable
- (void)viewDidLoad {
	[super viewDidLoad];
	self.tableView.backgroundColor = UIColor.systemGroupedBackgroundColor;
}
- (void)tableView:(UITableView *)tv willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)ip {
	UIBackgroundConfiguration *b = UIBackgroundConfiguration.listGroupedCellConfiguration;
	b.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
	cell.backgroundConfiguration = b;
}
- (UIView *)headerFooter:(UITableView *)tv text:(NSString *)text footer:(BOOL)footer {
	if (!text) return nil;
	NSString *rid = footer ? @"f" : @"h";
	UITableViewHeaderFooterView *v = [tv dequeueReusableHeaderFooterViewWithIdentifier:rid] ?: [[UITableViewHeaderFooterView alloc] initWithReuseIdentifier:rid];
	UIListContentConfiguration *c = footer ? UIListContentConfiguration.groupedFooterConfiguration : UIListContentConfiguration.groupedHeaderConfiguration;
	c.text = text;
	c.textProperties.color = UIColor.secondaryLabelColor;
	v.contentConfiguration = c;
	return v;
}
- (UIView *)tableView:(UITableView *)tv viewForHeaderInSection:(NSInteger)s {
	return [self headerFooter:tv text:[self respondsToSelector:@selector(tableView:titleForHeaderInSection:)] ? [(id<UITableViewDataSource>)self tableView:tv titleForHeaderInSection:s] : nil footer:NO];
}
- (UIView *)tableView:(UITableView *)tv viewForFooterInSection:(NSInteger)s {
	return [self headerFooter:tv text:[self respondsToSelector:@selector(tableView:titleForFooterInSection:)] ? [(id<UITableViewDataSource>)self tableView:tv titleForFooterInSection:s] : nil footer:YES];
}
// reloadData swaps every cell and cuts running switch/menu/highlight animations, so update the visible ones in place
- (void)refreshInPlace {
	UITableView *tv = self.tableView;
	for (NSIndexPath *ip in tv.indexPathsForVisibleRows) {
		UITableViewCell *cell = [tv cellForRowAtIndexPath:ip];
		UIView *live = [cell isKindOfClass:TTSliderCell.class] ? ((TTSliderCell *)cell).slider : cell.accessoryView;
		if ([live isKindOfClass:UIControl.class] && ((UIControl *)live).tracking) continue;
		UITableViewCell *fresh = [self tableView:tv cellForRowAtIndexPath:ip];
		if ([cell isKindOfClass:TTSliderCell.class] && [fresh isKindOfClass:TTSliderCell.class]) {
			TTSliderCell *a = (TTSliderCell *)cell, *b = (TTSliderCell *)fresh;
			a.title.text = b.title.text;
			a.title.textColor = b.title.textColor;
			a.value.text = b.value.text;
			a.slider.value = b.slider.value;
			a.slider.enabled = b.slider.enabled;
			a.slider.accessibilityValue = b.slider.accessibilityValue;
			continue;
		}
		cell.contentConfiguration = fresh.contentConfiguration;
		cell.accessoryType = fresh.accessoryType;
		cell.selectionStyle = fresh.selectionStyle;
		UIView *a = cell.accessoryView, *b = fresh.accessoryView;
		if ([a isKindOfClass:UISwitch.class] && [b isKindOfClass:UISwitch.class]) {
			UISwitch *sa = (UISwitch *)a, *sb = (UISwitch *)b;
			if (sa.on != sb.on) [sa setOn:sb.on animated:YES];
			sa.enabled = sb.enabled;
		} else if ([a isKindOfClass:UIButton.class] && [b isKindOfClass:UIButton.class]) {
			UIButton *ba = (UIButton *)a;
			ba.menu = ((UIButton *)b).menu;
			ba.enabled = ((UIButton *)b).enabled;
			ba.frame = (CGRect){ ba.frame.origin, ba.intrinsicContentSize };
			[cell setNeedsLayout];
		} else if ([a isKindOfClass:UIStepper.class] && [b isKindOfClass:UIStepper.class]) {
			((UIStepper *)a).value = ((UIStepper *)b).value;
			((UIStepper *)a).enabled = ((UIStepper *)b).enabled;
			a.accessibilityValue = b.accessibilityValue;
		} else if (a.class != b.class) cell.accessoryView = b;
	}
	if ([self respondsToSelector:@selector(tableView:titleForFooterInSection:)])
		for (NSInteger s = 0; s < tv.numberOfSections; s++) {
			UITableViewHeaderFooterView *f = [tv footerViewForSection:s];
			NSString *text = [(id<UITableViewDataSource>)self tableView:tv titleForFooterInSection:s];
			if (!f || !text) continue;
			UIListContentConfiguration *c = [(UIListContentConfiguration *)f.contentConfiguration copy];
			c.text = text;
			f.contentConfiguration = c;
		}
	[tv performBatchUpdates:nil completion:nil];
}
@end

@interface TTTweakPage : TTGroupedTable
- (instancetype)initWithTweak:(NSArray *)tweak;
@end

@implementation TTTweakPage {
	NSArray *_tweak;
	NSArray<NSDictionary *> *_sections;
}

- (instancetype)initWithTweak:(NSArray *)tweak {
	if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
		_tweak = tweak;
		self.title = tweak[1];
		self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
	}
	return self;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	[self rebuild];
	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(rebuild) name:@"TTV1Changed" object:nil];
	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(rebuild) name:@"TTSettingsChanged" object:nil];
}

- (void)rebuild {
	NSString *dylib = _tweak[0];
	BOOL ran = gLaunchOn[dylib].boolValue;
	NSMutableArray *sections = [NSMutableArray array];
	NSString *about = dylib;
	if ([_tweak[4] boolValue]) {
		NSString *footer = TTL(@"Takes effect the next time TIDAL starts.");
		if (!ran) footer = [footer stringByAppendingString:TTL(@" Its settings show up once it's running.")];
		[sections addObject:@{ @"items": @[ @{ @"type": @"switch", @"key": TTKey(dylib), @"default": _tweak[6], @"restart": @(ran), @"title": TTL(@"Enabled") } ],
		                       @"footer": [NSString stringWithFormat:@"%@\n%@", footer, about] }];
	} else {
		[sections addObject:@{ @"items": @[], @"footer": [NSString stringWithFormat:@"%@\n%@", TTL(@"Always on: TIDAL needs it."), about] }];
	}
	Class cls = NSClassFromString(_tweak[2]);
	if (ran && [cls respondsToSelector:@selector(ttSections)])
		for (NSDictionary *s in [cls performSelector:@selector(ttSections)]) {
			NSArray *items = [s[@"items"] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *i, id b) {
				TTCheck visible = i[@"visible"];
				return !visible || visible();
			}]];
			NSMutableDictionary *m = [s mutableCopy];
			m[@"items"] = items;
			[sections addObject:m];
		}
	NSArray<NSDictionary *> *old = _sections;
	_sections = sections;
	UITableView *tv = self.tableView;
	if (old.count != sections.count) {
		[tv reloadData];
		return;
	}
	NSArray *(^ids)(NSDictionary *) = ^NSArray *(NSDictionary *s) {
		NSMutableArray *a = [NSMutableArray array];
		for (NSDictionary *i in s[@"items"]) [a addObject:i[@"key"] ?: i[@"title"] ?: NSNull.null];
		return a;
	};
	[tv performBatchUpdates:^{
		for (NSUInteger s = 0; s < sections.count; s++) {
			NSOrderedCollectionDifference *d = [ids(sections[s]) differenceFromArray:ids(old[s])];
			for (NSOrderedCollectionChange *c in d.removals)
				[tv deleteRowsAtIndexPaths:@[ [NSIndexPath indexPathForRow:c.index inSection:s] ] withRowAnimation:UITableViewRowAnimationFade];
			for (NSOrderedCollectionChange *c in d.insertions)
				[tv insertRowsAtIndexPaths:@[ [NSIndexPath indexPathForRow:c.index inSection:s] ] withRowAnimation:UITableViewRowAnimationFade];
		}
	} completion:nil];
	[self refreshInPlace];
}

- (void)refreshSoon {
	[self rebuild];
	__weak TTTweakPage *ws = self;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [ws rebuild]; });
}

- (NSDictionary *)itemAt:(NSIndexPath *)ip { return _sections[ip.section][@"items"][ip.row]; }

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return _sections.count; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return [_sections[s][@"items"] count]; }
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s { return TTString(_sections[s][@"header"]); }
- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s { return TTString(_sections[s][@"footer"]); }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
	NSDictionary *item = [self itemAt:ip];
	NSString *type = item[@"type"];
	TTCheck enabled = item[@"enabled"];
	BOOL on = !enabled || enabled();
	UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
	UIListContentConfiguration *c = item[@"detail"] ? UIListContentConfiguration.subtitleCellConfiguration : UIListContentConfiguration.valueCellConfiguration;
	c.text = item[@"title"];
	if (item[@"image"]) {
		c.image = item[@"image"];
		c.imageProperties.maximumSize = c.imageProperties.reservedLayoutSize = CGSizeMake(40, 40);
		c.imageProperties.cornerRadius = 6;
	}
	if (item[@"detail"]) {
		c.secondaryText = item[@"detail"];
		c.secondaryTextProperties.color = UIColor.secondaryLabelColor;
	}
	if ([item[@"indent"] boolValue]) {
		NSDirectionalEdgeInsets m = c.directionalLayoutMargins;
		m.leading += 24;
		c.directionalLayoutMargins = m;
	}
	if (!on) c.textProperties.color = UIColor.secondaryLabelColor;
	cell.selectionStyle = UITableViewCellSelectionStyleNone;

	if ([type isEqualToString:@"switch"]) {
		UISwitch *sw = [UISwitch new];
		sw.on = [TTValue(item) boolValue];
		sw.enabled = on;
		__weak TTTweakPage *ws = self;
		[sw addAction:[UIAction actionWithHandler:^(UIAction *a) {
			UISwitch *s = (UISwitch *)a.sender;
			NSArray *confirm = item[@"confirm"];
			if (!confirm || !s.on) {
				TTWrite(item, @(s.on));
				if (item[@"restart"] && s.on != [item[@"restart"] boolValue]) TTAskRestart();
				[ws refreshSoon];
				return;
			}
			UIAlertController *ac = [UIAlertController alertControllerWithTitle:confirm[0] message:confirm[1] preferredStyle:UIAlertControllerStyleAlert];
			[ac addAction:[UIAlertAction actionWithTitle:TTL(@"Cancel") style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) {
				[s setOn:NO animated:YES];
			}]];
			[ac addAction:[UIAlertAction actionWithTitle:confirm[2] style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
				TTWrite(item, @YES);
				[ws refreshSoon];
			}]];
			[ws presentViewController:ac animated:YES completion:nil];
		}] forControlEvents:UIControlEventValueChanged];
		cell.accessoryView = sw;
	} else if ([type isEqualToString:@"choice"]) {
		id current = TTValue(item) ?: NSNull.null;
		NSMutableArray *actions = [NSMutableArray array];
		__weak TTTweakPage *ws = self;
		for (NSArray *o in item[@"options"]) {
			UIAction *a = [UIAction actionWithTitle:o[1] image:nil identifier:nil handler:^(UIAction *a) {
				TTWrite(item, o[0]);
				[ws refreshSoon];
			}];
			a.state = [o[0] isEqual:current] ? UIMenuElementStateOn : UIMenuElementStateOff;
			if (o.count > 2) a.subtitle = o[2];
			[actions addObject:a];
		}
		UIButtonConfiguration *bc = UIButtonConfiguration.plainButtonConfiguration;
		bc.indicator = UIButtonConfigurationIndicatorPopup;
		bc.contentInsets = NSDirectionalEdgeInsetsMake(6, 6, 6, 0);
		UIButton *b = [UIButton buttonWithConfiguration:bc primaryAction:nil];
		b.menu = [UIMenu menuWithChildren:actions];
		NSArray *remove = item[@"remove"];
		if (remove) {
			UIAction *r = [UIAction actionWithTitle:remove[0] image:[UIImage systemImageNamed:@"trash"] identifier:nil handler:^(UIAction *a) {
				((void (^)(void))remove[1])();
				[ws refreshSoon];
			}];
			r.attributes = UIMenuElementAttributesDestructive;
			b.menu = [UIMenu menuWithChildren:@[ [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:actions], r ]];
		}
		b.showsMenuAsPrimaryAction = YES;
		b.changesSelectionAsPrimaryAction = YES;
		b.enabled = on;
		b.tintColor = UIColor.secondaryLabelColor;
		[b sizeToFit];
		cell.accessoryView = b;
	} else if ([type isEqualToString:@"slider"]) {
		NSString *(^fmt)(double) = item[@"format"];
		double step = [item[@"step"] doubleValue], v = [TTValue(item) doubleValue], min = [item[@"min"] doubleValue], max = [item[@"max"] doubleValue];
		TTSliderCell *sc = [[TTSliderCell alloc] initWithIndent:[item[@"indent"] boolValue] ? 24 : 0];
		sc.selectionStyle = UITableViewCellSelectionStyleNone;
		UISlider *sl = sc.slider;
		sl.minimumValue = min;
		sl.maximumValue = max;
		sl.value = v;
		sl.enabled = on;
		sl.accessibilityLabel = item[@"title"];
		NSArray *icons = item[@"icons"];
		if (icons) {
			sl.minimumValueImage = [[UIImage systemImageNamed:icons[0]] imageWithTintColor:UIColor.secondaryLabelColor renderingMode:UIImageRenderingModeAlwaysOriginal];
			sl.maximumValueImage = [[UIImage systemImageNamed:icons[1]] imageWithTintColor:UIColor.secondaryLabelColor renderingMode:UIImageRenderingModeAlwaysOriginal];
		}
		if (@available(iOS 26, *))
			if (item[@"neutral"]) {
				UISliderTrackConfiguration *t = [UISliderTrackConfiguration configurationWithTicks:@[]];
				t.allowsTickValuesOnly = NO;
				t.neutralValue = ([item[@"neutral"] doubleValue] - min) / (max - min);
				sl.trackConfiguration = t;
			}
		sc.title.text = item[@"title"];
		sc.title.textColor = on ? UIColor.labelColor : UIColor.secondaryLabelColor;
		sc.value.text = sl.accessibilityValue = fmt(v);
		__weak TTSliderCell *wc = sc;
		__weak TTTweakPage *ws = self;
		void (^change)(UISlider *, BOOL) = ^(UISlider *x, BOOL save) {
			double n = round(x.value / step) * step;
			wc.value.text = x.accessibilityValue = fmt(n);
			if (!save) return;
			TTWrite(item, @(n));
			[ws refreshSoon];
		};
		[sl addAction:[UIAction actionWithHandler:^(UIAction *a) {
			UISlider *x = (UISlider *)a.sender;
			change(x, !x.tracking);
		}] forControlEvents:UIControlEventValueChanged];
		[sl addAction:[UIAction actionWithHandler:^(UIAction *a) { change((UISlider *)a.sender, YES); }] forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
		return sc;
	} else if ([type isEqualToString:@"stepper"]) {
		NSString *(^fmt)(double) = item[@"format"];
		UIStepper *st = [UIStepper new];
		st.minimumValue = [item[@"min"] doubleValue];
		st.maximumValue = [item[@"max"] doubleValue];
		st.stepValue = [item[@"step"] doubleValue];
		st.value = [TTValue(item) doubleValue];
		st.enabled = on;
		st.accessibilityLabel = item[@"title"];
		c.secondaryText = st.accessibilityValue = fmt(st.value);
		__weak UITableViewCell *wc = cell;
		__weak TTTweakPage *ws = self;
		[st addAction:[UIAction actionWithHandler:^(UIAction *a) {
			UIStepper *x = (UIStepper *)a.sender;
			UIListContentConfiguration *cc = [(UIListContentConfiguration *)wc.contentConfiguration copy];
			cc.secondaryText = x.accessibilityValue = fmt(x.value);
			wc.contentConfiguration = cc;
			TTWrite(item, @(x.value));
			[ws refreshSoon];
		}] forControlEvents:UIControlEventValueChanged];
		cell.accessoryView = st;
	} else if ([type isEqualToString:@"text"] || [type isEqualToString:@"number"]) {
		NSString *v = TTValue(item);
		NSString *(^fmt)(double) = item[@"format"];
		c.secondaryText = fmt ? fmt(v.doubleValue) : !v.length ? TTL(@"Not set") : [item[@"secure"] boolValue] ? [@"••••" stringByAppendingString:[v substringFromIndex:MAX(0, (NSInteger)v.length - 6)]] : v;
		cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
		cell.selectionStyle = UITableViewCellSelectionStyleDefault;
	} else if ([type isEqualToString:@"action"]) {
		c.textProperties.color = !on ? UIColor.secondaryLabelColor : [item[@"destructive"] boolValue] ? UIColor.systemRedColor : self.view.tintColor;
		TTText value = item[@"value"];
		if (value) c.secondaryText = value();
		cell.selectionStyle = UITableViewCellSelectionStyleDefault;
	} else if ([type isEqualToString:@"page"]) {
		TTText value = item[@"value"];
		if (value) c.secondaryText = value();
		cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
		cell.selectionStyle = UITableViewCellSelectionStyleDefault;
	}
	cell.contentConfiguration = c;
	return cell;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
	[tv deselectRowAtIndexPath:ip animated:YES];
	NSDictionary *item = [self itemAt:ip];
	TTCheck enabled = item[@"enabled"];
	if (enabled && !enabled()) return;
	if ([item[@"type"] isEqualToString:@"page"]) {
		UIViewController *(^make)(void) = item[@"page"];
		[self.navigationController pushViewController:make() animated:YES];
	} else if ([item[@"type"] isEqualToString:@"action"]) {
		void (^run)(void) = item[@"set"];
		if (run) run();
		[self refreshSoon];
	} else if ([item[@"type"] isEqualToString:@"text"] || [item[@"type"] isEqualToString:@"number"]) {
		BOOL number = [item[@"type"] isEqualToString:@"number"];
		UIAlertController *ac = [UIAlertController alertControllerWithTitle:item[@"title"] message:nil preferredStyle:UIAlertControllerStyleAlert];
		[ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
			tf.text = number ? [NSString stringWithFormat:@"%.10g", [TTValue(item) doubleValue]] : TTValue(item);
			if (number) tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
			tf.placeholder = item[@"placeholder"];
			tf.autocorrectionType = UITextAutocorrectionTypeNo;
			tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
			tf.clearButtonMode = UITextFieldViewModeWhileEditing;
		}];
		__weak UIAlertController *wac = ac;
		__weak TTTweakPage *ws = self;
		[ac addAction:[UIAlertAction actionWithTitle:TTL(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
		[ac addAction:[UIAlertAction actionWithTitle:TTL(@"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
			NSString *s = [wac.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
			if (number && s.length) {
				NSScanner *sc = [NSScanner scannerWithString:s];
				double d;
				if (![sc scanDouble:&d] || !sc.atEnd || !isfinite(d)) return;
				TTWrite(item, @(d));
			} else TTWrite(item, s.length ? s : nil);
			[ws refreshSoon];
		}]];
		[self presentViewController:ac animated:YES completion:nil];
	}
}
@end

#pragma mark - Backup

// id, English, Korean, icon, key prefixes it owns
static NSArray<NSArray *> *TTBackupGroups(void) {
	NSMutableArray *groups = [NSMutableArray arrayWithObject:@[ @"Perigee", TTL(@"General"), @"gearshape", @[ kHomePress ] ]];
	for (NSArray *t in TTTweaks())
		if ([t[4] boolValue] || [t[7] length]) [groups addObject:@[ t[0], t[1], t[3], [t[7] length] ? @[ TTKey(t[0]), t[7] ] : @[ TTKey(t[0]) ] ]];
	return groups;
}

// Device state (onboarding, downloaded files, fetched tokens) stays out
static BOOL TTGroupHas(NSArray *group, id k) {
	static NSSet *skip;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		skip = [NSSet setWithArray:@[ @"tt.offline.handled", @"tt.offline.files", @"tt.offline.noCoreShown", @"rl.mxmToken", @"rl.spicyRefused" ]];
	});
	if (![k isKindOfClass:NSString.class] || [skip containsObject:k]) return NO;
	for (NSString *p in group[3])
		if ([k hasPrefix:p]) return YES;
	return NO;
}

static NSDictionary *TTPrefs(void) { return [NSUserDefaults.standardUserDefaults persistentDomainForName:NSBundle.mainBundle.bundleIdentifier]; }

static NSURL *TTBackup(NSSet<NSString *> *ids) {
	NSDictionary *prefs = TTPrefs();
	NSMutableDictionary *settings = [NSMutableDictionary dictionary];
	for (NSArray *g in TTBackupGroups()) {
		if (![ids containsObject:g[0]]) continue;
		NSMutableDictionary *s = [NSMutableDictionary dictionary];
		[prefs enumerateKeysAndObjectsUsingBlock:^(NSString *k, id v, BOOL *stop) {
			if (TTGroupHas(g, k)) s[k] = v;
		}];
		settings[g[0]] = s;
	}
	NSData *data = [NSPropertyListSerialization dataWithPropertyList:@{ @"perigee": TT_BUILD, @"date": NSDate.date, @"settings": settings } format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
	NSDateFormatter *f = [NSDateFormatter new];
	f.dateFormat = @"yyMMdd-HHmmss";
	NSURL *file = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"Perigee-%@.perigeebak", [f stringFromDate:NSDate.date]]]];
	return [data writeToURL:file atomically:YES] ? file : nil;
}

// Only the groups in the file are replaced, the rest stay as they are
static void TTRestore(NSURL *url) {
	NSData *data = [NSData dataWithContentsOfURL:url];
	NSDictionary *plist = data ? TTAs([NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil], NSDictionary.class) : nil;
	NSDictionary *settings = TTAs(plist[@"settings"], NSDictionary.class);
	NSMutableArray *groups = [NSMutableArray array], *names = [NSMutableArray array];
	for (NSArray *g in TTBackupGroups())
		if (TTAs(settings[g[0]], NSDictionary.class)) {
			[groups addObject:g];
			[names addObject:g[1]];
		}
	if (!TTAs(plist[@"perigee"], NSString.class) || !groups.count) return TTAlert(TTL(@"Not a Perigee backup"), nil, nil);
	NSDate *date = TTAs(plist[@"date"], NSDate.class);
	NSString *when = date ? [NSDateFormatter localizedStringFromDate:date dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterShortStyle] : plist[@"perigee"];
	NSString *message = [NSString stringWithFormat:TTL(@"These settings will be replaced with the backup from %@:\n%@"), when, [names componentsJoinedByString:@", "]];
	TTAlert(TTL(@"Restore settings?"), message, @[
		[UIAlertAction actionWithTitle:TTL(@"Cancel") style:UIAlertActionStyleCancel handler:nil],
		[UIAlertAction actionWithTitle:TTL(@"Restore") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
			NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
			NSDictionary *prefs = TTPrefs();
			for (NSArray *g in groups) {
				for (NSString *k in prefs)
					if (TTGroupHas(g, k)) [d removeObjectForKey:k];
				[settings[g[0]] enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) {
					if (TTGroupHas(g, k)) [d setObject:v forKey:k];
				}];
			}
			TTLog(@"restored %@ from %@", [names componentsJoinedByString:@", "], plist[@"perigee"]);
			TTAskRestart();
		}],
	]);
}

static NSString *TTStamp(void) {
	NSDateFormatter *f = [NSDateFormatter new];
	f.dateFormat = @"yyMMdd-HHmmss";
	return [f stringFromDate:NSDate.date];
}

static NSString *TTLogText(void) {
	NSError *err;
	OSLogStore *store = [OSLogStore storeWithScope:OSLogStoreCurrentProcessIdentifier error:&err];
	NSMutableString *out = [NSMutableString stringWithFormat:@"Perigee %@, TIDAL %@, iOS %@\n", TT_BUILD,
	                                                       [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"], UIDevice.currentDevice.systemVersion];
	NSDateFormatter *f = [NSDateFormatter new];
	f.dateFormat = @"HH:mm:ss.SSS";
	for (OSLogEntry *e in [store entriesEnumeratorWithOptions:0 position:nil predicate:nil error:&err]) {
		NSString *sub = [e isKindOfClass:OSLogEntryLog.class] ? ((OSLogEntryLog *)e).subsystem : nil;
		if ([e.composedMessage containsString:@"[Tidal"] || [e.composedMessage containsString:@"[PerigeeLyrics]"] || [sub hasPrefix:@"com.tidal.sdk.offliner"]) [out appendFormat:@"%@ %@\n", [f stringFromDate:e.date], e.composedMessage];
	}
	if (err) [out appendFormat:@"%@\n", err];
	return out;
}

static NSURL *TTLogFile(void) {
	NSURL *file = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"Perigee-%@.log", TTStamp()]]];
	return [TTLogText() writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:nil] ? file : nil;
}

static NSURL *TTDebugFile(void) {
	NSFileManager *fm = NSFileManager.defaultManager;
	NSURL *dir = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[@"Perigee-debug-" stringByAppendingString:TTStamp()]]];
	[fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
	[TTLogText() writeToURL:[dir URLByAppendingPathComponent:@"log.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
	[[NSUserDefaults.standardUserDefaults persistentDomainForName:NSBundle.mainBundle.bundleIdentifier] writeToURL:[dir URLByAppendingPathComponent:@"defaults.plist"] error:nil];
	__block BOOL guarded;
	dispatch_sync(dispatch_get_main_queue(), ^{ guarded = UIApplication.sharedApplication.isProtectedDataAvailable; });
	NSMutableString *list = [NSMutableString stringWithFormat:@"protected data available %d\n", guarded];
	NSDateFormatter *f = [NSDateFormatter new];
	f.dateFormat = @"yyMMdd-HHmmss";
	for (NSString *top in @[ @"Library", @"Documents" ]) {
		NSString *root = [NSHomeDirectory() stringByAppendingPathComponent:top];
		NSDirectoryEnumerator *e = [fm enumeratorAtPath:root];
		for (NSString *rel in e) {
			NSDictionary *a = e.fileAttributes;
			BOOL folder = [a.fileType isEqual:NSFileTypeDirectory];
			[list appendFormat:@"%@/%@\t%@\t%@\t%@\n", top, rel, folder ? @"dir" : @(a.fileSize), a[NSFileProtectionKey] ?: @"-", [f stringFromDate:a.fileModificationDate]];
			if (folder && ([rel hasPrefix:@"Caches/"] || [rel hasPrefix:@"WebKit"] || [rel.pathExtension isEqual:@"movpkg"])) [e skipDescendants];
			NSString *name = rel.lastPathComponent;
			BOOL want = [rel hasPrefix:@"Preferences/"] || [name containsString:@".sqlite"] || [name hasSuffix:@".db"] || [name hasSuffix:@".db-wal"] || [name hasSuffix:@".db-shm"] || [name hasSuffix:@".store"];
			if (folder || !want || a.fileSize > 50 << 20 || [top isEqual:@"Documents"]) continue;
			NSURL *to = [dir URLByAppendingPathComponent:[@"files" stringByAppendingPathComponent:rel]];
			[fm createDirectoryAtURL:to.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
			[fm copyItemAtPath:[root stringByAppendingPathComponent:rel] toPath:to.path error:nil];
		}
	}
	[list writeToURL:[dir URLByAppendingPathComponent:@"files.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
	__block NSURL *zip;
	NSURL *dest = [dir URLByAppendingPathExtension:@"zip"];
	[[NSFileCoordinator new] coordinateReadingItemAtURL:dir options:NSFileCoordinatorReadingForUploading error:nil byAccessor:^(NSURL *tmp) {
		if ([fm moveItemAtURL:tmp toURL:dest error:nil]) zip = dest;
	}];
	[fm removeItemAtURL:dir error:nil];
	return zip;
}

static void TTShare(UIViewController *vc, NSURL *file, id<UIPopoverPresentationControllerSourceItem> source) {
	if (!file) return TTAlert(TTL(@"Couldn't save the file"), nil, nil);
	UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[ file ] applicationActivities:nil];
	share.popoverPresentationController.sourceItem = source;
	[vc presentViewController:share animated:YES completion:nil];
}

@interface TTBackupPick : TTGroupedTable
@end

@implementation TTBackupPick {
	NSArray<NSArray *> *_groups;
	NSMutableSet<NSString *> *_picked;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = TTL(@"Back Up Settings");
	self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
	self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:TTL(@"Export") style:UIBarButtonItemStyleDone target:self action:@selector(export:)];
	if (!gVersions) TTScan();
	_groups = [TTBackupGroups() filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSArray *g, id b) { return [g[0] isEqualToString:@"Perigee"] || gVersions[g[0]]; }]];
	_picked = [NSMutableSet set];
	for (NSArray *g in _groups) [_picked addObject:g[0]];
}

- (void)export:(UIBarButtonItem *)sender { TTShare(self, TTBackup(_picked), sender); }

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return _groups.count; }
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s { return TTL(@"What to Back Up"); }
- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s { return TTL(@"Secondary Login isn't included."); }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
	NSArray *g = _groups[ip.row];
	UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
	UIListContentConfiguration *c = UIListContentConfiguration.cellConfiguration;
	c.text = g[1];
	c.image = [UIImage systemImageNamed:g[2]];
	cell.contentConfiguration = c;
	cell.accessoryType = [_picked containsObject:g[0]] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
	return cell;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
	[tv deselectRowAtIndexPath:ip animated:YES];
	NSString *gid = _groups[ip.row][0];
	if ([_picked containsObject:gid]) [_picked removeObject:gid];
	else [_picked addObject:gid];
	self.navigationItem.rightBarButtonItem.enabled = _picked.count > 0;
	[self refreshInPlace];
}
@end

@interface TTBackupPage : TTGroupedTable <UIDocumentPickerDelegate>
@end

@implementation TTBackupPage

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = TTL(@"Back Up & Restore");
	self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return 2; }
- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s {
	return TTL(@"Saves your Perigee settings to a single .perigeebak file, or loads them back from one.");
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
	UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
	UIListContentConfiguration *c = UIListContentConfiguration.cellConfiguration;
	c.text = ip.row ? TTL(@"Restore Settings") : TTL(@"Back Up Settings");
	if (ip.row) c.textProperties.color = self.view.tintColor;
	else cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
	cell.contentConfiguration = c;
	return cell;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
	[tv deselectRowAtIndexPath:ip animated:YES];
	if (!ip.row) return [self.navigationController pushViewController:[[TTBackupPick alloc] initWithStyle:UITableViewStyleInsetGrouped] animated:YES];
	UTType *type = [UTType typeWithFilenameExtension:@"perigeebak"] ?: UTTypeData;
	UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ type ] asCopy:YES];
	picker.delegate = self;
	[self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
	if (urls.firstObject) TTRestore(urls.firstObject);
}
@end

typedef NS_ENUM(NSInteger, TTAdvancedRow) { TTRowOnboarding, TTRowLogs, TTRowDebug, TTRowBackup, TTRowLogin, TTRowTestUpdate };

@interface TTSettings : TTGroupedTable
@end

@implementation TTSettings {
	NSArray<NSArray *> *_tweaks;
	BOOL _showTweaks;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = TTL(@"Settings");
	self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
	self.navigationController.navigationBar.prefersLargeTitles = YES;
	self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:self action:@selector(close)];
	_tweaks = TTInstalled();
	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateChanged:) name:@"TTUpdateChanged" object:nil];
	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateChanged:) name:@"TTV1Changed" object:nil];
}

- (void)updateChanged:(NSNotification *)n { [self refreshInPlace]; }

- (void)viewWillAppear:(BOOL)animated {
	[super viewWillAppear:animated];
	[self.tableView reloadData];
}

- (void)viewDidDisappear:(BOOL)animated {
	[super viewDidDisappear:animated];
	if (self.navigationController.isBeingDismissed) [NSNotificationCenter.defaultCenter postNotificationName:@"TTSettingsClosed" object:nil];
}

- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)export:(UITableViewCell *)source with:(NSURL *(^)(void))make {
	if (source.accessoryView) return;
	UIActivityIndicatorView *spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
	[spin startAnimating];
	source.accessoryView = spin;
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSURL *file = make();
		dispatch_async(dispatch_get_main_queue(), ^{
			source.accessoryView = nil;
			TTShare(self, file, source);
		});
	});
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 4; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return s == 0 ? _tweaks.count : s == 3 ? 3 + (_showTweaks ? gLoaded.count : 0) : s == 2 ? TTRowTestUpdate + TT_DEV : 1; }
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s { return s == 2 ? TTL(@"Advanced") : s == 3 ? TTL(@"About Perigee") : nil; }

- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s {
	return s == 2 ? TTL(@"Used to get audio without HLS FairPlay or DRM.") : nil;
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
	UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
	UIListContentConfiguration *c;
	if (ip.section == 0) {
		NSArray *t = _tweaks[ip.row];
		c = UIListContentConfiguration.subtitleCellConfiguration;
		c.text = t[1];
		c.secondaryText = t[5];
		if (TTOn(t) != gLaunchOn[t[0]].boolValue) c.secondaryText = TTL(@"Restart TIDAL to apply");
		else if (!TTOn(t)) c.secondaryText = TTL(@"Off");
		c.secondaryTextProperties.color = UIColor.secondaryLabelColor;
		c.image = [UIImage systemImageNamed:t[3]];
		c.imageProperties.tintColor = TTOn(t) ? nil : UIColor.tertiaryLabelColor;
		cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
	} else if (ip.section == 1) {
		c = UIListContentConfiguration.cellConfiguration;
		c.text = TTL(@"Hold Home Tab to Open");
		UISwitch *sw = [UISwitch new];
		sw.on = [NSUserDefaults.standardUserDefaults boolForKey:kHomePress];
		[sw addAction:[UIAction actionWithHandler:^(UIAction *a) {
			[NSUserDefaults.standardUserDefaults setBool:((UISwitch *)a.sender).on forKey:kHomePress];
		}] forControlEvents:UIControlEventValueChanged];
		cell.accessoryView = sw;
		cell.selectionStyle = UITableViewCellSelectionStyleNone;
	} else if (ip.section == 2 && ip.row == TTRowLogin) {
		NSString *user = TTV1User();
		c = UIListContentConfiguration.valueCellConfiguration;
		c.text = user ? TTL(@"Log Out of Secondary Login") : TTL(@"Secondary Login");
		c.secondaryText = user;
		c.textProperties.color = user ? UIColor.systemRedColor : self.view.tintColor;
	} else if (ip.section == 2) {
		c = UIListContentConfiguration.cellConfiguration;
		switch ((TTAdvancedRow)ip.row) {
		case TTRowOnboarding: c.text = TTL(@"Reset Onboarding"); break;
		case TTRowLogs: c.text = TTL(@"Export Logs"); break;
		case TTRowDebug: c.text = TTL(@"Export Debug Data"); break;
		case TTRowBackup: c.text = TTL(@"Back Up & Restore"); break;
		default: c.text = TTL(@"Test Update Sheet"); break;
		}
		if (ip.row == TTRowBackup) cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
		else c.textProperties.color = self.view.tintColor;
	} else if (ip.row == 0) {
		c = UIListContentConfiguration.valueCellConfiguration;
		c.text = TTL(@"Version");
		c.secondaryText = TT_BUILD;
		cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
	} else if (ip.row == 1) {
		c = UIListContentConfiguration.valueCellConfiguration;
		c.text = TTL(@"Check for Updates");
		c.textProperties.color = self.view.tintColor;
		switch (gUpdate) {
		case TTUpdateUnknown: break;
		case TTUpdateChecking: c.secondaryText = TTL(@"Checking…"); break;
		case TTUpdateLatest:
			c.secondaryText = TTL(@"Up to date");
			c.secondaryTextProperties.color = UIColor.systemGreenColor;
			break;
		case TTUpdateFailed:
			c.secondaryText = TTL(@"Couldn't check");
			c.secondaryTextProperties.color = UIColor.systemRedColor;
			break;
		case TTUpdateAvailable:
			c.secondaryText = [NSString stringWithFormat:TTL(@"v%@ available"), gLatest];
			c.secondaryTextProperties.color = UIColor.systemOrangeColor;
			break;
		}
	} else if (ip.row == 2) {
		c = UIListContentConfiguration.valueCellConfiguration;
		c.text = TTL(@"Tweaks");
		c.secondaryText = [NSString stringWithFormat:@"%lu", (unsigned long)gLoaded.count];
		UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right" withConfiguration:[UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleFootnote scale:UIImageSymbolScaleMedium]]];
		chevron.tintColor = UIColor.tertiaryLabelColor;
		chevron.transform = _showTweaks ? CGAffineTransformMakeRotation(M_PI_2) : CGAffineTransformIdentity;
		cell.accessoryView = chevron;
	} else {
		NSString *name = gLoaded[ip.row - 3], *v = gVersions[name];
		c = UIListContentConfiguration.valueCellConfiguration;
		c.text = name;
		c.secondaryText = [v isEqualToString:@"0.0.0"] ? nil : v;
		NSDirectionalEdgeInsets m = c.directionalLayoutMargins;
		m.leading += 24;
		c.directionalLayoutMargins = m;
		cell.selectionStyle = UITableViewCellSelectionStyleNone;
	}
	cell.contentConfiguration = c;
	return cell;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
	[tv deselectRowAtIndexPath:ip animated:YES];
	if (ip.section == 0) [self.navigationController pushViewController:[[TTTweakPage alloc] initWithTweak:_tweaks[ip.row]] animated:YES];
	else if (ip.section == 2 && ip.row == TTRowLogin) TTV1User() ? TTV1Save(nil) : TTV1Login();
	else if (ip.section == 2 && ip.row == TTRowTestUpdate) TTShowUpdate(@"999999-9999", @[ @[ @"999999-9999", @"## Test\n- **Bold** item\n- `code`\n> quote\n\nhttps://github.com/seomin0610/Perigee" ], @[ @"999999-9998", @"- Older item" ] ]);
	else if (ip.section == 2 && ip.row == TTRowLogs) [self export:[tv cellForRowAtIndexPath:ip] with:^{ return TTLogFile(); }];
	else if (ip.section == 2 && ip.row == TTRowDebug) [self export:[tv cellForRowAtIndexPath:ip] with:^{ return TTDebugFile(); }];
	else if (ip.section == 2 && ip.row == TTRowBackup) [self.navigationController pushViewController:[[TTBackupPage alloc] initWithStyle:UITableViewStyleInsetGrouped] animated:YES];
	else if (ip.section == 2) {
		[NSUserDefaults.standardUserDefaults removeObjectForKey:kSeenBuild];
		TTAlert(TTL(@"Onboarding reset"), TTL(@"Settings will open the next time TIDAL starts."), nil);
	} else if (ip.section == 3 && ip.row == 0) TTShowChanges();
	else if (ip.section == 3 && ip.row == 1) TTCheckUpdate(YES);
	else if (ip.section == 3 && ip.row == 2) {
		_showTweaks = !_showTweaks;
		NSMutableArray *rows = [NSMutableArray array];
		for (NSUInteger i = 0; i < gLoaded.count; i++) [rows addObject:[NSIndexPath indexPathForRow:3 + i inSection:3]];
		if (_showTweaks) [tv insertRowsAtIndexPaths:rows withRowAnimation:UITableViewRowAnimationFade];
		else [tv deleteRowsAtIndexPaths:rows withRowAnimation:UITableViewRowAnimationFade];
		UIView *chevron = [tv cellForRowAtIndexPath:ip].accessoryView;
		[UIView animateWithDuration:0.25 animations:^{ chevron.transform = self->_showTweaks ? CGAffineTransformMakeRotation(M_PI_2) : CGAffineTransformIdentity; }];
	}
}
@end

@interface TTCore : NSObject
@end
@implementation TTCore
+ (void)openSettings:(id)sender { [self open:nil from:sender]; }
// Called by name from other tweaks
+ (void)openTweak:(NSString *)dylib { [self open:dylib from:nil]; }

+ (void)open:(NSString *)dylib from:(id)source {
	UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[[TTSettings alloc] initWithStyle:UITableViewStyleInsetGrouped]];
	for (NSArray *t in TTInstalled())
		if ([t[0] isEqualToString:dylib]) [nav pushViewController:[[TTTweakPage alloc] initWithTweak:t] animated:NO];
	if (@available(iOS 26.0, *)) {
		__weak id weakSource = source;
		if ([source isKindOfClass:UIBarButtonItem.class])
			nav.preferredTransition = [UIViewControllerTransition zoomWithOptions:nil sourceBarButtonItemProvider:^UIBarButtonItem *(UIZoomTransitionSourceViewProviderContext *c) { return weakSource; }];
		else if ([source isKindOfClass:UIView.class])
			nav.preferredTransition = [UIViewControllerTransition zoomWithOptions:nil sourceViewProvider:^UIView *(UIZoomTransitionSourceViewProviderContext *c) { return weakSource; }];
	}
	[TTTop() presentViewController:nav animated:YES completion:nil];
}
@end

#pragma mark - Entry in TIDAL's Settings

static UITableView *TTFindTable(UIView *v) {
	if ([v isKindOfClass:UITableView.class]) return (UITableView *)v;
	for (UIView *s in v.subviews) {
		UITableView *t = TTFindTable(s);
		if (t) return t;
	}
	return nil;
}

// Header only: the footer is PerigeeLyrics'
static void TTAddSettingsEntry(UIViewController *vc) {
	UINavigationItem *ni = vc.navigationItem;
	BOOL has = NO;
	for (UIBarButtonItem *i in ni.rightBarButtonItems) has |= i.action == @selector(openSettings:);
	if (!has) {
		UIBarButtonItem *b = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"puzzlepiece.extension"] style:UIBarButtonItemStylePlain target:TTCore.class action:@selector(openSettings:)];
		b.accessibilityLabel = TTL(@"Tweaks");
		ni.rightBarButtonItems = [ni.rightBarButtonItems ?: @[] arrayByAddingObject:b];
	}
	if (vc.navigationController && !vc.navigationController.navigationBarHidden) return;
	dispatch_async(dispatch_get_main_queue(), ^{
		UITableView *table = TTFindTable(vc.viewIfLoaded);
		UIView *old = table.tableHeaderView;
		if (!table || [old.accessibilityIdentifier isEqualToString:@"tt.settings"]) return;
		CGFloat w = table.bounds.size.width, rowH = 62;
		UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, rowH + old.bounds.size.height)];
		header.accessibilityIdentifier = @"tt.settings";
		UIButtonConfiguration *c = UIButtonConfiguration.tintedButtonConfiguration;
		if (@available(iOS 26.0, *)) c = UIButtonConfiguration.glassButtonConfiguration;
		c.title = TTL(@"Tweaks");
		c.image = [UIImage systemImageNamed:@"puzzlepiece.extension"];
		c.imagePadding = 8;
		UIButton *hb = [UIButton buttonWithConfiguration:c primaryAction:[UIAction actionWithHandler:^(UIAction *a) { [TTCore openSettings:a.sender]; }]];
		hb.frame = CGRectMake(16, 14, w - 32, 48);
		hb.autoresizingMask = UIViewAutoresizingFlexibleWidth;
		[header addSubview:hb];
		if (old) {
			old.frame = CGRectMake(0, rowH, w, old.bounds.size.height);
			old.autoresizingMask = UIViewAutoresizingFlexibleWidth;
			[header addSubview:old];
		}
		table.tableHeaderView = header;
	});
}

#pragma mark - Long press on Home in the tab bar

// tag 0 = WiMP.Tab.home; TidalLiquidTab answers for its own bar
static UIView *TTHomeTab(UITouch *touch) {
	static BOOL (*liquid)(UITouch *);
	static dispatch_once_t once;
	dispatch_once(&once, ^{ liquid = dlsym(RTLD_DEFAULT, "LTHomeTouch"); });
	if (liquid && liquid(touch)) return touch.view;
	for (UIView *v = touch.view; v; v = v.superview)
		if ([v isKindOfClass:UIButton.class] && v.tag == 0)
			for (id t in ((UIButton *)v).allTargets)
				if ([[(UIButton *)v actionsForTarget:t forControlEvent:UIControlEventTouchUpInside] containsObject:@"tabButtonTapped:"]) return v;
	return nil;
}

@interface TTHomePress : NSObject <UIGestureRecognizerDelegate>
@end
@implementation TTHomePress
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)touch {
	return [NSUserDefaults.standardUserDefaults boolForKey:kHomePress] && TTHomeTab(touch);
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other { return YES; }
- (void)pressed:(UILongPressGestureRecognizer *)g {
	if (g.state != UIGestureRecognizerStateBegan) return;
	[[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
	[TTCore open:nil from:nil];
}
@end

static void (*orig_viewWillAppear)(UIViewController *, SEL, BOOL);
static void hook_viewWillAppear(UIViewController *self, SEL _cmd, BOOL animated) {
	orig_viewWillAppear(self, _cmd, animated);
	if ([self isKindOfClass:objc_getClass("_TtC4WiMP13SettingsScene")]) TTAddSettingsEntry(self);
	else if ([self isKindOfClass:objc_getClass("_TtC4WiMP9MainScene")]) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
		NSString *build = TT_DEV ? @"dev" : TT_BUILD;
		if ([[d stringForKey:kSeenBuild] isEqualToString:build]) return;
		[d setObject:build forKey:kSeenBuild];
		[TTCore openSettings:nil];
	});
}

#pragma mark - Hang report

enum { kHangThreads = 64, kHangFrames = 24 };
static _Atomic double gPong;
static _Atomic bool gPinging, gHung;
static _Atomic thread_t gMainThread;

static BOOL TTReadable(uintptr_t a, void *out, size_t len) {
	vm_size_t got;
	return a && !vm_read_overwrite(mach_task_self(), (vm_address_t)a, len, (vm_address_t)out, &got) && got == len;
}

// runs with the thread suspended: no malloc, no locks
static int TTStack(thread_t th, uintptr_t *out) {
	arm_thread_state64_t st;
	mach_msg_type_number_t n = ARM_THREAD_STATE64_COUNT;
	if (thread_get_state(th, ARM_THREAD_STATE64, (thread_state_t)&st, &n)) return 0;
	int k = 0;
	out[k++] = (uintptr_t)arm_thread_state64_get_pc(st);
	out[k++] = (uintptr_t)arm_thread_state64_get_lr(st);
	uintptr_t fp = (uintptr_t)arm_thread_state64_get_fp(st), pair[2];
	while (!(fp & 7) && k < kHangFrames && TTReadable(fp, pair, sizeof pair) && pair[1]) {
		out[k++] = pair[1];
		if (pair[0] <= fp) break;
		fp = pair[0];
	}
	return k;
}

static void TTHang(double stuck) {
	static uintptr_t frames[kHangThreads][kHangFrames];
	static int counts[kHangThreads];
	static char labels[kHangThreads][48];
	static BOOL isMain[kHangThreads];
	thread_act_array_t list;
	mach_msg_type_number_t n;
	if (task_threads(mach_task_self(), &list, &n)) return;
	thread_t me = mach_thread_self(), main = atomic_load(&gMainThread);
	int m = 0;
	for (mach_msg_type_number_t i = 0; i < n; i++) {
		if (list[i] != me && m < kHangThreads && !thread_suspend(list[i])) {
			labels[m][0] = 0;
			thread_identifier_info_data_t info;
			mach_msg_type_number_t c = THREAD_IDENTIFIER_INFO_COUNT;
			uintptr_t q = 0, probe[8];
			if (!thread_info(list[i], THREAD_IDENTIFIER_INFO, (thread_info_t)&info, &c) && TTReadable((uintptr_t)info.dispatch_qaddr, &q, sizeof q) && TTReadable(q, probe, sizeof probe)) {
				const char *l = dispatch_queue_get_label((__bridge dispatch_queue_t)(void *)q);
				if (l) strlcpy(labels[m], l, sizeof labels[m]);
			}
			isMain[m] = list[i] == main;
			counts[m] = TTStack(list[i], frames[m]);
			thread_resume(list[i]);
			m++;
		}
		mach_port_deallocate(mach_task_self(), list[i]);
	}
	mach_port_deallocate(mach_task_self(), me);
	vm_deallocate(mach_task_self(), (vm_address_t)list, n * sizeof(thread_t));
	TTLog(@"hang: main thread stuck %.1f s, %d threads", stuck, m);
	for (int t = 0; t < m; t++) {
		NSMutableString *line = [NSMutableString string];
		for (int f = 0; f < counts[t]; f++) {
			uintptr_t a = frames[t][f] & 0x0000000FFFFFFFFFULL;
			Dl_info d;
			if (dladdr((void *)a, &d) && d.dli_fname) {
				const char *name = strrchr(d.dli_fname, '/');
				[line appendFormat:@" %s+0x%lx", name ? name + 1 : d.dli_fname, (unsigned long)(a - (uintptr_t)d.dli_fbase)];
				if (d.dli_sname) [line appendFormat:@"(%s)", d.dli_sname];
			} else [line appendFormat:@" 0x%lx", (unsigned long)a];
			if (f % 8 == 7 || f == counts[t] - 1) {
				TTLog(@"hang: %d%@ %s:%@", t, isMain[t] ? @" MAIN" : @"", labels[t], line);
				[line setString:@""];
			}
		}
	}
}

static void TTWatchMain(void) {
	static dispatch_source_t timer;
	atomic_store(&gPong, CFAbsoluteTimeGetCurrent());
	timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_queue_create("TidalCore.hang", DISPATCH_QUEUE_SERIAL));
	dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC, 100 * NSEC_PER_MSEC);
	__block double last = CFAbsoluteTimeGetCurrent();
	dispatch_source_set_event_handler(timer, ^{
		double now = CFAbsoluteTimeGetCurrent();
		if (now - last > 1.5) atomic_store(&gPong, now);
		last = now;
		double stuck = now - atomic_load(&gPong);
		if (stuck > 3 && !atomic_exchange(&gHung, true)) TTHang(stuck);
		if (!atomic_exchange(&gPinging, true))
			dispatch_async(dispatch_get_main_queue(), ^{
				if (!atomic_load(&gMainThread)) atomic_store(&gMainThread, mach_thread_self());
				atomic_store(&gPong, CFAbsoluteTimeGetCurrent());
				atomic_store(&gPinging, false);
				atomic_store(&gHung, false);
			});
	});
	dispatch_resume(timer);
}

__attribute__((constructor)) static void TTInit(void) {
	TTWatchMain();
	TTLangLoad();
	NSMutableDictionary *on = [NSMutableDictionary dictionary];
	for (NSArray *t in TTTweaks()) on[t[0]] = @(TTOn(t) || ![t[4] boolValue]);
	gLaunchOn = on;

	Method m = class_getInstanceMethod(UIViewController.class, @selector(viewWillAppear:));
	orig_viewWillAppear = (void *)method_setImplementation(m, (IMP)hook_viewWillAppear);

	[NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
		static dispatch_once_t once;
		dispatch_once(&once, ^{ TTCheckUpdate(NO); });
	}];
	TTHomePress *home = [TTHomePress new];
	[NSNotificationCenter.defaultCenter addObserverForName:UIWindowDidBecomeKeyNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
		UIWindow *w = n.object;
		for (UIGestureRecognizer *g in w.gestureRecognizers) if (g.delegate == home) return;
		UILongPressGestureRecognizer *g = [[UILongPressGestureRecognizer alloc] initWithTarget:home action:@selector(pressed:)];
		g.delegate = home;
		[w addGestureRecognizer:g];
	}];
	TTLog(@"loaded, build %@", TT_BUILD);
}
