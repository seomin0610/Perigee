#import "RL.h"
#import <CoreText/CoreText.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString *const kRoles[] = { @"Main", @"Bg", @"Tr" };
static NSMutableArray<NSString *> *gImported;
static NSMutableDictionary<NSString *, NSMutableArray<NSURL *> *> *gFiles;
static NSMutableDictionary<NSString *, UIFontDescriptor *> *gFaces;
static NSMutableDictionary<NSString *, NSArray<UIFontDescriptor *> *> *gFaceLists;

static NSURL *RLFontDir(void) {
	return [[NSFileManager.defaultManager URLsForDirectory:NSLibraryDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"PerigeeFonts"];
}

static NSString *RLRegisterFont(NSURL *url) {
	NSArray *ds = CFBridgingRelease(CTFontManagerCreateFontDescriptorsFromURL((__bridge CFURLRef)url));
	if (!ds.count) return nil;
	CTFontManagerRegisterFontsForURL((__bridge CFURLRef)url, kCTFontManagerScopeProcess, NULL);
	NSString *first;
	for (id d in ds) {
		NSString *fam = CFBridgingRelease(CTFontDescriptorCopyAttribute((__bridge CTFontDescriptorRef)d, kCTFontFamilyNameAttribute));
		if (!fam) continue;
		first = first ?: fam;
		if (!gFiles[fam]) {
			gFiles[fam] = [NSMutableArray array];
			[gImported addObject:fam];
		}
		if (![gFiles[fam] containsObject:url]) [gFiles[fam] addObject:url];
	}
	return first;
}

static void RLScanFonts(void) {
	gImported = [NSMutableArray array];
	gFiles = [NSMutableDictionary dictionary];
	gFaces = [NSMutableDictionary dictionary];
	gFaceLists = [NSMutableDictionary dictionary];
	for (NSURL *u in [NSFileManager.defaultManager contentsOfDirectoryAtURL:RLFontDir() includingPropertiesForKeys:nil options:0 error:nil]) RLRegisterFont(u);
}

static NSArray<NSString *> *RLImportedFonts(void) {
	if (!gImported) RLScanFonts();
	return gImported;
}

static NSArray<NSString *> *RLBuiltIn(void) {
	NSMutableArray *a = [NSMutableArray array];
	for (NSString *f in @[ @"Square Sans Display", @"Square Sans Text", @"Cash Sans" ])
		if ([UIFont fontNamesForFamilyName:f].count) [a addObject:f];
	return a;
}

static NSArray<NSString *> *RLUserFonts(void) {
	NSMutableOrderedSet *s = [NSMutableOrderedSet orderedSetWithArray:RLImportedFonts()];
	[s addObjectsFromArray:[RLDefaults arrayForKey:@"rl.fontList"] ?: @[]];
	[s minusSet:[NSSet setWithArray:RLBuiltIn()]];
	return [s.array sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
}

static CGFloat RLW(UIFontDescriptor *d) {
	return [[d objectForKey:UIFontDescriptorTraitsAttribute][UIFontWeightTrait] doubleValue];
}

static NSArray<UIFontDescriptor *> *RLFaces(NSString *fam) {
	RLImportedFonts();
	if (gFaceLists[fam]) return gFaceLists[fam];
	NSArray *all = [[UIFontDescriptor fontDescriptorWithFontAttributes:@{ UIFontDescriptorFamilyAttribute: fam }] matchingFontDescriptorsWithMandatoryKeys:[NSSet setWithObject:UIFontDescriptorFamilyAttribute]];
	NSArray *upright = [all filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(UIFontDescriptor *d, id b) { return !(d.symbolicTraits & UIFontDescriptorTraitItalic); }]];
	return gFaceLists[fam] = [upright.count ? upright : all sortedArrayUsingComparator:^NSComparisonResult(UIFontDescriptor *a, UIFontDescriptor *b) { return [@(RLW(a)) compare:@(RLW(b))]; }];
}

static UIFontDescriptor *RLNearest(NSString *fam, CGFloat w) {
	RLImportedFonts();
	NSString *k = [NSString stringWithFormat:@"%@|%.3f", fam, w];
	UIFontDescriptor *best = gFaces[k];
	if (best) return best;
	CGFloat gap = CGFLOAT_MAX;
	for (UIFontDescriptor *d in RLFaces(fam))
		if (fabs(RLW(d) - w) < gap) { gap = fabs(RLW(d) - w); best = d; }
	if (best) gFaces[k] = best;
	return best;
}

static UIFontWeight RLDefWeight(RLFontRole r) {
	return r == RLFontMain ? UIFontWeightBold : r == RLFontCredit ? UIFontWeightRegular : UIFontWeightSemibold;
}

static NSString *RLStored(RLFontRole r) {
	return [RLDefaults stringForKey:[@"rl.font" stringByAppendingString:kRoles[r]]];
}

static NSString *RLFamily(RLFontRole r) {
	if (r == RLFontCredit) r = RLFontMain;
	NSString *f = RLStored(r);
	if (!f && r != RLFontMain) f = RLStored(RLFontMain);
	return f.length ? f : nil;
}

static CGFloat RLWeight(RLFontRole r) {
	return r == RLFontCredit ? UIFontWeightRegular : RLNum([@"fontWeight" stringByAppendingString:kRoles[r]], RLDefWeight(r));
}

UIFont *RLLyricFont(RLFontRole r, CGFloat size) {
	NSString *fam = RLFamily(r);
	UIFontDescriptor *d = fam ? RLNearest(fam, RLWeight(r)) : nil;
	if (d) return [UIFont fontWithDescriptor:d size:size];
	NSString *name = r == RLFontMain ? @"SquareSansDisplay-Bold" : r == RLFontCredit ? @"SquareSansText-Regular" : @"SquareSansText-SemiBold";
	return [UIFont fontWithName:name size:size] ?: [UIFont systemFontOfSize:size weight:RLDefWeight(r)];
}

NSString *RLFontName(RLFontRole r) {
	return RLFamily(r) ?: RLL(@"TIDAL Default", @"TIDAL 기본");
}

static void RLFontsChanged(void) {
	[gFaces removeAllObjects];
	[gFaceLists removeAllObjects];
	RLSettingsChanged(@"font");
	[NSNotificationCenter.defaultCenter postNotificationName:@"TTSettingsChanged" object:nil];
}

static void RLDeleteFont(NSString *fam) {
	for (NSURL *u in gFiles[fam]) {
		CTFontManagerUnregisterFontsForURL((__bridge CFURLRef)u, kCTFontManagerScopeProcess, NULL);
		[NSFileManager.defaultManager removeItemAtURL:u error:nil];
	}
	NSMutableArray *list = [[RLDefaults arrayForKey:@"rl.fontList"] mutableCopy];
	[list removeObject:fam];
	RLSet(@"fontList", list);
	for (int r = 0; r < 3; r++)
		if ([RLStored(r) isEqualToString:fam]) [RLDefaults removeObjectForKey:[@"rl.font" stringByAppendingString:kRoles[r]]];
	RLScanFonts();
	RLLog(@"font removed: %@", fam);
	RLFontsChanged();
}

typedef NS_ENUM(NSInteger, RLFontSection) { RLSecPreview, RLSecRole, RLSecList, RLSecLook, RLSecAdd, RLSecReset, RLSecCount };

// TIDAL's own slider thumb comes in through UIAppearance, drop it for the system iOS 26 one
@interface RLSystemSlider : UISlider
@end
@implementation RLSystemSlider
- (void)didMoveToWindow {
	[super didMoveToWindow];
	[self setThumbImage:nil forState:UIControlStateNormal];
	[self setThumbImage:nil forState:UIControlStateHighlighted];
	self.thumbTintColor = nil;
}
@end

@interface RLFontPageVC : UITableViewController <UIFontPickerViewControllerDelegate, UIDocumentPickerDelegate>
@end

@implementation RLFontPageVC {
	RLFontRole _role;
	NSArray *_fonts;
	NSArray<NSString *> *_builtIn, *_user;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = RLL(@"Fonts", @"폰트");
	__weak typeof(self) ws = self;
	if (self.navigationController.viewControllers.firstObject == self)
		self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
			[ws dismissViewControllerAnimated:YES completion:nil];
		}]];
	self.tableView.backgroundColor = UIColor.systemGroupedBackgroundColor;
	[self reload];
}

- (void)tableView:(UITableView *)tv willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)ip {
	UIBackgroundConfiguration *b = UIBackgroundConfiguration.listGroupedCellConfiguration;
	b.backgroundColor = ip.section == RLSecPreview ? [UIColor colorWithWhite:0.07 alpha:1] : UIColor.secondarySystemGroupedBackgroundColor;
	cell.backgroundConfiguration = b;
}

- (void)reload {
	[self listFonts];
	[self.tableView reloadData];
}

- (void)roleChanged {
	[self listFonts];
	[self.tableView reloadRowsAtIndexPaths:@[ [NSIndexPath indexPathForRow:1 inSection:RLSecRole] ] withRowAnimation:UITableViewRowAnimationNone];
	[self.tableView reloadSections:[NSIndexSet indexSetWithIndex:RLSecList] withRowAnimation:UITableViewRowAnimationFade];
}

- (void)listFonts {
	_builtIn = RLBuiltIn();
	_user = RLUserFonts();
	NSMutableArray *f = [NSMutableArray array];
	if (_role != RLFontMain) [f addObject:NSNull.null];
	[f addObject:@""];
	[f addObjectsFromArray:_builtIn];
	[f addObjectsFromArray:_user];
	_fonts = f;
}

- (void)changed {
	RLFontsChanged();
	[self reload];
}

- (void)use:(id)entry {
	NSString *key = [@"rl.font" stringByAppendingString:kRoles[_role]];
	if (entry == NSNull.null || (_role == RLFontMain && ![entry length])) [RLDefaults removeObjectForKey:key];
	else [RLDefaults setObject:entry forKey:key];
	[self changed];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return RLSecCount; }

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s {
	switch (s) {
		case RLSecRole: return 2;
		case RLSecList: return _fonts.count;
		case RLSecLook: return 3;
		case RLSecAdd: return 2;
		default: return 1;
	}
}

- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s {
	switch (s) {
		case RLSecPreview: return RLL(@"Preview", @"미리보기");
		case RLSecRole: return RLL(@"Apply To", @"적용할 곳");
		case RLSecList: return RLL(@"Font", @"글꼴");
		case RLSecLook: return RLL(@"All Lyrics", @"가사 전체");
		default: return nil;
	}
}

- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s {
	if (s == RLSecList && _user.count) return RLL(@"Swipe left on a font to remove it.", @"글꼴을 왼쪽으로 밀면 삭제돼요.");
	if (s == RLSecAdd) return RLL(@"TTF, OTF and TTC files from Files or iCloud. Pick several at once; weights of one font are grouped together. Fonts without Korean fall back to the system font for Korean text.", @"파일 앱이나 iCloud의 TTF, OTF, TTC 파일. 여러 개를 한 번에 고를 수 있고, 같은 글꼴의 굵기별 파일은 하나로 묶여요. 한글이 없는 글꼴이면 한글은 시스템 글꼴로 보여요.");
	return nil;
}

- (UILabel *)label:(NSString *)s font:(UIFont *)f alpha:(CGFloat)alpha glow:(BOOL)glow {
	UILabel *l = [UILabel new];
	l.numberOfLines = 0;
	l.attributedText = [[NSAttributedString alloc] initWithString:s attributes:@{ NSFontAttributeName: f, NSKernAttributeName: @(RLNum(@"kern", -0.02) * f.pointSize), NSForegroundColorAttributeName: [UIColor colorWithWhite:1 alpha:alpha] }];
	if (glow) {
		l.layer.shadowColor = UIColor.whiteColor.CGColor;
		l.layer.shadowOffset = CGSizeZero;
		l.layer.shadowRadius = f.pointSize * 0.3;
		l.layer.shadowOpacity = RLNum(@"glow", 0.6) * 0.8;
	}
	return l;
}

static NSString *RLText(NSArray<RLSyl *> *syls) {
	return [[[syls valueForKey:@"text"] componentsJoinedByString:@""] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}

- (UITableViewCell *)previewCell {
	NSArray<RLLine *> *lines = RLStore.shared.lines;
	double now = RLStore.shared.now;
	NSInteger i = -1;
	for (NSInteger j = 0; j < (NSInteger)lines.count; j++)
		if (RLText(lines[j].main).length && (i < 0 || lines[j].start <= now)) i = j;
	RLLine *line = i >= 0 ? lines[i] : nil, *next = i >= 0 && i + 1 < (NSInteger)lines.count ? lines[i + 1] : nil;
	NSString *main = line ? RLText(line.main) : RLL(@"Lyrics look like this", @"가사는 이렇게 보여요 Lyrics");
	NSString *bg = line.bg.count ? RLText(line.bg) : @"(ooh, yeah)";
	NSArray *trSyls = line ? RLTrFor(line) : nil;
	NSString *tr = trSyls.count ? RLText(trSyls) : RLL(@"Translation shows here", @"번역은 여기에 보여요");
	NSString *after = next ? RLText(next.main) : RLL(@"Next line", @"다음 줄");

	CGFloat size = 24 * RLNum(@"fontScale", 1.14);
	UIStackView *st = [UIStackView new];
	st.axis = UILayoutConstraintAxisVertical;
	st.alignment = UIStackViewAlignmentLeading;
	st.spacing = round(size * 0.15);
	st.translatesAutoresizingMaskIntoConstraints = NO;
	UILabel *mainL = [self label:main font:RLLyricFont(RLFontMain, size) alpha:1 glow:YES];
	UILabel *bgL = [self label:bg font:RLLyricFont(RLFontBg, size * 0.55) alpha:0.7 glow:NO];
	UILabel *trL = [self label:tr font:RLLyricFont(RLFontTr, size * 0.6) alpha:0.6 glow:NO];
	BOOL above = RLNum(@"trPos", 0) > 0;
	for (UILabel *l in above ? @[ trL, mainL, bgL ] : @[ mainL, bgL, trL ]) [st addArrangedSubview:l];
	[st setCustomSpacing:round(24 * 1.145 * RLNum(@"lineGap", 1)) afterView:above ? bgL : trL];
	[st addArrangedSubview:[self label:after font:RLLyricFont(RLFontMain, size) alpha:0.35 glow:NO]];

	UITableViewCell *cell = [UITableViewCell new];
	cell.selectionStyle = UITableViewCellSelectionStyleNone;
	[cell.contentView addSubview:st];
	[NSLayoutConstraint activateConstraints:@[
		[st.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:22],
		[st.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-22],
		[st.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:18],
		[st.trailingAnchor constraintLessThanOrEqualToAnchor:cell.contentView.trailingAnchor constant:-18],
	]];
	return cell;
}

- (UITableViewCell *)menuCell:(NSString *)title value:(NSString *)value items:(NSArray<UIMenuElement *> *)items enabled:(BOOL)on {
	UITableViewCell *cell = [UITableViewCell new];
	cell.selectionStyle = UITableViewCellSelectionStyleNone;
	UIListContentConfiguration *c = UIListContentConfiguration.valueCellConfiguration;
	c.text = title;
	cell.contentConfiguration = c;
	UIButtonConfiguration *bc = UIButtonConfiguration.plainButtonConfiguration;
	bc.title = value;
	if (@available(iOS 16, *)) bc.indicator = UIButtonConfigurationIndicatorPopup;
	bc.contentInsets = NSDirectionalEdgeInsetsMake(6, 6, 6, 0);
	UIButton *b = [UIButton buttonWithConfiguration:bc primaryAction:nil];
	b.menu = [UIMenu menuWithChildren:items];
	b.showsMenuAsPrimaryAction = YES;
	b.enabled = on;
	b.tintColor = UIColor.secondaryLabelColor;
	[b sizeToFit];
	cell.accessoryView = b;
	return cell;
}

- (UITableViewCell *)slider:(NSString *)key title:(NSString *)title def:(double)def min:(double)min max:(double)max neutral:(double)neutral icons:(NSArray<NSString *> *)icons name:(NSString * (^)(double))name {
	double cur = RLNum(key, def);
	UITableViewCell *cell = [UITableViewCell new];
	cell.selectionStyle = UITableViewCellSelectionStyleNone;
	UILabel *label = [UILabel new], *value = [UILabel new];
	for (UILabel *l in @[ label, value ]) {
		l.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
		l.adjustsFontForContentSizeCategory = YES;
	}
	label.text = title;
	value.text = name(cur);
	value.textColor = UIColor.secondaryLabelColor;
	[value setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
	UISlider *sl = [RLSystemSlider new];
	sl.minimumValue = min;
	sl.maximumValue = max;
	sl.value = cur;
	sl.accessibilityLabel = title;
	sl.accessibilityValue = value.text;
	sl.minimumValueImage = [[UIImage systemImageNamed:icons[0]] imageWithTintColor:UIColor.secondaryLabelColor renderingMode:UIImageRenderingModeAlwaysOriginal];
	sl.maximumValueImage = [[UIImage systemImageNamed:icons[1]] imageWithTintColor:UIColor.secondaryLabelColor renderingMode:UIImageRenderingModeAlwaysOriginal];
	if (@available(iOS 26, *)) {
		UISliderTrackConfiguration *t = [UISliderTrackConfiguration configurationWithTicks:@[]];
		t.allowsTickValuesOnly = NO;
		t.neutralValue = (neutral - min) / (max - min);
		sl.trackConfiguration = t;
	}
	UILayoutGuide *g = cell.contentView.layoutMarginsGuide;
	for (UIView *v in @[ label, value, sl ]) {
		v.translatesAutoresizingMaskIntoConstraints = NO;
		[cell.contentView addSubview:v];
	}
	[NSLayoutConstraint activateConstraints:@[
		[label.topAnchor constraintEqualToAnchor:g.topAnchor],
		[label.leadingAnchor constraintEqualToAnchor:g.leadingAnchor],
		[value.firstBaselineAnchor constraintEqualToAnchor:label.firstBaselineAnchor],
		[value.leadingAnchor constraintGreaterThanOrEqualToAnchor:label.trailingAnchor constant:8],
		[value.trailingAnchor constraintEqualToAnchor:g.trailingAnchor],
		[sl.topAnchor constraintEqualToAnchor:label.bottomAnchor constant:8],
		[sl.leadingAnchor constraintEqualToAnchor:g.leadingAnchor],
		[sl.trailingAnchor constraintEqualToAnchor:g.trailingAnchor],
		[sl.bottomAnchor constraintEqualToAnchor:g.bottomAnchor],
	]];
	__weak typeof(self) ws = self;
	__weak UILabel *wv = value;
	void (^change)(UISlider *, BOOL) = ^(UISlider *x, BOOL save) {
		double v = round(x.value * 100) / 100;
		wv.text = x.accessibilityValue = name(v);
		if (!save) return;
		RLSet(key, @(v));
		[ws changed];
	};
	[sl addAction:[UIAction actionWithHandler:^(UIAction *a) {
		UISlider *x = (UISlider *)a.sender;
		change(x, !x.tracking);
	}] forControlEvents:UIControlEventValueChanged];
	[sl addAction:[UIAction actionWithHandler:^(UIAction *a) { change((UISlider *)a.sender, YES); }] forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
	return cell;
}

- (UITableViewCell *)weightCell {
	NSString *fam = RLFamily(_role), *key = [@"fontWeight" stringByAppendingString:kRoles[_role]];
	NSString *autoWord = RLL(@"Auto", @"자동");
	if (!fam) return [self menuCell:RLL(@"Weight", @"굵기") value:autoWord items:@[] enabled:NO];
	BOOL set = [RLDefaults objectForKey:[@"rl." stringByAppendingString:key]] != nil;
	UIFontDescriptor *cur = RLNearest(fam, RLWeight(_role)), *def = RLNearest(fam, RLDefWeight(_role));
	__weak typeof(self) ws = self;
	UIAction *a = [UIAction actionWithTitle:autoWord image:nil identifier:nil handler:^(UIAction *x) {
		[RLDefaults removeObjectForKey:[@"rl." stringByAppendingString:key]];
		[ws changed];
	}];
	a.subtitle = [def objectForKey:UIFontDescriptorFaceAttribute];
	a.state = set ? UIMenuElementStateOff : UIMenuElementStateOn;
	NSMutableArray *items = [NSMutableArray arrayWithObject:a];
	for (UIFontDescriptor *d in RLFaces(fam)) {
		UIAction *f = [UIAction actionWithTitle:[d objectForKey:UIFontDescriptorFaceAttribute] ?: d.postscriptName image:nil identifier:nil handler:^(UIAction *x) {
			RLSet(key, @(RLW(d)));
			[ws changed];
		}];
		f.state = set && [d.postscriptName isEqualToString:cur.postscriptName] ? UIMenuElementStateOn : UIMenuElementStateOff;
		[items addObject:f];
	}
	NSString *face = [cur objectForKey:UIFontDescriptorFaceAttribute] ?: @"";
	return [self menuCell:RLL(@"Weight", @"굵기") value:set ? face : [NSString stringWithFormat:@"%@ (%@)", autoWord, face] items:items enabled:YES];
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
	if (ip.section == RLSecPreview) return [self previewCell];
	if (ip.section == RLSecRole && ip.row == 0) {
		UITableViewCell *cell = [UITableViewCell new];
		cell.selectionStyle = UITableViewCellSelectionStyleNone;
		UISegmentedControl *seg = [[UISegmentedControl alloc] initWithItems:@[ RLL(@"Lyrics", @"본문"), RLL(@"Background Vocals", @"배경 보컬"), RLL(@"Translation", @"번역") ]];
		seg.selectedSegmentIndex = _role;
		seg.translatesAutoresizingMaskIntoConstraints = NO;
		__weak typeof(self) ws = self;
		[seg addAction:[UIAction actionWithHandler:^(UIAction *a) {
			typeof(self) ss = ws;
			if (!ss) return;
			ss->_role = ((UISegmentedControl *)a.sender).selectedSegmentIndex;
			[ss roleChanged];
		}] forControlEvents:UIControlEventValueChanged];
		[cell.contentView addSubview:seg];
		[NSLayoutConstraint activateConstraints:@[
			[seg.topAnchor constraintEqualToAnchor:cell.contentView.layoutMarginsGuide.topAnchor],
			[seg.bottomAnchor constraintEqualToAnchor:cell.contentView.layoutMarginsGuide.bottomAnchor],
			[seg.leadingAnchor constraintEqualToAnchor:cell.contentView.layoutMarginsGuide.leadingAnchor],
			[seg.trailingAnchor constraintEqualToAnchor:cell.contentView.layoutMarginsGuide.trailingAnchor],
		]];
		return cell;
	}
	if (ip.section == RLSecRole) return [self weightCell];
	if (ip.section == RLSecLook) {
		NSString *(^pct)(double) = ^NSString *(double v) { return [NSString stringWithFormat:@"%.0f%%", v * 100]; };
		if (ip.row == 0) return [self slider:@"fontScale" title:RLL(@"Size (vs. original)", @"크기 (원본 대비)") def:1.14 min:0.7 max:1.5 neutral:1 icons:@[ @"textformat.size.smaller", @"textformat.size.larger" ] name:pct];
		if (ip.row == 1) return [self slider:@"kern" title:RLL(@"Letter Spacing", @"자간") def:-0.02 min:-0.06 max:0.08 neutral:0 icons:@[ @"arrow.right.and.line.vertical.and.arrow.left", @"arrow.left.and.line.vertical.and.arrow.right" ] name:^NSString *(double v) { return [NSString stringWithFormat:@"%+.0f%%", v * 100]; }];
		return [self slider:@"lineGap" title:RLL(@"Line Spacing", @"줄 간격") def:1 min:0.6 max:1.5 neutral:1 icons:@[ @"arrow.down.and.line.horizontal.and.arrow.up", @"arrow.up.and.line.horizontal.and.arrow.down" ] name:pct];
	}

	UITableViewCell *cell = [UITableViewCell new];
	UIListContentConfiguration *c = UIListContentConfiguration.subtitleCellConfiguration;
	c.secondaryTextProperties.color = UIColor.secondaryLabelColor;
	if (ip.section == RLSecList) {
		id e = _fonts[ip.row];
		NSString *stored = RLStored(_role);
		BOOL on;
		if (e == NSNull.null) {
			c.text = RLL(@"Same as Lyrics", @"본문과 같게");
			c.secondaryText = RLFontName(RLFontMain);
			on = !stored;
		} else if (![e length]) {
			c.text = RLL(@"TIDAL Default", @"TIDAL 기본");
			on = _role == RLFontMain ? !stored.length : [stored isEqualToString:@""];
		} else {
			c.text = e;
			UIFontDescriptor *d = RLNearest(e, UIFontWeightRegular);
			if (d) c.textProperties.font = [UIFont fontWithDescriptor:d size:17];
			NSString *kind = [_builtIn containsObject:e] ? RLL(@"Built into TIDAL", @"TIDAL 내장") : gFiles[e] ? RLL(@"Imported", @"가져온 파일") : RLL(@"System", @"시스템");
			NSUInteger n = RLFaces(e).count;
			c.secondaryText = n ? [NSString stringWithFormat:RLL(@"%@, %lu weight(s)", @"%@, 굵기 %lu개"), kind, (unsigned long)n] : RLL(@"Not available", @"사용할 수 없음");
			on = [stored isEqualToString:e];
		}
		cell.accessoryType = on ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
	} else if (ip.section == RLSecAdd) {
		c = UIListContentConfiguration.cellConfiguration;
		c.text = ip.row ? RLL(@"Add System Font…", @"시스템 글꼴 추가…") : RLL(@"Import Font Files…", @"글꼴 파일 가져오기…");
		c.image = [UIImage systemImageNamed:ip.row ? @"textformat" : @"square.and.arrow.down"];
		c.textProperties.color = self.view.tintColor;
	} else {
		c = UIListContentConfiguration.cellConfiguration;
		c.text = RLL(@"Reset Font Settings", @"폰트 설정 초기화");
		c.textProperties.color = UIColor.systemRedColor;
	}
	cell.contentConfiguration = c;
	return cell;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
	[tv deselectRowAtIndexPath:ip animated:YES];
	if (ip.section == RLSecList) [self use:_fonts[ip.row]];
	else if (ip.section == RLSecAdd && ip.row == 0) {
		UIDocumentPickerViewController *dp = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ UTTypeFont ] asCopy:YES];
		dp.allowsMultipleSelection = YES;
		dp.delegate = self;
		[self presentViewController:dp animated:YES completion:nil];
	} else if (ip.section == RLSecAdd) {
		UIFontPickerViewController *fp = [UIFontPickerViewController new];
		fp.delegate = self;
		[self presentViewController:fp animated:YES completion:nil];
	} else if (ip.section == RLSecReset) {
		UIAlertController *ac = [UIAlertController alertControllerWithTitle:RLL(@"Reset font settings?", @"폰트 설정을 초기화할까요?") message:RLL(@"Imported fonts stay in the list.", @"가져온 글꼴은 목록에 남아요.") preferredStyle:UIAlertControllerStyleAlert];
		[ac addAction:[UIAlertAction actionWithTitle:RLL(@"Cancel", @"취소") style:UIAlertActionStyleCancel handler:nil]];
		__weak typeof(self) ws = self;
		[ac addAction:[UIAlertAction actionWithTitle:RLL(@"Reset", @"초기화") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
			for (NSString *k in @[ @"fontMain", @"fontBg", @"fontTr", @"fontWeightMain", @"fontWeightBg", @"fontWeightTr", @"fontScale", @"kern", @"lineGap" ])
				[RLDefaults removeObjectForKey:[@"rl." stringByAppendingString:k]];
			[ws changed];
		}]];
		[self presentViewController:ac animated:YES completion:nil];
	}
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tv trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)ip {
	if (ip.section != RLSecList || ![_user containsObject:_fonts[ip.row]]) return nil;
	NSString *fam = _fonts[ip.row];
	__weak typeof(self) ws = self;
	UIContextualAction *del = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:RLL(@"Remove", @"삭제") handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)) {
		RLDeleteFont(fam);
		[ws reload];
		done(YES);
	}];
	return [UISwipeActionsConfiguration configurationWithActions:@[ del ]];
}

- (void)fontPickerViewControllerDidPickFont:(UIFontPickerViewController *)vc {
	[vc dismissViewControllerAnimated:YES completion:nil];
	if (!vc.selectedFontDescriptor) return;
	NSString *fam = [UIFont fontWithDescriptor:vc.selectedFontDescriptor size:12].familyName;
	NSMutableArray *list = [[RLDefaults arrayForKey:@"rl.fontList"] mutableCopy] ?: [NSMutableArray array];
	if (![list containsObject:fam]) [list addObject:fam];
	RLSet(@"fontList", list);
	[self use:fam];
}

- (void)documentPicker:(UIDocumentPickerViewController *)dp didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
	RLImportedFonts();
	NSFileManager *fm = NSFileManager.defaultManager;
	[fm createDirectoryAtURL:RLFontDir() withIntermediateDirectories:YES attributes:nil error:nil];
	NSString *first;
	NSUInteger bad = 0;
	for (NSURL *u in urls) {
		NSURL *to = [RLFontDir() URLByAppendingPathComponent:u.lastPathComponent];
		CTFontManagerUnregisterFontsForURL((__bridge CFURLRef)to, kCTFontManagerScopeProcess, NULL);
		[fm removeItemAtURL:to error:nil];
		NSString *fam = [fm moveItemAtURL:u toURL:to error:nil] ? RLRegisterFont(to) : nil;
		if (!fam) {
			[fm removeItemAtURL:to error:nil];
			bad++;
		}
		first = first ?: fam;
	}
	RLLog(@"font import: %lu file(s), %lu unreadable -> %@", (unsigned long)urls.count, (unsigned long)bad, first ?: @"none");
	if (first) [self use:first];
	if (bad) {
		UIAlertController *ac = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:RLL(@"%lu file(s) couldn't be read as fonts.", @"글꼴로 읽을 수 없는 파일 %lu개"), (unsigned long)bad] message:nil preferredStyle:UIAlertControllerStyleAlert];
		[ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
		[self presentViewController:ac animated:YES completion:nil];
	}
}
@end

UIViewController *RLFontPage(void) {
	return [[RLFontPageVC alloc] initWithStyle:UITableViewStyleInsetGrouped];
}
