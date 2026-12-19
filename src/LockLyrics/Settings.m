#import "LL.h"
#import <objc/runtime.h>

@interface LLSettings : UITableViewController
@end

@implementation LLSettings

- (instancetype)init {
	if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
		self.title = LLL(@"Lock Screen");
		self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:self action:@selector(close)];
	}
	return self;
}

- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }

- (NSArray<NSString *> *)keysIn:(NSInteger)section {
	if (section == 0) return !LLOn(@"lyrics") || !LLArtAvailable() ? @[ @"lyrics" ] : LLOn(@"full") ? @[ @"lyrics", @"full", @"tr", @"moving" ] : @[ @"lyrics", @"full" ];
	if (section == 1) return LLOn(@"art") && LLArtAvailable() ? @[ @"art", @"artTidal", @"artApple" ] : @[ @"art" ];
	return @[ @"cache" ];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 3; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return [self keysIn:s].count; }

- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s {
	if (s == 0) return LLL(@"The line being sung shows in place of the artist on the lock screen and in Control Center. Lyrics come from Perigee Lyrics. Full-Screen Lyrics draws them over the whole lock screen instead. Moving Background slowly animates the blurred cover and uses more battery.");
	if (s == 1) return LLArtAvailable() ? LLL(@"The album's moving cover plays on the lock screen. TIDAL's own video cover first, then Apple Music's motion cover.")
	                                    : LLL(@"Needs iOS 26 or later.");
	return LLL(@"Downloaded cover videos. iOS also clears them when storage runs low.");
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
	NSString *key = [self keysIn:ip.section][ip.row];
	UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
	if ([key isEqualToString:@"cache"]) {
		cell.textLabel.text = LLL(@"Clear Cover Cache");
		cell.textLabel.textColor = UIColor.systemRedColor;
		cell.detailTextLabel.text = [NSByteCountFormatter stringFromByteCount:(long long)LLArtCacheBytes() countStyle:NSByteCountFormatterCountStyleFile];
		return cell;
	}
	NSDictionary *names = @{
		@"lyrics": LLL(@"Lock Screen Lyrics"),
		@"full": LLL(@"Full-Screen Lyrics"),
		@"tr": LLL(@"Translation"),
		@"moving": LLL(@"Moving Background"),
		@"art": LLL(@"Animated Artwork"),
		@"artTidal": LLL(@"TIDAL Video Covers"),
		@"artApple": LLL(@"Apple Music Motion Covers"),
	};
	cell.textLabel.text = names[key];
	cell.selectionStyle = UITableViewCellSelectionStyleNone;
	if (([key hasPrefix:@"art"] && ![key isEqualToString:@"art"]) || [key isEqualToString:@"full"] || [key isEqualToString:@"tr"] || [key isEqualToString:@"moving"]) cell.indentationLevel = 1;
	UISwitch *sw = [UISwitch new];
	sw.on = LLOn(key);
	sw.enabled = ![key hasPrefix:@"art"] || LLArtAvailable();
	sw.accessibilityIdentifier = key;
	[sw addTarget:self action:@selector(toggled:) forControlEvents:UIControlEventValueChanged];
	cell.accessoryView = sw;
	return cell;
}

- (void)toggled:(UISwitch *)sw {
	NSString *key = sw.accessibilityIdentifier;
	[NSUserDefaults.standardUserDefaults setBool:sw.on forKey:[@"ll." stringByAppendingString:key]];
	if ([key hasPrefix:@"art"] || [key isEqualToString:@"moving"]) LLArtReset(NO);
	LLSend(YES);
	if ([key isEqualToString:@"lyrics"] || [key isEqualToString:@"full"]) [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:0] withRowAnimation:UITableViewRowAnimationAutomatic];
	if ([key isEqualToString:@"art"]) [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:1] withRowAnimation:UITableViewRowAnimationAutomatic];
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
	[tv deselectRowAtIndexPath:ip animated:YES];
	if (![[self keysIn:ip.section][ip.row] isEqualToString:@"cache"]) return;
	LLArtReset(YES);
	LLSend(YES);
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [tv reloadData]; });
}
@end

@implementation LLSettings (TTCore)
+ (NSArray *)ttSections {
	void (^art)(id) = ^(id v) {
		LLArtReset(NO);
		LLSend(YES);
	};
	BOOL (^artShown)(void) = ^BOOL { return LLOn(@"art") && LLArtAvailable(); };
	BOOL (^fullShown)(void) = ^BOOL { return LLOn(@"lyrics") && LLOn(@"full") && LLArtAvailable(); };
	return @[
		@{ @"items": @[
			   @{ @"type": @"switch", @"key": @"ll.lyrics", @"default": @YES, @"title": LLL(@"Lock Screen Lyrics"),
			      @"set": ^(id v) { LLSend(YES); } },
			   @{ @"type": @"switch", @"key": @"ll.full", @"default": @NO, @"title": LLL(@"Full-Screen Lyrics"),
			      @"indent": @YES, @"visible": ^BOOL { return LLOn(@"lyrics") && LLArtAvailable(); }, @"set": ^(id v) { LLSend(YES); } },
			   @{ @"type": @"switch", @"key": @"ll.tr", @"default": @YES, @"title": LLL(@"Translation"), @"indent": @YES,
			      @"visible": fullShown, @"set": ^(id v) { LLSend(YES); } },
			   @{ @"type": @"switch", @"key": @"ll.moving", @"default": @NO, @"title": LLL(@"Moving Background"), @"indent": @YES,
			      @"visible": fullShown, @"set": ^(id v) {
				      LLArtReset(NO);
				      LLSend(YES);
			      } },
		   ],
		   @"footer": LLL(@"The line being sung shows in place of the artist on the lock screen and in Control Center. Lyrics come from Perigee Lyrics. Full-Screen Lyrics draws them over the whole lock screen instead. Moving Background slowly animates the blurred cover and uses more battery.") },
		@{ @"items": @[
			   @{ @"type": @"switch", @"key": @"ll.art", @"default": @YES, @"title": LLL(@"Animated Artwork"), @"set": art,
			      @"enabled": ^BOOL { return LLArtAvailable(); } },
			   @{ @"type": @"switch", @"key": @"ll.artTidal", @"default": @YES, @"title": LLL(@"TIDAL Video Covers"), @"set": art,
			      @"indent": @YES, @"visible": artShown },
			   @{ @"type": @"switch", @"key": @"ll.artApple", @"default": @YES, @"title": LLL(@"Apple Music Motion Covers"), @"set": art,
			      @"indent": @YES, @"visible": artShown },
		   ],
		   @"footer": LLArtAvailable() ? LLL(@"The album's moving cover plays on the lock screen. TIDAL's own video cover first, then Apple Music's motion cover.")
		                               : LLL(@"Needs iOS 26 or later.") },
		@{ @"items": @[ @{ @"type": @"action", @"destructive": @YES, @"title": LLL(@"Clear Cover Cache"),
		                   @"value": ^NSString * { return [NSByteCountFormatter stringFromByteCount:(long long)LLArtCacheBytes() countStyle:NSByteCountFormatterCountStyleFile]; },
		                   @"set": ^{
			                   LLArtReset(YES);
			                   LLSend(YES);
		                   } } ],
		   @"footer": LLL(@"Downloaded cover videos. iOS also clears them when storage runs low.") },
	];
}
@end

static void LLOpenSettings(UIViewController *from) {
	while (from.presentedViewController) from = from.presentedViewController;
	[from presentViewController:[[UINavigationController alloc] initWithRootViewController:[LLSettings new]] animated:YES completion:nil];
}

#pragma mark - Entry in TIDAL's Settings

@interface LLSettingsTarget : NSObject
@end
static __weak UIViewController *gSettingsScene;
@implementation LLSettingsTarget
+ (void)llOpen:(id)sender { LLOpenSettings(gSettingsScene); }
@end

static UITableView *LLFindTable(UIView *v) {
	if ([v isKindOfClass:UITableView.class]) return (UITableView *)v;
	for (UIView *s in v.subviews) {
		UITableView *t = LLFindTable(s);
		if (t) return t;
	}
	return nil;
}

static void LLAddSettingsButton(UIViewController *vc) {
	gSettingsScene = vc;
	UINavigationItem *ni = vc.navigationItem;
	BOOL has = NO;
	for (UIBarButtonItem *i in ni.rightBarButtonItems) has |= i.action == @selector(llOpen:);
	if (!has) {
		UIBarButtonItem *b = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"lock.iphone"] style:UIBarButtonItemStylePlain target:LLSettingsTarget.class action:@selector(llOpen:)];
		b.accessibilityLabel = LLL(@"Lock screen settings");
		ni.rightBarButtonItems = [ni.rightBarButtonItems ?: @[] arrayByAddingObject:b];
	}
	if (vc.navigationController && !vc.navigationController.navigationBarHidden) return;
	dispatch_async(dispatch_get_main_queue(), ^{
		UITableView *table = LLFindTable(vc.viewIfLoaded);
		UIView *old = table.tableHeaderView;
		if (!table || [old.accessibilityIdentifier isEqualToString:@"ll.settings"]) return;
		CGFloat w = table.bounds.size.width, rowH = 62;
		UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, rowH + old.bounds.size.height)];
		header.accessibilityIdentifier = @"ll.settings";
		UIButtonConfiguration *c = [UIButtonConfiguration tintedButtonConfiguration];
		c.title = LLL(@"Lock Screen");
		c.image = [UIImage systemImageNamed:@"lock.iphone"];
		c.imagePadding = 8;
		UIButton *hb = [UIButton buttonWithConfiguration:c primaryAction:[UIAction actionWithHandler:^(UIAction *a) { LLOpenSettings(gSettingsScene); }]];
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

static void (*orig_viewDidAppear)(UIViewController *, SEL, BOOL);
static void hook_viewDidAppear(UIViewController *self, SEL _cmd, BOOL animated) {
	orig_viewDidAppear(self, _cmd, animated);
	if ([self isKindOfClass:objc_getClass("_TtC4WiMP13SettingsScene")] && !NSClassFromString(@"TTCore")) LLAddSettingsButton(self);
}

void LLSettingsInit(void) {
	Method m = class_getInstanceMethod(UIViewController.class, @selector(viewDidAppear:));
	orig_viewDidAppear = (void *)method_setImplementation(m, (IMP)hook_viewDidAppear);
}
