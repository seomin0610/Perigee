#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <objc/message.h>

#define LTLog(fmt, ...) LTLogLine([NSString stringWithFormat:fmt, ##__VA_ARGS__])

static void LTLogLine(NSString *line) {
	NSLog(@"[TidalLiquidTab] %@", line);
	static NSString *path;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		path = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"liquidtab.log"];
		[NSFileManager.defaultManager removeItemAtPath:path error:NULL];
	});
	NSString *stamp = [NSString stringWithFormat:@"%.1f %@\n", CACurrentMediaTime(), line];
	NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
	if (!h) { [stamp writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:NULL]; return; }
	[h seekToEndOfFile];
	[h writeData:[stamp dataUsingEncoding:NSUTF8StringEncoding]];
	[h closeFile];
}

static NSString *LTL(NSString *en) {
	static NSString *(*core)(NSString *);
	if (!core) core = (NSString *(*)(NSString *))dlsym(RTLD_DEFAULT, "TTLang");
	return core ? core(en) : en;
}

static NSString *const kLayout = @"lt.layout", *const kLabels = @"lt.labels", *const kTint = @"lt.tint", *const kFold = @"lt.fold", *const kOrder = @"lt.order", *const kHidden = @"lt.hidden";

static id LTPref(NSString *key, id fallback) { return [NSUserDefaults.standardUserDefaults objectForKey:key] ?: fallback; }

static NSArray<NSArray *> *LTTints(void) {
	return @[
		@[ @"", LTL(@"Default"), UIColor.labelColor ], @[ @"blue", LTL(@"Blue"), UIColor.systemBlueColor ],
		@[ @"cyan", LTL(@"Cyan"), UIColor.systemCyanColor ], @[ @"mint", LTL(@"Mint"), UIColor.systemMintColor ],
		@[ @"green", LTL(@"Green"), UIColor.systemGreenColor ], @[ @"yellow", LTL(@"Yellow"), UIColor.systemYellowColor ],
		@[ @"orange", LTL(@"Orange"), UIColor.systemOrangeColor ], @[ @"red", LTL(@"Red"), UIColor.systemRedColor ],
		@[ @"pink", LTL(@"Pink"), UIColor.systemPinkColor ], @[ @"purple", LTL(@"Purple"), UIColor.systemPurpleColor ],
	];
}

static UIColor *LTTint(void) {
	id name = LTPref(kTint, @"");
	for (NSArray *t in LTTints())
		if ([t[0] isEqual:name]) return t[2];
	return UIColor.labelColor;
}

static BOOL gFold = YES;
static NSInteger gLayout = 2;

static __weak UIScrollView *gScroll;
static const CGFloat kDown = 20;
static const CGFloat kUp = 12;

static const CGFloat kMiniScale = 0.85;
static const CGFloat kMiniPad = 8;
static const CGFloat kArtRadius = 7;
static const CGFloat kMiniGrow = 8;

static const NSInteger kExploreTag = 1;

static void LTHook(Class c, SEL sel, IMP imp, IMP *orig) {
	Method m = class_getInstanceMethod(c, sel);
	if (!m) { LTLog(@"missing %@ %@", c, NSStringFromSelector(sel)); return; }
	if (class_addMethod(c, sel, imp, method_getTypeEncoding(m))) *orig = method_getImplementation(m);
	else *orig = method_setImplementation(m, imp);
}

static id LTIvar(id obj, const char *name) {
	Ivar iv = obj ? class_getInstanceVariable(object_getClass(obj), name) : NULL;
	return iv ? object_getIvar(obj, iv) : nil;
}

static BOOL *LTBoolIvar(id obj, const char *name) {
	Ivar iv = obj ? class_getInstanceVariable(object_getClass(obj), name) : NULL;
	return iv ? (BOOL *)((char *)(__bridge void *)obj + ivar_getOffset(iv)) : NULL;
}

static void LTNoEffect(UIView *v) {
	UIVisualEffectView *e = (UIVisualEffectView *)v;
	if ([v isKindOfClass:UIVisualEffectView.class] && e.effect) e.effect = nil;
	for (UIView *s in v.subviews) LTNoEffect(s);
}

// Invisible without touching hidden/alpha, which TIDAL keeps setting (and we mirror)
static void LTHide(UIView *v) {
	if (![v isKindOfClass:UIView.class]) return;
	if (!v.layer.mask) v.layer.mask = [CALayer layer];
	LTNoEffect(v);
}

static void LTCollect(UIView *v, UIView *tb, NSMutableArray *out) {
	for (UIView *s in v.subviews) {
		if (s.hidden || s.alpha < 0.01 || s.bounds.size.width < 1) continue;
		if ([s isKindOfClass:UIButton.class] && [[(UIButton *)s actionsForTarget:tb forControlEvent:UIControlEventTouchUpInside] containsObject:@"tabButtonTapped:"])
			[out addObject:s];
		else
			LTCollect(s, tb, out);
	}
}

static NSArray<UIButton *> *LTTabButtons(UIView *tb) {
	NSMutableArray *a = [NSMutableArray array];
	if (tb) LTCollect(tb, tb, a);
	[a sortUsingComparator:^NSComparisonResult(UIView *x, UIView *y) {
		return [@([x convertPoint:CGPointZero toView:tb].x) compare:@([y convertPoint:CGPointZero toView:tb].x)];
	}];
	return a;
}

static BOOL LTIsSelected(UIButton *b) { return CGColorGetAlpha(b.tintColor.CGColor) > 0.75; }

// User's order from settings; tabs it doesn't know keep TIDAL's order, search last
static NSArray<UIButton *> *LTOrdered(NSArray<UIButton *> *buttons) {
	NSArray *order = LTPref(kOrder, @[]);
	if (![order isKindOfClass:NSArray.class]) order = @[];
	NSInteger (^rank)(UIButton *) = ^NSInteger(UIButton *b) {
		NSUInteger i = [order indexOfObject:@(b.tag)];
		if (i != NSNotFound) return i;
		return order.count + (b.tag == kExploreTag ? buttons.count : [buttons indexOfObject:b]);
	};
	return [buttons sortedArrayUsingComparator:^NSComparisonResult(UIButton *x, UIButton *y) { return [@(rank(x)) compare:@(rank(y))]; }];
}

static BOOL LTHidden(UIButton *b) {
	NSArray *hidden = LTPref(kHidden, @[]);
	return [hidden isKindOfClass:NSArray.class] && [hidden containsObject:@(b.tag)];
}

static NSArray<UIButton *> *LTShown(NSArray<UIButton *> *buttons) {
	NSArray *shown = [LTOrdered(buttons) filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(UIButton *b, id _) { return !LTHidden(b); }]];
	return shown.count ? shown : LTOrdered(buttons);
}

#pragma mark - Views

@interface LTPage : UIViewController
@end
@implementation LTPage
- (void)viewDidLoad {
	[super viewDidLoad];
	self.view.backgroundColor = nil;
}
@end

@interface LTPass : UIView
@end
@implementation LTPass
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e {
	UIView *v = [super hitTest:p withEvent:e];
	for (UIView *x = v; x && x != self; x = x.superview) {
		if ([x.nextResponder isKindOfClass:LTPage.class] || x.bounds.size.height > self.bounds.size.height / 2) return nil;
		NSString *name = NSStringFromClass(x.class);
		if ([x isKindOfClass:UITabBar.class] || [name containsString:@"TabBar"] || [name containsString:@"Accessory"]) return v;
	}
	return nil;
}
@end

@interface LTAccessory : UIView
@end
@implementation LTAccessory {
	CGRect _grown;
}

- (UIView *)grow {
	UIView *box = nil;
	for (UIView *v = self.superview; v && ![v isKindOfClass:LTPass.class]; v = v.superview)
		if ([NSStringFromClass(v.class) containsString:@"Accessory"]) box = v;
	if (!box || CGRectEqualToRect(box.frame, _grown)) return box;
	if (box.bounds.size.width < box.superview.bounds.size.width * 0.7) return box;
	CGRect f = box.frame;
	f.origin.y -= kMiniGrow;
	f.size.height += kMiniGrow;
	box.frame = _grown = f;
	[box setNeedsLayout];
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		for (UIView *v = self; v && v != box.superview; v = v.superview) LTLog(@"accessory chain %@ %@", v.class, NSStringFromCGRect(v.frame));
	});
	return box;
}

- (void)layoutSubviews {
	[super layoutSubviews];
	UIView *box = [self grow];
	UIView *mini = self.subviews.firstObject;
	CGRect r = self.bounds;
	if (!mini || r.size.height < 1) return;
	if (box && CGRectEqualToRect(box.frame, _grown)) {
		r.size.height += kMiniGrow;
		r.origin.y = CGRectGetMidY([box convertRect:box.bounds toView:self]) - r.size.height / 2;
	}
	CGRect b = CGRectMake(0, 0, (r.size.width - 2 * kMiniPad) / kMiniScale, r.size.height / kMiniScale);
	if (CGRectEqualToRect(mini.bounds, b) && CGPointEqualToPoint(mini.center, CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)))) return;
	[UIView performWithoutAnimation:^{
		mini.transform = CGAffineTransformMakeScale(kMiniScale, kMiniScale);
		mini.bounds = b;
		mini.center = CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r));
		[mini layoutIfNeeded];
	}];
}
@end

#pragma mark - Controller

static char kTag;

@interface LTTabs : UITabBarController <UITabBarControllerDelegate>
@property (nonatomic, weak) UIViewController *glass;
@property (nonatomic, readonly) LTPass *pass;
@property (nonatomic, readonly) LTAccessory *accessoryView;
@property (nonatomic, copy) NSArray<NSNumber *> *tags;
@property (nonatomic, copy) NSArray<UIButton *> *buttons;
- (void)reload;
- (void)minimize:(BOOL)want;
- (BOOL)minimized;
- (void)applyFold;
- (void)popSearch:(BOOL)folded;
@end
static __weak LTTabs *gTabs;

@implementation LTTabs

- (instancetype)initWithGlass:(UIViewController *)glass {
	if ((self = [super initWithNibName:nil bundle:nil])) {
		_glass = glass;
		_pass = [LTPass new];
		_pass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
		_accessoryView = [LTAccessory new];
		self.delegate = self;
	}
	return self;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.view.backgroundColor = nil;
	self.view.tintColor = LTTint();
	[self applyFold];
}

- (void)applyFold {
	if ([self respondsToSelector:@selector(setTabBarMinimizeBehavior:)]) self.tabBarMinimizeBehavior = gFold ? UITabBarMinimizeBehaviorOnScrollDown : UITabBarMinimizeBehaviorNever;
	if (!gFold) [self minimize:NO];
}

- (void)viewDidLayoutSubviews {
	[super viewDidLayoutSubviews];
	[_accessoryView setNeedsLayout];
}

- (void)install {
	UIViewController *gv = _glass, *owner = nil;
	UIView *host = gv.view.superview;
	for (UIResponder *r = host; r && !owner; r = r.nextResponder)
		if ([r isKindOfClass:UIViewController.class]) owner = (UIViewController *)r;
	if (!owner) return;
	if (!self.parentViewController) { // child of whoever owns the view we sit in (MainScene), or UIKit throws a hierarchy inconsistency
		[owner addChildViewController:self];
		self.view.frame = _pass.bounds;
		self.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
		[_pass addSubview:self.view];
		[self didMoveToParentViewController:owner];
		for (NSString *k in @[ @"hidden", @"alpha" ]) [gv.view addObserver:self forKeyPath:k options:0 context:NULL];
		LTLog(@"installed over %@ in %@ (%@)", gv, host, owner);
	}
	NSUInteger i = [host.subviews indexOfObject:gv.view];
	if (i + 1 >= host.subviews.count || host.subviews[i + 1] != _pass) [host insertSubview:_pass aboveSubview:gv.view];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
	[self follow];
}

- (void)follow {
	UIView *gview = _glass.view, *host = gview.superview, *slab = LTIvar(_glass, "containerView");
	if (!host) return;
	_pass.hidden = gview.hidden || slab.hidden;
	_pass.alpha = gview.alpha * (slab ? slab.alpha : 1);
	CGFloat drop = MAX(0, CGRectGetMaxY(gview.frame) - host.bounds.size.height);
	_pass.frame = CGRectOffset(host.bounds, 0, drop);
}

- (void)sync {
	UIViewController *gv = _glass;
	if (!gv.view.window) return;
	[self install];

	for (UIView *s in gv.view.subviews)
		LTHide(s);
	gv.view.userInteractionEnabled = NO;
	BOOL *noCollapse = LTBoolIvar(LTIvar(gv, "viewModel"), "isCollapseDisabled"); // keep TIDAL from animating the mini player we borrowed
	if (noCollapse) *noCollapse = YES;
	[self follow];
	[self syncTabs];
	[self syncMiniPlayer];
}

- (void)reload {
	_tags = nil;
	self.view.tintColor = LTTint();
	[self syncTabs];
	[self applyFold];
	[self popSearch:self.minimized];
}

- (void)tapTIDAL:(NSInteger)tag {
	for (UIButton *b in LTTabButtons(LTIvar(_glass, "customTabBar")))
		if (b.tag == tag) { [b sendActionsForControlEvents:UIControlEventTouchUpInside]; break; }
}

- (void)syncTabs {
	NSArray<UIButton *> *buttons = LTTabButtons(LTIvar(_glass, "customTabBar"));
	if (!buttons.count) return;
	NSArray *tags = [buttons valueForKey:@"tag"];
	if (![tags isEqualToArray:_tags]) {
		BOOL labels = [LTPref(kLabels, @YES) boolValue], search = gLayout != 2;
		Class tabClass = NSClassFromString(@"UITab"), searchClass = NSClassFromString(@"UISearchTab");
		if (!tabClass) { LTLog(@"no UITab (iOS < 18)"); return; }
		UIViewController * (^page)(id) = ^UIViewController *(id tab) { return [LTPage new]; };
		NSMutableArray *tabs = [NSMutableArray array];
		NSArray<UIButton *> *shown = LTShown(buttons);
		for (UIButton *b in shown) {
			id t = b.tag == kExploreTag && search && searchClass
				? [[searchClass alloc] initWithViewControllerProvider:page]
				: [[tabClass alloc] initWithTitle:labels ? b.accessibilityLabel ?: @"" : @"" image:[b imageForState:UIControlStateNormal]
					identifier:[NSString stringWithFormat:@"liquidtab.%ld", (long)b.tag] viewControllerProvider:page];
			[t setAccessibilityLabel:b.accessibilityLabel];
			objc_setAssociatedObject(t, &kTag, @(b.tag), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
			[tabs addObject:t];
		}
		_tags = tags;
		_buttons = buttons;
		self.tabs = tabs;
		LTLog(@"tabs %@ layout %ld", tags, (long)gLayout);
		for (UIButton *b in buttons)
			if (LTIsSelected(b) && ![shown containsObject:b]) {
				NSInteger first = shown.firstObject.tag;
				dispatch_async(dispatch_get_main_queue(), ^{ [self tapTIDAL:first]; });
			}
	}
	for (UIButton *b in buttons) {
		if (!LTIsSelected(b)) continue;
		for (id t in self.tabs)
			if ([objc_getAssociatedObject(t, &kTag) integerValue] == b.tag && self.selectedTab != t) self.selectedTab = t;
		break;
	}
}

// UIKit only folds for a list inside its own tab; TIDAL's lists are not, so we drive it
- (BOOL)minimized {
	id provider = LTIvar(self.tabBar, "_visualProvider");
	SEL target = @selector(currentMorphTarget);
	if (![provider respondsToSelector:target]) return NO;
	return ((NSInteger (*)(id, SEL))objc_msgSend)(provider, target) == 2;
}

- (void)minimize:(BOOL)want {
	id provider = LTIvar(self.tabBar, "_visualProvider");
	SEL set = @selector(setMinimized:), target = @selector(currentMorphTarget);
	if (![provider respondsToSelector:set] || ![provider respondsToSelector:target]) {
		static dispatch_once_t once;
		dispatch_once(&once, ^{ LTLog(@"no minimize on %@ (bar %@)", provider ?: @"nil provider", self.tabBar.class); });
		return;
	}
	BOOL now = ((NSInteger (*)(id, SEL))objc_msgSend)(provider, target) == 2;
	if (now == want) return;
	LTLog(@"minimize %d", want);
	[self popSearch:want];
	((void (*)(id, SEL, BOOL))objc_msgSend)(provider, set, want);
}

// Layout 2 keeps search in the pill, but pops it out as its own circle while folded (iOS 27 prominent tab)
- (void)popSearch:(BOOL)folded {
	if (![self respondsToSelector:@selector(setProminentTabIdentifier:animated:)]) return;
	BOOL hasSearch = NO;
	for (id t in self.tabs) hasSearch |= [objc_getAssociatedObject(t, &kTag) integerValue] == kExploreTag;
	NSString *ident = folded && gLayout == 2 && hasSearch ? [NSString stringWithFormat:@"liquidtab.%ld", (long)kExploreTag] : nil;
	if (ident != self.prominentTabIdentifier && ![ident isEqual:self.prominentTabIdentifier]) [self setProminentTabIdentifier:ident animated:YES];
}

- (void)syncMiniPlayer {
	UIView *mini = LTIvar(_glass, "miniPlayer");
	BOOL *visible = LTBoolIvar(LTIvar(_glass, "viewModel"), "isMiniPlayerVisible");
	if (![mini isKindOfClass:UIView.class] || !visible) return;
	if (mini.superview != _accessoryView) {
		[mini removeFromSuperview]; // drops TIDAL's constraints to its glass slab (it only ever sets them up in viewDidLoad)
		mini.translatesAutoresizingMaskIntoConstraints = YES;
		mini.autoresizingMask = UIViewAutoresizingNone;
		[_accessoryView addSubview:mini];
		UIImageView *art = LTIvar(mini, "albumArtImageView");
		if ([art isKindOfClass:UIImageView.class]) {
			art.layer.cornerRadius = kArtRadius / kMiniScale;
			art.layer.cornerCurve = kCACornerCurveContinuous;
			art.clipsToBounds = YES;
		}
		UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(openPlayer)];
		for (UIGestureRecognizer *own in mini.gestureRecognizers)
			if ([own isKindOfClass:UITapGestureRecognizer.class]) [tap requireGestureRecognizerToFail:own];
		[_accessoryView addGestureRecognizer:tap];
		LTLog(@"mini player moved into accessory");
	}
	for (NSLayoutConstraint *c in mini.constraints)
		if (c.active && c.firstItem == mini && !c.secondItem && (c.firstAttribute == NSLayoutAttributeHeight || c.firstAttribute == NSLayoutAttributeWidth)) c.active = NO;

	Class accessoryClass = NSClassFromString(@"UITabAccessory");
	if (!accessoryClass || (*visible != 0) == (self.bottomAccessory != nil)) return;
	id accessory = *visible ? [[accessoryClass alloc] initWithContentView:_accessoryView] : nil;
	SEL animated = NSSelectorFromString(@"setBottomAccessory:animated:");
	if ([self respondsToSelector:animated]) ((void (*)(id, SEL, id, BOOL))objc_msgSend)(self, animated, accessory, YES);
	else self.bottomAccessory = accessory;
}

- (BOOL)tabBarController:(UITabBarController *)tbc shouldSelectTab:(id)tab {
	[self tapTIDAL:[objc_getAssociatedObject(tab, &kTag) integerValue]];
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 3), dispatch_get_main_queue(), ^{ [self syncTabs]; });
	return YES;
}

- (void)openPlayer {
	SEL s = NSSelectorFromString(@"miniPlayerTapped");
	if ([_glass respondsToSelector:s]) ((void (*)(id, SEL))objc_msgSend)(_glass, s);
}
@end

#pragma mark - Home long press (Perigee settings)

static void LTTabButtonViews(UIView *v, NSMutableArray *out) {
	if (v.hidden || v.alpha < 0.01) return;
	if ([v isKindOfClass:NSClassFromString(@"_UITabButton")]) return [out addObject:v];
	for (UIView *s in v.subviews) LTTabButtonViews(s, out);
}

static CGFloat LTMidX(UIView *v, UIView *bar) { return [v convertPoint:CGPointMake(CGRectGetMidX(v.bounds), 0) toView:bar].x; }

// Home's place in the pill (tabs can be reordered; layout 3's search sits apart on the right)
__attribute__((visibility("default"))) BOOL LTHomeTouch(UITouch *touch) {
	LTTabs *t = gTabs;
	UIView *bar = t.tabBar;
	if (!t || !bar.window || ![touch.view isDescendantOfView:bar] || t.minimized) return NO;
	NSInteger home = -1, i = 0;
	for (id tab in t.tabs) {
		if (gLayout != 2 && [tab isKindOfClass:NSClassFromString(@"UISearchTab")]) continue;
		if ([objc_getAssociatedObject(tab, &kTag) integerValue] == 0) home = i;
		i++;
	}
	NSMutableArray<UIView *> *buttons = [NSMutableArray array];
	LTTabButtonViews(bar, buttons);
	UIView *hit = nil;
	for (UIView *b in buttons)
		if ([b pointInside:[touch locationInView:b] withEvent:nil]) hit = b;
	if (!hit || home < 0) return NO;
	CGFloat x = LTMidX(hit, bar), w = hit.bounds.size.width / 2, last = -CGFLOAT_MAX;
	NSMutableArray<NSNumber *> *xs = [NSMutableArray array];
	for (UIView *b in buttons) [xs addObject:@(LTMidX(b, bar))];
	[xs sortUsingSelector:@selector(compare:)];
	NSInteger rank = 0;
	for (NSNumber *m in xs) // the selection lens can duplicate a button at the same spot
		if (m.doubleValue < x - w && m.doubleValue - last > w) {
			rank++;
			last = m.doubleValue;
		}
	return rank == home;
}

#pragma mark - Settings

@interface LTOrderPage : UITableViewController
@end
@implementation LTOrderPage {
	NSMutableArray<UIButton *> *_rows[2];
}

- (instancetype)init {
	if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
		self.title = LTL(@"Tab Order");
		NSArray<UIButton *> *all = LTOrdered(gTabs.buttons) ?: @[];
		_rows[0] = [LTShown(all) mutableCopy];
		_rows[1] = [all mutableCopy];
		[_rows[1] removeObjectsInArray:_rows[0]];
	}
	return self;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	[self setEditing:YES animated:NO];
}

- (void)save {
	NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
	[d setObject:[[_rows[0] arrayByAddingObjectsFromArray:_rows[1]] valueForKey:@"tag"] forKey:kOrder];
	[d setObject:[_rows[1] valueForKey:@"tag"] forKey:kHidden];
	[gTabs reload];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 2; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return _rows[s].count; }

- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s { return s ? LTL(@"Hidden") : nil; }

- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s {
	return s || gLayout == 2 ? nil : LTL(@"In layout 3, search always sits on its own at the right.");
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
	UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
	UIListContentConfiguration *c = UIListContentConfiguration.cellConfiguration;
	UIButton *b = _rows[ip.section][ip.row];
	c.text = b.accessibilityLabel;
	c.image = [b imageForState:UIControlStateNormal];
	cell.contentConfiguration = c;
	return cell;
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)tv editingStyleForRowAtIndexPath:(NSIndexPath *)ip {
	if (ip.section) return UITableViewCellEditingStyleInsert;
	return _rows[0].count > 1 ? UITableViewCellEditingStyleDelete : UITableViewCellEditingStyleNone;
}

- (NSString *)tableView:(UITableView *)tv titleForDeleteConfirmationButtonForRowAtIndexPath:(NSIndexPath *)ip { return LTL(@"Hide"); }

- (void)tableView:(UITableView *)tv commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)ip {
	NSInteger to = !ip.section;
	UIButton *b = _rows[ip.section][ip.row];
	[_rows[ip.section] removeObjectAtIndex:ip.row];
	[_rows[to] addObject:b];
	[tv moveRowAtIndexPath:ip toIndexPath:[NSIndexPath indexPathForRow:_rows[to].count - 1 inSection:to]];
	[self save];
	dispatch_async(dispatch_get_main_queue(), ^{ [tv reloadData]; });
}

- (NSIndexPath *)tableView:(UITableView *)tv targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath *)from toProposedIndexPath:(NSIndexPath *)to {
	return from.section == 0 && to.section == 1 && _rows[0].count < 2 ? from : to;
}

- (void)tableView:(UITableView *)tv moveRowAtIndexPath:(NSIndexPath *)from toIndexPath:(NSIndexPath *)to {
	UIButton *b = _rows[from.section][from.row];
	[_rows[from.section] removeObjectAtIndex:from.row];
	[_rows[to.section] insertObject:b atIndex:to.row];
	[self save];
	dispatch_async(dispatch_get_main_queue(), ^{ [tv reloadData]; });
}
@end

@interface LTSettings : NSObject
@end
@implementation LTSettings
+ (NSArray *)ttSections {
	void (^apply)(id) = ^(id v) { [gTabs reload]; };
	NSMutableArray *tints = [NSMutableArray array];
	for (NSArray *t in LTTints()) [tints addObject:@[ t[0], t[1] ]];
	return @[
		@{ @"items": @[ @{ @"type": @"choice", @"key": kLayout, @"default": @2, @"title": LTL(@"Layout"),
		                   @"options": @[
			                   @[ @3, LTL(@"3"), LTL(@"Tab bar, search and player apart") ],
			                   @[ @2, LTL(@"2"), LTL(@"Search at the right end of the tab bar") ],
		                   ],
		                   @"set": ^(id v) {
			                   gLayout = [v integerValue] == 2 ? 2 : 3;
			                   [gTabs reload];
		                   } },
		                @{ @"type": @"page", @"title": LTL(@"Tab Order"), @"page": ^UIViewController *{ return [LTOrderPage new]; } } ] },
		@{ @"header": LTL(@"Look"),
		   @"items": @[
			   @{ @"type": @"switch", @"key": kLabels, @"default": @YES, @"title": LTL(@"Tab names"), @"set": apply },
			   @{ @"type": @"choice", @"key": kTint, @"default": @"", @"title": LTL(@"Selected tab color"), @"options": tints, @"set": apply },
			   @{ @"type": @"switch", @"key": kFold, @"default": @YES, @"title": LTL(@"Shrink while scrolling"),
			      @"set": ^(id v) {
				      gFold = [v boolValue];
				      [gTabs applyFold];
			      } },
		   ] },
	];
}
@end

#pragma mark - Hooks

static void (*orig_glassLayout)(UIViewController *, SEL);
static void hook_glassLayout(UIViewController *self, SEL _cmd) {
	orig_glassLayout(self, _cmd);
	static char kTabs;
	LTTabs *t = objc_getAssociatedObject(self, &kTabs);
	if (!t) {
		gTabs = t = [[LTTabs alloc] initWithGlass:self];
		objc_setAssociatedObject(self, &kTabs, t, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	}
	[t sync];
}

static void (*orig_tabLayout)(UIView *, SEL);
static void hook_tabLayout(UIView *self, SEL _cmd) {
	orig_tabLayout(self, _cmd);
	[gTabs syncTabs];
}

static void (*orig_setBounds)(UIScrollView *, SEL, CGRect);
static void hook_setBounds(UIScrollView *self, SEL _cmd, CGRect bounds) {
	if (!gFold) {
		orig_setBounds(self, _cmd, bounds);
		return;
	}
	CGPoint offset = bounds.origin;
	BOOL moved = fabs(self.bounds.origin.y - offset.y) > 0.01;
	orig_setBounds(self, _cmd, bounds);
	if (!moved) return;
	if (!(self.dragging || self.tracking || self.decelerating)) return;
	if (self.contentSize.height <= self.bounds.size.height + 1) return;
	for (UIView *v = self; v; v = v.superview)
		if ([v isKindOfClass:LTPass.class]) return;
	static CGFloat lastY, run;
	if (self != gScroll) {
		gScroll = self;
		lastY = offset.y;
		run = 0;
		return;
	}
	CGFloat dy = offset.y - lastY;
	lastY = offset.y;
	run = dy * run < 0 ? dy : run + dy;
	if (offset.y <= -self.adjustedContentInset.top + 1 || run < -kUp) [gTabs minimize:NO];
	else if (run > kDown) [gTabs minimize:YES];
}

__attribute__((constructor)) static void LTInit(void) {
	if (NSClassFromString(@"TTCore") && ![NSUserDefaults.standardUserDefaults boolForKey:@"tt.TidalLiquidTab.enabled"]) {
		LTLog(@"turned off in TidalCore's settings");
		return;
	}
	if (!NSClassFromString(@"UITabAccessory")) {
		LTLog(@"iOS < 26, not loading");
		return;
	}
	gFold = [LTPref(kFold, @YES) boolValue];
	gLayout = [LTPref(kLayout, @2) integerValue] == 3 ? 3 : 2;
	if (gLayout != [LTPref(kLayout, @2) integerValue]) [NSUserDefaults.standardUserDefaults removeObjectForKey:kLayout];
	Class glass = objc_getClass("_TtC4WiMP15GlassTabBarView"), tabs = objc_getClass("_TtC4WiMP16CustomTabBarView");
	if (!glass || !tabs) { LTLog(@"TIDAL classes missing (glass %@, tabs %@)", glass, tabs); return; }
	LTHook(glass, @selector(viewDidLayoutSubviews), (IMP)hook_glassLayout, (IMP *)&orig_glassLayout);
	LTHook(tabs, @selector(layoutSubviews), (IMP)hook_tabLayout, (IMP *)&orig_tabLayout);
	LTHook(UIScrollView.class, @selector(setBounds:), (IMP)hook_setBounds, (IMP *)&orig_setBounds);
	LTLog(@"loaded");
}
