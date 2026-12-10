#import "RL.h"

static NSString *RLJoin(NSArray<RLSyl *> *syls) {
	return [[[syls valueForKey:@"text"] componentsJoinedByString:@""] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static void RLAppend(NSMutableAttributedString *out, NSString *text, UIFont *font, UIColor *color, NSTextAlignment align, CGFloat after) {
	NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
	p.alignment = align;
	p.paragraphSpacing = after;
	[out appendAttributedString:[[NSAttributedString alloc] initWithString:text attributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: color, NSParagraphStyleAttributeName: p }]];
}

static NSAttributedString *RLLyricsText(NSArray<RLLine *> *lines) {
	NSMutableAttributedString *out = [NSMutableAttributedString new];
	for (RLLine *l in lines) {
		NSTextAlignment align = l.right ? NSTextAlignmentRight : NSTextAlignmentLeft;
		NSString *bg = RLJoin(l.bg);
		RLAppend(out, [RLJoin(l.main) stringByAppendingString:@"\n"], [UIFont systemFontOfSize:17], UIColor.labelColor, align, bg.length ? 2 : 12);
		if (bg.length) RLAppend(out, [bg stringByAppendingString:@"\n"], [UIFont systemFontOfSize:14], UIColor.secondaryLabelColor, align, 12);
	}
	return out;
}

static NSAttributedString *RLTrText(NSArray<RLLine *> *lines, NSArray<NSArray *> *items) {
	NSMutableAttributedString *out = [NSMutableAttributedString new];
	for (NSUInteger i = 0; i < lines.count; i++) {
		if (!lines[i].key.length) continue;
		RLAppend(out, [RLJoin(lines[i].main) stringByAppendingString:@"\n"], [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold], UIColor.labelColor, NSTextAlignmentLeft, 4);
		for (NSArray *it in items) {
			id t = i < [it[1] count] ? it[1][i] : NSNull.null;
			if (t == NSNull.null) continue;
			RLAppend(out, [it[0] stringByAppendingString:@"  "], [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold], UIColor.tintColor, NSTextAlignmentLeft, 0);
			RLAppend(out, [t stringByAppendingString:@"\n"], [UIFont systemFontOfSize:15], UIColor.secondaryLabelColor, NSTextAlignmentLeft, 3);
		}
		RLAppend(out, @"\n", [UIFont systemFontOfSize:6], UIColor.labelColor, NSTextAlignmentLeft, 0);
	}
	return out;
}

static UITextView *RLReader(NSAttributedString *text) {
	UITextView *v = [UITextView new];
	v.editable = NO;
	v.backgroundColor = UIColor.clearColor;
	v.textContainerInset = UIEdgeInsetsMake(8, 0, 32, 0);
	v.textContainer.lineFragmentPadding = 0;
	v.attributedText = text;
	return v;
}

@interface RLCompareVC : UIViewController <UIScrollViewDelegate>
@property (nonatomic, copy) dispatch_block_t picked;
@end

@implementation RLCompareVC {
	UISegmentedControl *_mode;
	UIView *_body;
	UIScrollView *_pages;
	UIPageControl *_dots;
	NSMutableArray<UIButton *> *_uses;
	NSArray<NSDictionary *> *_items;
	NSString *_inUse;
	UIView *_done[2];
}

- (void)viewDidLoad {
	[super viewDidLoad];
	if (@available(iOS 26.0, *)) self.view.backgroundColor = nil;
	else self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
	_mode = [[UISegmentedControl alloc] initWithItems:@[ RLL(@"Lyrics"), RLL(@"Translation") ]];
	_mode.selectedSegmentIndex = 0;
	[_mode.widthAnchor constraintGreaterThanOrEqualToConstant:180].active = YES;
	__weak typeof(self) weakSelf = self;
	[_mode addAction:[UIAction actionWithHandler:^(UIAction *a) { [weakSelf load]; }] forControlEvents:UIControlEventValueChanged];
	self.navigationItem.titleView = _mode;
	[self load];
}

- (void)show:(UIView *)v {
	[_body removeFromSuperview];
	_body = v;
	v.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:v];
	[NSLayoutConstraint activateConstraints:@[
		[v.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
		[v.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
		[v.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
		[v.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
	]];
}

- (UIView *)centered:(UIView *)inner {
	UIView *box = [UIView new];
	inner.translatesAutoresizingMaskIntoConstraints = NO;
	[box addSubview:inner];
	[inner.centerXAnchor constraintEqualToAnchor:box.centerXAnchor].active = YES;
	[inner.centerYAnchor constraintEqualToAnchor:box.centerYAnchor constant:-40].active = YES;
	return box;
}

- (UIView *)note:(NSString *)text {
	UILabel *l = [UILabel new];
	l.text = text;
	l.textColor = UIColor.labelColor;
	return [self centered:l];
}

- (void)load {
	if (_done[_mode.selectedSegmentIndex]) { [self show:_done[_mode.selectedSegmentIndex]]; return; }
	UIActivityIndicatorView *spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
	[spin startAnimating];
	[self show:[self centered:spin]];
	NSInteger mode = _mode.selectedSegmentIndex;
	NSString *song = RLStore.shared.title, *by = RLStore.shared.artist;
	NSArray<RLLine *> *lines = RLStore.shared.lines;
	__weak typeof(self) weakSelf = self;
	if (mode == 0) RLCompareLyrics(song, by, ^(NSArray<NSDictionary *> *items) {
		RLCompareVC *s = weakSelf;
		if (!s || s->_mode.selectedSegmentIndex != mode) return;
		[s showLyrics:items];
		s->_done[0] = s->_body;
	});
	else RLTrCompare(lines, song, by, RLTrLang(), ^(NSArray<NSArray *> *items) {
		RLCompareVC *s = weakSelf;
		if (!s || s->_mode.selectedSegmentIndex != mode) return;
		if (!items.count) [s show:[s note:RLL(@"No translations")]];
		else {
			UITextView *v = RLReader(RLTrText(lines, items));
			v.textContainerInset = UIEdgeInsetsMake(12, 22, 32, 22);
			[s show:v];
		}
		s->_done[1] = s->_body;
	});
}

- (void)showLyrics:(NSArray<NSDictionary *> *)items {
	_items = items;
	if (!items.count) { [self show:[self note:RLL(@"No lyrics")]]; return; }
	NSString *now = RLSourceName(RLStore.shared.lines);
	_inUse = nil;
	for (NSDictionary *it in items)
		if ([it[@"label"] isEqualToString:now]) _inUse = it[@"source"];
	_uses = [NSMutableArray array];
	_pages = [UIScrollView new];
	_pages.pagingEnabled = YES;
	_pages.showsHorizontalScrollIndicator = NO;
	_pages.delegate = self;
	UIStackView *row = [UIStackView new];
	row.translatesAutoresizingMaskIntoConstraints = NO;
	[_pages addSubview:row];
	[NSLayoutConstraint activateConstraints:@[
		[row.topAnchor constraintEqualToAnchor:_pages.contentLayoutGuide.topAnchor],
		[row.bottomAnchor constraintEqualToAnchor:_pages.contentLayoutGuide.bottomAnchor],
		[row.leadingAnchor constraintEqualToAnchor:_pages.contentLayoutGuide.leadingAnchor],
		[row.trailingAnchor constraintEqualToAnchor:_pages.contentLayoutGuide.trailingAnchor],
		[row.heightAnchor constraintEqualToAnchor:_pages.frameLayoutGuide.heightAnchor],
	]];
	for (NSDictionary *it in items) {
		UIView *page = [self page:it];
		[row addArrangedSubview:page];
		[page.widthAnchor constraintEqualToAnchor:_pages.frameLayoutGuide.widthAnchor].active = YES;
	}
	_dots = [UIPageControl new];
	_dots.numberOfPages = (NSInteger)items.count;
	_dots.hidesForSinglePage = YES;
	_dots.currentPageIndicatorTintColor = UIColor.labelColor;
	_dots.pageIndicatorTintColor = UIColor.tertiaryLabelColor;
	__weak typeof(self) weakSelf = self;
	[_dots addAction:[UIAction actionWithHandler:^(UIAction *a) {
		RLCompareVC *s = weakSelf;
		[s->_pages setContentOffset:CGPointMake(s->_dots.currentPage * s->_pages.bounds.size.width, 0) animated:YES];
	}] forControlEvents:UIControlEventValueChanged];
	UIStackView *box = [[UIStackView alloc] initWithArrangedSubviews:@[ _dots, _pages ]];
	box.axis = UILayoutConstraintAxisVertical;
	[self show:box];
}

- (UIView *)page:(NSDictionary *)it {
	UILabel *name = [UILabel new];
	name.text = it[@"label"];
	name.font = [UIFont systemFontOfSize:20 weight:UIFontWeightBold];
	UILabel *tags = [UILabel new];
	tags.text = [it[@"tags"] componentsJoinedByString:@", "];
	tags.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
	tags.textColor = UIColor.labelColor;
	tags.numberOfLines = 0;
	UIStackView *info = [[UIStackView alloc] initWithArrangedSubviews:@[ name, tags ]];
	info.axis = UILayoutConstraintAxisVertical;
	info.spacing = 4;
	__weak typeof(self) weakSelf = self;
	NSString *source = it[@"source"];
	UIButton *use = [UIButton buttonWithConfiguration:[UIButtonConfiguration grayButtonConfiguration] primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
		RLCompareVC *s = weakSelf;
		if (!s) return;
		RLPick(RLStore.shared.title, RLStore.shared.artist, source);
		[RLStore.shared refresh];
		s->_inUse = source;
		s->_done[1] = nil;
		[s updateUses];
		if (s.picked) s.picked();
	}]];
	use.tag = (NSInteger)[_items indexOfObject:it];
	[use setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
	[use setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
	[_uses addObject:use];
	[self updateUses];
	UIStackView *head = [[UIStackView alloc] initWithArrangedSubviews:@[ info, use ]];
	head.alignment = UIStackViewAlignmentCenter;
	head.spacing = 12;
	UIStackView *page = [[UIStackView alloc] initWithArrangedSubviews:@[ head, RLReader(RLLyricsText(it[@"lines"])) ]];
	page.axis = UILayoutConstraintAxisVertical;
	page.spacing = 16;
	page.layoutMargins = UIEdgeInsetsMake(16, 22, 0, 22);
	page.layoutMarginsRelativeArrangement = YES;
	return page;
}

- (void)updateUses {
	for (UIButton *b in _uses) {
		BOOL on = [_items[(NSUInteger)b.tag][@"source"] isEqualToString:_inUse];
		UIButtonConfiguration *c = on ? [UIButtonConfiguration grayButtonConfiguration] : [UIButtonConfiguration tintedButtonConfiguration];
		c.title = on ? RLL(@"In Use") : RLL(@"Use");
		c.image = on ? [UIImage systemImageNamed:@"checkmark"] : nil;
		c.imagePadding = 4;
		c.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold];
		if (on) c.baseForegroundColor = UIColor.labelColor;
		b.configuration = c;
		b.userInteractionEnabled = !on;
		b.accessibilityTraits = on ? UIAccessibilityTraitButton | UIAccessibilityTraitSelected : UIAccessibilityTraitButton;
	}
}

- (void)scrollViewDidScroll:(UIScrollView *)s {
	if (s == _pages && s.bounds.size.width > 0) _dots.currentPage = lround(s.contentOffset.x / s.bounds.size.width);
}
@end

UIViewController *RLComparePage(dispatch_block_t picked) {
	RLCompareVC *vc = [RLCompareVC new];
	vc.picked = picked;
	return vc;
}
