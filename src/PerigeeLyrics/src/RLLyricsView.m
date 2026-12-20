#import "RL.h"
#import <QuartzCore/QuartzCore.h>
#import <CoreText/CoreText.h>

static const CGFloat kPad = 14;

static NSString *RLTrimEnd(NSString *s) {
	NSRange r = [s rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet.invertedSet options:NSBackwardsSearch];
	return r.location == NSNotFound ? @"" : [s substringToIndex:NSMaxRange(r)];
}

#pragma mark - Line view

@interface RLSlot : NSObject {
@public
	RLSyl *syl;
	NSUInteger at;
	NSString *text;
	CGFloat textWidth, advance;
	CGRect rect;
	CAGradientLayer *wipe;
	CGFloat p, o;
	double ws, we;
	CGFloat a0, a1, inkL, inkR;
}
@end
@implementation RLSlot
@end

@interface RLTextView : UIView
@property (nonatomic, copy) NSArray<RLSlot *> *slots;
@property (nonatomic, copy) NSDictionary *attrs;
@property (nonatomic) CGFloat blur;
@property (nonatomic) CGPoint origin;
@end
@implementation RLTextView
- (void)drawRect:(CGRect)dirty {
	// Blurred lines are drawn as their own shadow: the glyphs land off to the left, outside the clip,
	// and only the shadow (offset back by the same amount) shows. Painting them in clear instead
	// would draw nothing at all -- a shadow comes from the alpha that was drawn.
	CGContextRef ctx = UIGraphicsGetCurrentContext();
	CGFloat shift = 0;
	if (_blur > 0) {
		UIColor *c = _attrs[NSForegroundColorAttributeName] ?: UIColor.whiteColor;
		shift = self.bounds.size.width + 4 * _blur + 20;
		CGContextSaveGState(ctx);
		CGContextClipToRect(ctx, self.bounds);
		CGContextSetShadowWithColor(ctx, CGSizeMake(shift, 0), _blur, c.CGColor);
	}
	for (RLSlot *s in _slots) [s->text drawAtPoint:CGPointMake(s->rect.origin.x - _origin.x - shift, s->rect.origin.y - _origin.y) withAttributes:_attrs];
	if (shift > 0) CGContextRestoreGState(ctx);
}
- (void)setBlur:(CGFloat)blur {
	if (blur == _blur) return;
	_blur = blur;
	if (!self.hidden) [self setNeedsDisplay];
}
@end

static void RLSetWipe(RLSlot *s, CGFloat p) {
	s->wipe.hidden = p <= 0;
	CGFloat f = MIN(0.5, s->wipe.bounds.size.height * 0.4 / MAX(1, s->wipe.bounds.size.width));
	CGFloat edge = -f + p * (1 + f);
	s->wipe.locations = @[ @0, @(MAX(0, MIN(1, edge))), @(MAX(0, MIN(1, edge + f))), @1 ];
}

static void RLSetOn(RLSlot *s, CGFloat o, BOOL animated) {
	if (animated) {
		CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"opacity"];
		a.fromValue = @(s->wipe.presentationLayer ? s->wipe.presentationLayer.opacity : s->wipe.opacity);
		a.toValue = @(o);
		a.duration = 0.15;
		a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
		[s->wipe addAnimation:a forKey:@"on"];
	} else [s->wipe removeAnimationForKey:@"on"];
	s->wipe.opacity = o;
	s->o = o;
}

@interface RLBlock : NSObject
@property (nonatomic, readonly) CGFloat height;
- (instancetype)initWithSyls:(NSArray<RLSyl *> *)syls font:(UIFont *)font width:(CGFloat)width right:(BOOL)right in:(UIView *)box y:(CGFloat)y rise:(NSInteger)rise;
- (void)update:(double)t glow:(CGFloat)glow style:(NSInteger)style;
- (void)move:(double)t on:(BOOL)on;
- (void)setBlur:(CGFloat)blur;
- (void)fadeOut;
- (void)setDrawn:(BOOL)drawn;
@end

@interface RLPiece : NSObject {
@public
	RLTextView *base, *hi, *shine;
	CGFloat dx, dy, sc, glow;
}
@end
@implementation RLPiece
@end

// Rising Words, after the desktop plugin's karaoke-fx: sung words lift, long notes swell letter by letter
@interface RLMotion : NSObject {
@public
	NSArray<RLPiece *> *pieces;
	double start, spacing, hold, settle, run, swell, shine;
	BOOL glyph, cjk;
}
@end
@implementation RLMotion
@end

static const CGFloat kRLLift = -0.088;

static NSCharacterSet *RLHanKana(void) {
	static NSMutableCharacterSet *set;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		set = [NSMutableCharacterSet characterSetWithRange:NSMakeRange(0x3400, 0x4DC0 - 0x3400)];
		[set addCharactersInRange:NSMakeRange(0x4E00, 0xA000 - 0x4E00)];
		[set addCharactersInRange:NSMakeRange(0x3040, 0x3100 - 0x3040)];
	});
	return set;
}

static double RLOsc(double t) {
	double w = sqrt(14 - 3.5 * 3.5);
	return exp(-3.5 * t) * (cos(w * t) + 3.5 / w * sin(w * t));
}

static double RLRamp(double t, double settle) {
	if (t <= 0) return 0;
	double ph = 2 * M_PI * t / MAX(0.001, settle);
	return 1 - (1 + ph) * exp(-ph);
}

static NSUInteger RLLetters(NSString *s) {
	__block NSUInteger n = 0;
	[s enumerateSubstringsInRange:NSMakeRange(0, s.length) options:NSStringEnumerationByComposedCharacterSequences | NSStringEnumerationSubstringNotRequired usingBlock:^(NSString *c, NSRange r, NSRange er, BOOL *st) { n++; }];
	return n;
}

static BOOL RLGlyphWord(NSArray<RLSyl *> *word, BOOL bg) {
	NSString *text = [[[word valueForKey:@"text"] componentsJoinedByString:@""] stringByReplacingOccurrencesOfString:@" " withString:@""];
	double end = word.firstObject.start;
	for (RLSyl *s in word) end = MAX(end, s.end);
	NSUInteger n = RLLetters(text);
	if ([text rangeOfCharacterFromSet:RLHanKana()].location != NSNotFound) return n > 1;
	return !bg && end - word.firstObject.start >= 1 && n <= 7;
}

static void RLPlace(RLPiece *p, CGFloat dx, CGFloat dy, CGFloat sc, CGFloat glow, CGFloat ay) {
	if (fabs(dx - p->dx) < 0.005 && fabs(dy - p->dy) < 0.005 && fabs(sc - p->sc) < 0.0002 && fabs(glow - p->glow) < 0.005) return;
	p->dx = dx, p->dy = dy, p->sc = sc, p->glow = glow;
	CATransform3D m = CATransform3DConcat(CATransform3DMakeScale(sc, sc, 1), CATransform3DMakeTranslation(dx, (1 - sc) * ay + dy, 0));
	p->base.layer.transform = m;
	p->hi.layer.transform = m;
	p->shine.layer.transform = m;
	p->shine.alpha = glow;
}

@implementation RLBlock {
	NSMutableArray<RLSlot *> *_slots;
	NSArray<RLPiece *> *_pieces;
	UIView *_glow;
	NSArray<RLMotion *> *_motion;
	CGFloat _em, _ay;
	NSUInteger _gen;
	BOOL _drawn;
	NSDictionary *_attrs;
	UIView *_box;
	CGFloat _y0, _width, _rowH, _lineH, _blur;
	NSArray<NSArray<RLSlot *> *> *_moving;
	NSArray<RLSlot *> *_ruby;
	NSArray<NSArray<RLSlot *> *> *_rubyOver;
	NSDictionary *_rubyAttrs;
	RLTextView *_rubyBase, *_rubyHi;
}

static NSMutableArray<RLSlot *> *RLMeasure(NSArray<RLSyl *> *syls, NSDictionary *attrs, CGFloat width, NSSet<RLSyl *> *letters) {
	NSMutableString *all = [NSMutableString string];
	NSMutableArray *starts = [NSMutableArray array];
	for (RLSyl *s in syls) { [starts addObject:@(all.length)]; [all appendString:s.text]; }
	NSMutableAttributedString *str = [[NSMutableAttributedString alloc] initWithString:all attributes:attrs];
	for (NSNumber *k in starts)
		if (k.unsignedIntegerValue) [str addAttribute:NSLigatureAttributeName value:@0 range:[all rangeOfComposedCharacterSequenceAtIndex:k.unsignedIntegerValue - 1]];
	CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)str);
	NSMutableIndexSet *heads = [NSMutableIndexSet indexSet];
	for (id run in (__bridge NSArray *)CTLineGetGlyphRuns(line)) {
		CFIndex n = CTRunGetGlyphCount((__bridge CTRunRef)run);
		NSMutableData *idx = [NSMutableData dataWithLength:n * sizeof(CFIndex)], *gl = [NSMutableData dataWithLength:n * sizeof(CGGlyph)];
		CTRunGetStringIndices((__bridge CTRunRef)run, CFRangeMake(0, 0), idx.mutableBytes);
		CTRunGetGlyphs((__bridge CTRunRef)run, CFRangeMake(0, 0), gl.mutableBytes);
		for (CFIndex g = 0; g < n; g++)
			if (((CGGlyph *)gl.mutableBytes)[g] != 0xFFFF) [heads addIndex:((CFIndex *)idx.mutableBytes)[g]];
	}
	NSMutableArray<RLSlot *> *slots = [NSMutableArray array];
	void (^add)(RLSyl *, NSUInteger, NSString *, NSUInteger, CGFloat) = ^(RLSyl *syl, NSUInteger at, NSString *text, NSUInteger from, CGFloat w) {
		RLSlot *s = [RLSlot new];
		s->syl = syl;
		s->at = at;
		s->text = RLTrimEnd(text);
		CGFloat x0 = CTLineGetOffsetForStringIndex(line, at, NULL), x1 = CTLineGetOffsetForStringIndex(line, at + s->text.length, NULL), base = CTLineGetOffsetForStringIndex(line, from, NULL);
		s->textWidth = ceil(x1 - x0);
		s->advance = CTLineGetOffsetForStringIndex(line, at + text.length, NULL) - x0;
		s->a0 = w > 0 ? (x0 - base) / w : 0;
		s->a1 = w > 0 ? (x1 - base) / w : 1;
		s->inkR = s->textWidth;
		[slots addObject:s];
	};
	[syls enumerateObjectsUsingBlock:^(RLSyl *syl, NSUInteger i, BOOL *stop) {
		NSUInteger at = [starts[i] unsignedIntegerValue];
		NSString *trim = RLTrimEnd(syl.text);
		CGFloat w = CTLineGetOffsetForStringIndex(line, at + trim.length, NULL) - CTLineGetOffsetForStringIndex(line, at, NULL);
		if ((w > width || [letters containsObject:syl]) && trim.length > 1) {
			__block NSUInteger from = 0;
			[trim enumerateSubstringsInRange:NSMakeRange(0, trim.length) options:NSStringEnumerationByComposedCharacterSequences | NSStringEnumerationSubstringNotRequired usingBlock:^(NSString *c, NSRange r, NSRange er, BOOL *st) {
				NSUInteger end = NSMaxRange(r);
				if (end < trim.length && ![heads containsIndex:at + end]) return;
				add(syl, at + from, end == trim.length ? [syl.text substringFromIndex:from] : [trim substringWithRange:NSMakeRange(from, end - from)], at, w);
				from = end;
			}];
		} else
			add(syl, at, syl.text, at, w);
	}];
	CFRelease(line);
	return slots;
}

static void RLInk(RLSlot *s, NSDictionary *attrs) {
	if (!s->text.length) return;
	CTLineRef one = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:s->text attributes:attrs]);
	CGRect ink = CTLineGetBoundsWithOptions(one, kCTLineBoundsUseGlyphPathBounds);
	CFRelease(one);
	if (!CGRectIsEmpty(ink)) s->inkL = MIN(0, floor(CGRectGetMinX(ink))), s->inkR = MAX(s->textWidth, ceil(CGRectGetMaxX(ink)));
}

static CGFloat RLWordWidth(NSArray<RLSlot *> *word) {
	CGFloat w = word.lastObject->textWidth;
	for (NSUInteger i = 0; i + 1 < word.count; i++) w += word[i]->advance;
	return w;
}

static CGFloat RLRowWidth(NSArray<NSArray<RLSlot *> *> *row) {
	CGFloat w = 0;
	for (NSArray<RLSlot *> *word in row)
		for (RLSlot *s in word) w += s->advance;
	return w - row.lastObject.lastObject->advance + row.lastObject.lastObject->textWidth;
}

- (instancetype)initWithSyls:(NSArray<RLSyl *> *)syls font:(UIFont *)font width:(CGFloat)width right:(BOOL)right in:(UIView *)box y:(CGFloat)y0 rise:(NSInteger)rise {
	if (!(self = [super init])) return nil;
	NSDictionary *attrs = @{ NSFontAttributeName: font, NSKernAttributeName: @(RLNum(@"kern", -0.02) * font.pointSize) };
	BOOL timed = NO;
	for (RLSyl *s in syls) timed |= s.end - s.start > 0.01;
	if (!timed) rise = 0;
	NSMutableSet<RLSyl *> *letters = [NSMutableSet set];
	NSMutableArray<RLSyl *> *group = [NSMutableArray array];
	for (RLSyl *s in rise ? syls : @[]) {
		[group addObject:s];
		if (s != syls.lastObject && RLTrimEnd(s.text).length == s.text.length) continue;
		if (RLGlyphWord(group, rise == 2)) [letters addObjectsFromArray:group];
		[group removeAllObjects];
	}
	_slots = RLMeasure(syls, attrs, width, letters);

	NSMutableArray<NSArray<RLSlot *> *> *words = [NSMutableArray array];
	NSMutableArray<RLSlot *> *word = [NSMutableArray array];
	for (RLSlot *s in _slots) {
		[word addObject:s];
		if (s->advance > s->textWidth + 0.5 || s == _slots.lastObject) { [words addObject:word]; word = [NSMutableArray array]; }
	}
	NSMutableArray<RLMotion *> *motion = [NSMutableArray array];
	NSMutableArray<NSArray<RLSlot *> *> *moving = [NSMutableArray array];
	for (NSArray<RLSlot *> *w in words) {
		double we = w.firstObject->syl.start;
		for (RLSlot *s in w) we = MAX(we, s->syl.end);
		for (RLSlot *s in w) s->ws = w.firstObject->syl.start, s->we = we;
		if (!rise) continue;
		RLMotion *m = [RLMotion new];
		m->start = w.firstObject->syl.start;
		m->glyph = [letters containsObject:w.firstObject->syl];
		if (m->glyph) {
			m->cjk = [[[w valueForKey:@"text"] componentsJoinedByString:@""] rangeOfCharacterFromSet:RLHanKana()].location != NSNotFound;
			double d = MAX(0.001, we - m->start), n = w.count, step = d / n * (m->cjk ? 0.4 : 0.35);
			m->spacing = m->cjk ? MIN(MIN(step, 0.05), 0.2 / n) : MIN(step, 0.35);
			m->hold = 2 * d / n;
			m->settle = MIN(3, d);
			m->swell = m->cjk ? 0 : MAX(0, MIN(1, d - 1));
			m->shine = m->cjk ? 0 : 0.45 * MAX(0, MIN(1, (d - 1) / 0.5));
			m->run = MAX(m->hold + 2 * m->settle, m->cjk ? 3 : 0);
		}
		[motion addObject:m];
		[moving addObject:w];
	}
	_motion = motion.count ? motion : nil;
	_em = font.pointSize;
	NSMutableArray<NSMutableArray<NSArray<RLSlot *> *> *> *rows = [NSMutableArray arrayWithObject:[NSMutableArray array]];
	CGFloat x = 0;
	for (NSArray<RLSlot *> *w in words)
		for (NSArray<RLSlot *> *piece in (RLWordWidth(w) > width ? [w valueForKey:@"self"] : @[ w ])) {
			NSArray<RLSlot *> *p = [piece isKindOfClass:NSArray.class] ? piece : @[ (RLSlot *)piece ];
			if (x > 0 && x + RLWordWidth(p) > width) { [rows addObject:[NSMutableArray array]]; x = 0; }
			[rows.lastObject addObject:p];
			for (RLSlot *s in p) x += s->advance;
		}
	NSUInteger n = rows.count;
	if (n >= 2 && rows[n - 1].count == 1 && rows[n - 2].count >= 2) {
		NSMutableArray *last = [rows[n - 1] mutableCopy];
		[last insertObject:rows[n - 2].lastObject atIndex:0];
		if (RLRowWidth(last) <= width) { [rows[n - 2] removeLastObject]; rows[n - 1] = last; }
	}

	NSMutableArray *rubies = [NSMutableArray array];
	NSUInteger offset = 0;
	for (RLSyl *s in syls) {
		for (NSArray *r in s.ruby) [rubies addObject:@[ @(offset + [r[0] unsignedIntegerValue]), r[1], r[2] ]];
		offset += s.text.length;
	}
	UIFont *rubyFont = [font fontWithSize:round(font.pointSize * 0.45)];
	CGFloat rowH = round(font.pointSize * 1.235), lineH = ceil(font.lineHeight), y = 0, rubyH = rubies.count ? ceil(rubyFont.lineHeight * 0.85) : 0;
	for (NSArray<NSArray<RLSlot *> *> *row in rows) {
		x = right ? width - RLRowWidth(row) : 0;
		for (NSArray<RLSlot *> *w in row)
			for (RLSlot *s in w) {
				s->rect = CGRectMake(x, y + rubyH + (rowH - lineH) / 2, s->textWidth, lineH);
				x += s->advance;
			}
		y += rowH + rubyH;
	}
	_height = y;
	if (rubies.count) {
		_rubyAttrs = @{ NSFontAttributeName: rubyFont };
		RLSlot *(^slotAt)(NSUInteger) = ^RLSlot *(NSUInteger g) {
			for (RLSlot *s in self->_slots)
				if (g >= s->at && g < s->at + MAX(1, s->text.length)) return s;
			return nil;
		};
		CGFloat (^xAt)(RLSlot *, NSUInteger) = ^CGFloat(RLSlot *s, NSUInteger g) {
			return s->rect.origin.x + [[s->text substringToIndex:MIN(g - s->at, s->text.length)] sizeWithAttributes:attrs].width;
		};
		NSMutableArray<RLSlot *> *ruby = [NSMutableArray array];
		NSMutableArray<NSArray<RLSlot *> *> *over = [NSMutableArray array];
		for (NSArray *r in rubies) {
			NSUInteger g = [r[0] unsignedIntegerValue], end = g + [r[1] unsignedIntegerValue];
			RLSlot *a = slotAt(g), *b = slotAt(end - 1);
			if (!a) continue;
			CGFloat x0 = xAt(a, g), x1 = b && b->rect.origin.y == a->rect.origin.y ? xAt(b, end) : a->rect.origin.x + a->textWidth;
			RLSlot *s = [RLSlot new];
			s->text = r[2];
			CGFloat w = [s->text sizeWithAttributes:_rubyAttrs].width;
			s->rect = CGRectMake(round((x0 + x1 - w) / 2), a->rect.origin.y - (rowH - lineH) / 2 - rubyH, w, rubyH);
			s->textWidth = w;
			[ruby addObject:s];
			NSMutableArray<RLSlot *> *covered = [NSMutableArray array];
			for (RLSlot *m in _slots)
				if (m->at < end && m->at + MAX(1, m->text.length) > g) [covered addObject:m];
			[over addObject:covered];
		}
		RLSlot *last = nil;
		for (RLSlot *s in ruby) {
			CGFloat from = last && last->rect.origin.y == s->rect.origin.y ? CGRectGetMaxX(last->rect) + round(rubyFont.pointSize * 0.3) : -INFINITY;
			if (s->rect.origin.x < from) s->rect.origin.x = from;
			last = s;
		}
		_ruby = ruby;
		_rubyOver = over;
	}

	_ay = 0.3 * lineH;
	_glow = [[UIView alloc] initWithFrame:CGRectMake(-kPad, y0 - kPad, width + 2 * kPad, y + 2 * kPad)];
	_glow.userInteractionEnabled = NO;
	_glow.layer.shadowColor = UIColor.whiteColor.CGColor;
	_glow.layer.shadowOffset = CGSizeZero;
	_glow.layer.shadowRadius = font.pointSize * 0.3;
	_attrs = attrs, _box = box, _y0 = y0, _width = width, _rowH = rowH, _lineH = lineH, _moving = moving;
	[box addSubview:_glow];
	return self;
}

- (void)build {
	RLTextView *(^text)(NSArray<RLSlot *> *, CGFloat, CGRect) = ^(NSArray<RLSlot *> *slots, CGFloat alpha, CGRect r) {
		RLTextView *v = [[RLTextView alloc] initWithFrame:CGRectOffset(r, 0, self->_y0)];
		v.opaque = NO;
		v.backgroundColor = UIColor.clearColor;
		v.userInteractionEnabled = NO;
		v.slots = slots;
		v.origin = r.origin;
		NSMutableDictionary *a = [self->_attrs mutableCopy];
		a[NSForegroundColorAttributeName] = [UIColor colorWithWhite:1 alpha:alpha];
		v.attrs = a;
		return v;
	};
	CGFloat pad = ceil(0.25 * _em), spad = ceil(0.7 * _em), rowH = _rowH, lineH = _lineH, y = _height;
	NSMutableArray<RLPiece *> *pieces = [NSMutableArray array];
	RLPiece *(^piece)(NSArray<RLSlot *> *, CGRect, BOOL) = ^RLPiece *(NSArray<RLSlot *> *slots, CGRect r, BOOL shine) {
		RLPiece *p = [RLPiece new];
		p->sc = 1;
		p->base = text(slots, 0.3, r);
		p->hi = text(slots, 1, r);
		p->hi.frame = CGRectOffset(r, kPad, kPad);
		CALayer *mask = [CALayer layer];
		mask.frame = p->hi.bounds;
		for (NSUInteger j = 0; j < slots.count; j++) {
			RLSlot *s = slots[j];
			RLInk(s, self->_attrs);
			BOOL openL = j == 0 || slots[j - 1]->advance > slots[j - 1]->textWidth + 0.5 || slots[j - 1]->rect.origin.y != s->rect.origin.y;
			BOOL openR = j + 1 == slots.count || s->advance > s->textWidth + 0.5 || slots[j + 1]->rect.origin.y != s->rect.origin.y;
			CGFloat l = openL ? s->inkL : 0, w = (openR ? s->inkR : s->textWidth) - l;
			s->wipe = [CAGradientLayer layer];
			s->wipe.frame = CGRectMake(s->rect.origin.x - r.origin.x + l, s->rect.origin.y - r.origin.y - (rowH - lineH) / 2, w, rowH);
			s->wipe.startPoint = CGPointMake(0, 0.5);
			s->wipe.endPoint = CGPointMake(1, 0.5);
			s->wipe.colors = @[ (id)UIColor.whiteColor.CGColor, (id)UIColor.whiteColor.CGColor, (id)UIColor.clearColor.CGColor, (id)UIColor.clearColor.CGColor ];
			RLSetWipe(s, s->p);
			s->wipe.opacity = s->o;
			[mask addSublayer:s->wipe];
		}
		p->hi.layer.mask = mask;
		p->base.blur = p->hi.blur = self->_blur;
		[self->_box insertSubview:p->base belowSubview:self->_glow];
		[self->_glow addSubview:p->hi];
		if (shine) {
			p->shine = text(slots, 1, CGRectInset(r, pad - spad, pad - spad));
			p->shine.blur = 0.3 * self->_em;
			p->shine.alpha = 0;
		}
		[pieces addObject:p];
		return p;
	};
	if (!_motion.count) piece(_slots, CGRectMake(-kPad, -kPad, _width + 2 * kPad, y + 2 * kPad), NO);
	for (NSUInteger i = 0; i < _motion.count; i++) {
		RLMotion *m = _motion[i];
		NSMutableArray<RLPiece *> *mine = [NSMutableArray array];
		for (id part in m->glyph ? (NSArray *)_moving[i] : (NSArray *)@[ _moving[i] ]) {
			NSArray<RLSlot *> *slots = [part isKindOfClass:NSArray.class] ? part : @[ part ];
			CGRect bb = CGRectNull;
			for (RLSlot *s in slots) bb = CGRectUnion(bb, s->rect);
			[mine addObject:piece(slots, CGRectInset(bb, -pad, -pad), m->shine > 0)];
		}
		m->pieces = mine;
	}
	_pieces = pieces;
	for (RLPiece *p in pieces)
		if (p->shine) [_box insertSubview:p->shine aboveSubview:_glow];
	if (_ruby.count) {
		CGRect r = CGRectMake(-kPad, -kPad, _width + 2 * kPad, y + 2 * kPad);
		_rubyBase = text(_ruby, 0.3, r);
		_rubyHi = text(_ruby, 1, r);
		NSMutableDictionary *dim = [_rubyBase.attrs mutableCopy], *lit = [_rubyHi.attrs mutableCopy];
		[dim addEntriesFromDictionary:_rubyAttrs];
		[lit addEntriesFromDictionary:_rubyAttrs];
		[dim removeObjectForKey:NSKernAttributeName];
		[lit removeObjectForKey:NSKernAttributeName];
		_rubyBase.attrs = dim, _rubyHi.attrs = lit;
		_rubyHi.frame = CGRectOffset(r, kPad, kPad);
		CALayer *mask = [CALayer layer];
		mask.frame = _rubyHi.bounds;
		for (RLSlot *s in _ruby) {
			s->wipe = [CAGradientLayer layer];
			s->wipe.frame = CGRectOffset(s->rect, -r.origin.x, -r.origin.y);
			s->wipe.startPoint = CGPointMake(0, 0.5);
			s->wipe.endPoint = CGPointMake(1, 0.5);
			s->wipe.colors = @[ (id)UIColor.whiteColor.CGColor, (id)UIColor.whiteColor.CGColor, (id)UIColor.clearColor.CGColor, (id)UIColor.clearColor.CGColor ];
			RLSetWipe(s, s->p);
			s->wipe.opacity = s->o;
			[mask addSublayer:s->wipe];
		}
		_rubyHi.layer.mask = mask;
		_rubyBase.blur = _rubyHi.blur = _blur;
		[_box insertSubview:_rubyBase belowSubview:_glow];
		[_glow addSubview:_rubyHi];
	}
}

- (void)setBlur:(CGFloat)blur {
	_blur = blur;
	_rubyBase.blur = _rubyHi.blur = blur;
	for (RLPiece *p in _pieces) p->base.blur = p->hi.blur = blur;
}

- (void)setDrawn:(BOOL)drawn {
	if (drawn == _drawn) return;
	_drawn = drawn;
	if (drawn && !_pieces) [self build];
	for (RLTextView *v in _rubyBase ? @[ _rubyBase, _rubyHi ] : @[]) {
		v.hidden = !drawn;
		if (drawn) [v setNeedsDisplay];
		else v.layer.contents = nil;
	}
	for (RLPiece *p in _pieces)
		for (RLTextView *v in p->shine ? @[ p->base, p->hi, p->shine ] : @[ p->base, p->hi ]) {
			v.hidden = !drawn;
			if (drawn) [v setNeedsDisplay];
			else v.layer.contents = nil;
		}
}

- (void)update:(double)t glow:(CGFloat)glow style:(NSInteger)style {
	_gen++;
	if (_glow.alpha < 1) { [_glow.layer removeAllAnimations]; _glow.alpha = 1; }
	BOOL lit = NO;
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	for (RLSlot *s in _slots) {
		CGFloat p = 1, o = 1;
		if (style >= 2) {
			double len = s->syl.end - s->syl.start;
			p = len > 0.01 ? MAX(0, MIN(1, (t - s->syl.start) / len)) : (t >= s->syl.start ? 1 : 0);
			if (s->a1 - s->a0 < 0.999) p = MAX(0, MIN(1, (p - s->a0) / MAX(0.001, s->a1 - s->a0)));
		} else if (style == 1)
			o = t >= s->ws && (t <= s->we || s->we - s->ws < 0.01);
		lit |= p > 0 && o > 0;
		if (p != s->p) { s->p = p; RLSetWipe(s, p); }
		if (o != s->o) RLSetOn(s, o, style < 2);
	}
	[_ruby enumerateObjectsUsingBlock:^(RLSlot *s, NSUInteger i, BOOL *stop) {
		CGFloat p = 0, o = 0;
		for (RLSlot *m in self->_rubyOver[i]) p += m->p, o = MAX(o, m->o);
		p /= MAX(1, self->_rubyOver[i].count);
		if (p != s->p) { s->p = p; RLSetWipe(s, p); }
		if (o != s->o) RLSetOn(s, o, style < 2);
	}];
	_glow.layer.shadowOpacity = lit ? glow : 0;
	[CATransaction commit];
}

- (void)move:(double)t on:(BOOL)on {
	if (!_motion) return;
	CGFloat em = _em;
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	for (RLMotion *w in _motion) {
		double since = on ? t - w->start : -1;
		NSUInteger n = w->pieces.count;
		for (NSUInteger i = 0; i < n; i++) {
			CGFloat dx = 0, dy = 0, sc = 1, shine = 0;
			if (since >= 0 && !w->glyph) dy = kRLLift * em * (since >= 2 ? 1 : 1 - RLOsc(since));
			else if (since >= 0) {
				double u = since - (i + 1) * w->spacing, rise = u >= w->run, bump = 0;
				if (u > 0 && u < w->run) {
					rise = w->cjk ? 1 - RLOsc(u) : RLRamp(u, w->settle);
					bump = RLRamp(u, w->settle) * (1 - RLRamp(u - w->hold, w->settle));
					double k = u / w->run;
					shine = w->shine * (k < 0.15 ? k / 0.15 * 0.8 : k < 0.3 ? 0.8 + (k - 0.15) / 0.15 * 0.2 : k < 0.6 ? 1 - (k - 0.3) / 0.3 * 0.7 : 0.3 * (1 - k) / 0.4);
				}
				dx = (i - (n - 1) / 2.0) * 0.05 * w->swell * bump * em;
				dy = (kRLLift * rise - 0.0625 * w->swell * bump) * em;
				sc = 1 + 0.1 * w->swell * bump;
			}
			RLPlace(w->pieces[i], dx, dy, sc, shine, _ay);
		}
	}
	[CATransaction commit];
}

- (void)fadeOut {
	NSUInteger gen = ++_gen;
	[UIView animateWithDuration:0.5 animations:^{ self->_glow.alpha = 0; } completion:^(BOOL finished) {
		if (gen != self->_gen) return;
		[CATransaction begin];
		[CATransaction setDisableActions:YES];
		for (RLSlot *s in self->_ruby ? [self->_slots arrayByAddingObjectsFromArray:self->_ruby] : self->_slots) {
			if (s->p != 0) { s->p = 0; RLSetWipe(s, 0); }
			if (s->o != 0) RLSetOn(s, 0, NO);
		}
		self->_glow.layer.shadowOpacity = 0;
		[CATransaction commit];
		self->_glow.alpha = 1;
	}];
}
@end

@interface RLLineView : UIView
@property (nonatomic, strong) RLLine *line;
@property (nonatomic) CGFloat top;
@property (nonatomic) BOOL active;
@property (nonatomic, readonly) CGFloat height;
- (void)update:(double)t glow:(CGFloat)glow style:(NSInteger)style;
- (void)move:(double)t on:(BOOL)on;
- (void)setDrawn:(BOOL)drawn;
- (void)setBlurEm:(CGFloat)em;
- (BOOL)refreshTr;
@end

static UIViewPropertyAnimator *RLEase(NSTimeInterval d, void (^animations)(void)) {
	UIViewPropertyAnimator *a = [[UIViewPropertyAnimator alloc] initWithDuration:d timingParameters:[[UICubicTimingParameters alloc] initWithControlPoint1:CGPointMake(0.25, 0.1) controlPoint2:CGPointMake(0.25, 1)]];
	[a addAnimations:animations];
	[a startAnimation];
	return a;
}

@implementation RLLineView {
	RLBlock *_main, *_bgBlock, *_trBlock, *_roBlock;
	UIView *_mainBox, *_bgBox, *_trBox, *_roBox;
	NSArray<RLSyl *> *_tr;
	CGFloat _bgH, _trH, _trPad, _roH, _roPad, _size, _blur, _sub;
	BOOL _above, _pop;
}

static void RLMoveY(UIView *v, CGFloat y) { v.frame = (CGRect){ CGPointMake(0, y), v.frame.size }; }

- (instancetype)initWithLine:(RLLine *)line width:(CGFloat)width size:(CGFloat)size {
	if ((self = [super initWithFrame:CGRectZero])) {
		_line = line;
		_size = size;
		_sub = RLBool(@"dimSub", YES) ? 0.6 : 1;
		BOOL rise = RLBool(@"rise", YES);
		_above = RLNum(@"trPos", 0) > 0;
		_pop = _above && RLBool(@"trPop", NO);
		_mainBox = [[UIView alloc] init];
		_mainBox.userInteractionEnabled = NO;
		_main = [[RLBlock alloc] initWithSyls:line.main font:RLLyricFont(RLFontMain, size) width:width right:line.right in:_mainBox y:0 rise:rise];
		_mainBox.frame = CGRectMake(0, 0, width, _main.height);
		[self addSubview:_mainBox];
		if (line.ro.count) {
			CGFloat roSize = size * 0.6;
			_roPad = round(roSize * 0.15);
			_roBox = [[UIView alloc] init];
			_roBox.userInteractionEnabled = NO;
			_roBox.alpha = _sub;
			_roBlock = [[RLBlock alloc] initWithSyls:line.ro font:RLLyricFont(RLFontBg, roSize) width:width right:line.right in:_roBox y:0 rise:0];
			_roBox.frame = CGRectMake(0, 0, width, _roBlock.height);
			[self addSubview:_roBox];
			_roH = _roPad + _roBlock.height;
		}
		if (line.bg.count) {
			CGFloat bgSize = size * 0.55, pad = round(bgSize * 0.15);
			_bgBox = [[UIView alloc] init];
			_bgBox.userInteractionEnabled = NO;
			_bgBox.alpha = 0;
			_bgBlock = [[RLBlock alloc] initWithSyls:line.bg font:RLLyricFont(RLFontBg, bgSize) width:width right:line.right in:_bgBox y:0 rise:rise ? 2 : 0];
			_bgBox.frame = CGRectMake(0, 0, width, _bgBlock.height);
			[self addSubview:_bgBox];
			_bgH = pad + _bgBlock.height;
		}
		_tr = RLTrFor(line);
		if (_tr.count) [self addTr:width];
		[self placeBoxes];
		self.layer.anchorPoint = CGPointMake(line.right ? 1 : 0, 0.5);
		self.bounds = CGRectMake(0, 0, width, self.height);
		self.alpha = 0.7;
		self.transform = CGAffineTransformMakeScale(0.96, 0.96);
	}
	return self;
}

- (void)addTr:(CGFloat)width {
	CGFloat trSize = _size * 0.6;
	_trPad = round(trSize * 0.3);
	_trBox = [[UIView alloc] init];
	_trBox.userInteractionEnabled = NO;
	_trBlock = [[RLBlock alloc] initWithSyls:_tr font:RLLyricFont(RLFontTr, trSize) width:width right:_line.right in:_trBox y:0 rise:0];
	_trBox.frame = CGRectMake(0, 0, width, _trBlock.height);
	_trBox.alpha = [self trAlpha];
	[self addSubview:_trBox];
	_trH = _trPad + _trBlock.height;
}

- (CGFloat)trAlpha { return _pop && !_active ? 0 : _sub; }

- (CGFloat)trShown { return _pop && !_active ? 0 : _trH; }

- (void)placeBoxes {
	CGFloat top = _above ? [self trShown] : 0, under = _main.height + _roH;
	RLMoveY(_mainBox, top);
	RLMoveY(_roBox, top + _main.height + _roPad);
	RLMoveY(_bgBox, top + under + _bgH - _bgBlock.height);
	RLMoveY(_trBox, _above ? 0 : under + (_active ? _bgH : 0) + _trPad);
}

// A translation that lands later slides out of its line instead of every line being rebuilt
- (BOOL)refreshTr {
	NSArray<RLSyl *> *tr = RLTrFor(_line);
	if (tr == _tr || (!tr.count && !_tr.count)) return NO;
	_tr = tr;
	UIView *old = _trBox;
	if (old) [RLEase(0.3, ^{ old.alpha = 0; }) addCompletion:^(UIViewAnimatingPosition p) { [old removeFromSuperview]; }];
	_trBox = nil;
	_trBlock = nil;
	_trH = 0;
	if (!tr.count) {
		RLEase(0.5, ^{ [self placeBoxes]; });
		return YES;
	}
	CGFloat mainY = _mainBox.frame.origin.y, bgY = _bgBox.frame.origin.y, roY = _roBox.frame.origin.y;
	[self addTr:self.bounds.size.width];
	[_trBlock setBlur:_blur];
	UIView *box = _trBox;
	[self placeBoxes];
	CGFloat dy = _trPad + round(box.frame.size.height * 0.6);
	RLMoveY(box, box.frame.origin.y + (_above ? dy : -dy));
	RLMoveY(_mainBox, mainY);
	RLMoveY(_bgBox, bgY);
	RLMoveY(_roBox, roY);
	box.alpha = 0;
	RLEase(0.5, ^{
		[self placeBoxes];
		box.alpha = [self trAlpha];
	});
	return YES;
}

- (void)update:(double)t glow:(CGFloat)glow style:(NSInteger)style {
	[_main update:t glow:glow style:style];
	[_bgBlock update:t glow:glow style:style];
	[_roBlock update:t glow:0 style:style];
	[_trBlock update:t glow:0 style:style];
}

- (void)move:(double)t on:(BOOL)on {
	[_main move:t on:on];
	[_bgBlock move:t on:on];
}

// Plugin's "filter: blur(Nem)" on inactive lines. CALayer.filters is not supported on iOS
// (it blanks the layer), so the text itself is drawn blurred instead.
- (void)setBlurEm:(CGFloat)em {
	CGFloat r = round(em * _size * 2) / 2;
	if (r == _blur) return;
	_blur = r;
	[_main setBlur:r];
	[_bgBlock setBlur:r];
	[_roBlock setBlur:r];
	[_trBlock setBlur:r];
}

- (void)setDrawn:(BOOL)drawn {
	[_main setDrawn:drawn];
	[_bgBlock setDrawn:drawn];
	[_roBlock setDrawn:drawn];
	[_trBlock setDrawn:drawn];
}

- (void)setActive:(BOOL)active {
	if (active == _active) return;
	_active = active;
	[UIView animateWithDuration:0.5 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
		self.alpha = active ? 1 : 0.7;
		self.transform = active ? CGAffineTransformIdentity : CGAffineTransformMakeScale(0.96, 0.96);
	} completion:nil];
	if (!active) { [_main fadeOut]; [_bgBlock fadeOut]; [_roBlock fadeOut]; [_trBlock fadeOut]; }
	UIView *bg = _bgBox, *tr = _trBox;
	if (bg || tr) RLEase(0.5, ^{
		bg.alpha = active ? self->_sub : 0;
		tr.alpha = [self trAlpha];
		[self placeBoxes];
	});
}

- (CGFloat)height { return _main.height + _roH + [self trShown] + (_active ? _bgH : 0); }
@end

#pragma mark - Instrumental break dots

static const double kBreakMin = 5, kBreakWait = 0.3, kBreakIn = 0.5, kBreakOut = 0.4, kBreakClose = 0.5;

static double RLSmooth(double p) {
	p = MAX(0, MIN(1, p));
	return p * p * (3 - 2 * p);
}

@interface RLDotsView : UIView
- (instancetype)initWithSize:(CGFloat)size;
- (void)update:(double)t from:(double)s to:(double)e;
@end

@implementation RLDotsView {
	CALayer *_group;
	NSArray<CALayer *> *_dots;
}

- (instancetype)initWithSize:(CGFloat)size {
	CGFloat d = round(size * 0.42), gap = round(d * 0.6), h = round(size * 1.235);
	if ((self = [super initWithFrame:CGRectMake(0, 0, 3 * d + 2 * gap, h)])) {
		self.userInteractionEnabled = NO;
		_group = [CALayer layer];
		_group.frame = self.bounds;
		NSMutableArray<CALayer *> *dots = [NSMutableArray array];
		for (NSInteger i = 0; i < 3; i++) {
			CALayer *dot = [CALayer layer];
			dot.frame = CGRectMake(i * (d + gap), (h - d) / 2, d, d);
			dot.cornerRadius = d / 2;
			dot.backgroundColor = UIColor.whiteColor.CGColor;
			[_group addSublayer:dot];
			[dots addObject:dot];
		}
		_dots = dots;
		[self.layer addSublayer:_group];
	}
	return self;
}

- (void)update:(double)t from:(double)s to:(double)e {
	double leave = e - kBreakClose - kBreakOut, in = MAX(0, MIN(1, (t - s - kBreakWait) / kBreakIn));
	double scale = (1 - pow(1 - in, 3)) * (1 + 0.02 * sin((t - s) * M_PI * 2 / 3)), alpha = MIN(1, in * 2);
	if (t > leave) {
		double p = (t - leave) / kBreakOut, shrink = RLSmooth((p - 0.35) / 0.65);
		scale *= p < 0.35 ? 1 + 0.15 * RLSmooth(p / 0.35) : 1.15 * (1 - shrink);
		alpha *= 1 - shrink;
	}
	double third = MAX(0.01, (leave - s) / 3);
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	_group.transform = CATransform3DMakeScale(MAX(scale, 0.001), MAX(scale, 0.001), 1);
	_group.opacity = alpha;
	for (NSUInteger i = 0; i < _dots.count; i++) _dots[i].opacity = 0.3 + 0.7 * MAX(0, MIN(1, (t - s - i * third) / third));
	[CATransaction commit];
}
@end

#pragma mark - Settings sheet

@interface RLSettingsViewController : UIViewController
@end


@implementation RLSettingsViewController {
	UIStackView *_stack;
	UILabel *_offsetLabel;
	NSArray<UIView *> *_romanRows;
	BOOL _stale;
}

- (void)viewWillAppear:(BOOL)animated {
	[super viewWillAppear:animated];
	if (_stale) _stale = NO, [self build];
}

- (void)viewDidLoad {
	[super viewDidLoad];
	if (@available(iOS 26.0, *)) self.view.backgroundColor = nil;
	else self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
	__weak typeof(self) weakClose = self;
	self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
		[weakClose dismissViewControllerAnimated:YES completion:nil];
	}]];
	UIScrollView *scroll = [UIScrollView new];
	scroll.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:scroll];
	_stack = [UIStackView new];
	_stack.axis = UILayoutConstraintAxisVertical;
	_stack.spacing = 18;
	_stack.translatesAutoresizingMaskIntoConstraints = NO;
	[scroll addSubview:_stack];
	[NSLayoutConstraint activateConstraints:@[
		[scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
		[scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
		[scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
		[scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
		[_stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:24],
		[_stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],
		[_stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:22],
		[_stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-22],
	]];
	[self build];
	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(build) name:@"TTSettingsChanged" object:nil];
}

- (void)build {
	for (UIView *v in _stack.arrangedSubviews) [v removeFromSuperview];
	self.title = RLL(@"Perigee Lyrics");
	UISegmentedControl *lang = [[UISegmentedControl alloc] initWithItems:@[ RLL(@"Auto"), @"English", @"한국어" ]];
	lang.selectedSegmentIndex = (NSInteger)RLNum(@"lang", 0);
	[lang addAction:[UIAction actionWithHandler:^(UIAction *a) {
		RLSet(@"lang", @(((UISegmentedControl *)a.sender).selectedSegmentIndex));
		RLSettingsChanged(@"lang");
		dispatch_async(dispatch_get_main_queue(), ^{ [self build]; });
	}] forControlEvents:UIControlEventValueChanged];
	[self row:RLL(@"Language") control:lang];

	[self toggle:@"enabled" title:RLL(@"Use Perigee Lyrics") def:YES];
	NSString *song = RLStore.shared.title, *by = RLStore.shared.artist, *now = RLSourceName(RLStore.shared.lines);
	if (song && by && now) {
		NSString *autoWord = RLL(@"Auto");
		UIButtonConfiguration *pc = [UIButtonConfiguration grayButtonConfiguration];
		pc.title = [RLSourceLabel(RLPicked(song, by)) isEqualToString:now] ? now : [NSString stringWithFormat:@"%@ (%@)", autoWord, now];
		UIButton *src = [UIButton buttonWithConfiguration:pc primaryAction:nil];
		__weak UIButton *weakSrc = src;
		void (^use)(NSString *, NSString *) = ^(NSString *source, NSString *label) {
			RLPick(song, by, source);
			[RLStore.shared refresh];
			UIButtonConfiguration *c = weakSrc.configuration;
			c.title = label;
			weakSrc.configuration = c;
		};
		src.menu = [UIMenu menuWithChildren:@[ [UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
			RLProviders(song, by, ^(NSArray<NSString *> *sources, NSString *autoSource) {
				NSString *picked = RLPicked(song, by), *autoName = RLSourceLabel(autoSource);
				UIAction *a = [UIAction actionWithTitle:autoWord image:nil identifier:nil handler:^(UIAction *x) {
					use(nil, autoName ? [NSString stringWithFormat:@"%@ (%@)", autoWord, autoName] : autoWord);
				}];
				a.subtitle = autoName;
				a.state = [sources containsObject:picked ?: @""] ? UIMenuElementStateOff : UIMenuElementStateOn;
				NSMutableArray<UIMenuElement *> *items = [NSMutableArray arrayWithObject:a];
				for (NSString *s in sources) {
					UIAction *p = [UIAction actionWithTitle:RLSourceLabel(s) image:nil identifier:nil handler:^(UIAction *x) { use(s, RLSourceLabel(s)); }];
					p.state = [s isEqualToString:picked] ? UIMenuElementStateOn : UIMenuElementStateOff;
					[items addObject:p];
				}
				completion(items);
			});
		}] ]];
		src.showsMenuAsPrimaryAction = YES;
		[self row:RLL(@"Lyrics Provider") control:src];
	}
	[self toggle:@"backdrop" title:RLL(@"Custom Backdrop (Kawarp)") def:YES];
	[self toggle:@"motion" title:RLL(@"Animate Backdrop") def:YES];
	[self toggle:@"fadeTint" title:RLL(@"Auto Bottom Fade Color") def:YES];
	[self toggle:@"animCover" title:RLL(@"Animated Covers") def:YES];
	[self toggle:@"artistArt" title:RLL(@"Artist Logos & Banners") def:YES];
	[self toggle:@"canvas" title:@"Spotify Canvas" def:YES];
	[self toggle:@"romanize" title:RLL(@"Romanize Lyrics") def:NO];
	_romanRows = @[ [self toggle:@"romanBelow" title:RLL(@"Below Original") def:NO], [self toggle:@"jaHangul" title:RLL(@"Japanese in Hangul") def:NO] ];
	for (UIView *r in _romanRows) r.hidden = !RLBool(@"romanize", NO);
	[self toggle:@"furigana" title:RLL(@"Furigana") def:NO];
	[self toggle:@"tr" title:RLL(@"Show Translation") def:NO];
	NSLocale *names = [NSLocale localeWithLocaleIdentifier:RLL(@"en")];
	NSMutableArray<UIAction *> *langs = [NSMutableArray array];
	for (NSString *code in kRLTrLangs) {
		UIAction *pick = [UIAction actionWithTitle:[names localizedStringForLanguageCode:code] ?: code image:nil identifier:nil handler:^(UIAction *a) {
			RLSet(@"trLang", code);
			RLSettingsChanged(@"trLang");
		}];
		pick.state = [code isEqualToString:RLTrLang()] ? UIMenuElementStateOn : UIMenuElementStateOff;
		[langs addObject:pick];
	}
	UIButton *trLang = [UIButton buttonWithConfiguration:[UIButtonConfiguration grayButtonConfiguration] primaryAction:nil];
	trLang.menu = [UIMenu menuWithChildren:langs];
	trLang.showsMenuAsPrimaryAction = YES;
	trLang.changesSelectionAsPrimaryAction = YES;
	[self row:RLL(@"Translation Language") control:trLang];
	NSArray<RLLine *> *trLines = RLStore.shared.lines;
	if (song && by && trLines.count) {
		NSString *lang = RLTrLang(), *autoWord = RLL(@"Auto"), *trackId = RLSeen(song, RLStore.shared.duration)[3];
		NSString *(^name)(NSString *) = ^NSString *(NSString *s) {
			return [s isEqualToString:@"lyrics"] ? RLSourceName(trLines) ?: RLL(@"Lyrics") : RLTrLabel(s);
		};
		__block NSString *autoName;
		NSString *(^label)(NSString *) = ^NSString *(NSString *s) {
			return s ? name(s) : autoName ? [NSString stringWithFormat:@"%@ (%@)", autoWord, autoName] : autoWord;
		};
		UIButtonConfiguration *tc = [UIButtonConfiguration grayButtonConfiguration];
		tc.title = label(RLTrPicked(song, by, lang));
		UIButton *trSrc = [UIButton buttonWithConfiguration:tc primaryAction:nil];
		__weak UIButton *weakTr = trSrc;
		void (^useTr)(NSString *) = ^(NSString *source) {
			RLTrPick(song, by, lang, source);
			RLSettingsChanged(@"trPick");
			UIButtonConfiguration *c = weakTr.configuration;
			c.title = label(source);
			weakTr.configuration = c;
		};
		if (RLBool(@"tr", NO))
			RLTrAuto(trLines, song, by, lang, ^(NSString *source) {
				autoName = source ? name(source) : nil;
				if (RLTrPicked(song, by, lang)) return;
				UIButtonConfiguration *c = weakTr.configuration;
				c.title = label(nil);
				weakTr.configuration = c;
			});
		trSrc.menu = [UIMenu menuWithChildren:@[ [UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
			RLTrProviders(trLines, song, by, lang, trackId, ^(NSArray<NSArray *> *items) {
				NSString *picked = RLTrPicked(song, by, lang);
				NSUInteger keyed = [trLines indexesOfObjectsPassingTest:^BOOL(RLLine *l, NSUInteger i, BOOL *stop) { return l.key.length > 0; }].count;
				UIAction *a = [UIAction actionWithTitle:autoWord image:nil identifier:nil handler:^(UIAction *x) { useTr(nil); }];
				a.subtitle = autoName;
				a.state = picked ? UIMenuElementStateOff : UIMenuElementStateOn;
				NSMutableArray<UIMenuElement *> *menu = [NSMutableArray arrayWithObject:a];
				for (NSArray *it in items) {
					NSString *s = it[0];
					NSInteger n = [it[1] integerValue];
					UIAction *p = [UIAction actionWithTitle:label(s) image:nil identifier:nil handler:^(UIAction *x) { useTr(s); }];
					p.subtitle = n < 0 ? RLL(@"Asked when picked, can take a minute")
					                   : [NSString stringWithFormat:RLL(@"%ld of %lu lines"), (long)n, (unsigned long)keyed];
					p.state = [s isEqualToString:picked] ? UIMenuElementStateOn : UIMenuElementStateOff;
					[menu addObject:p];
				}
				completion(menu);
			});
		}] ]];
		trSrc.showsMenuAsPrimaryAction = YES;
		[self row:RLL(@"Translation Provider") control:trSrc];
	}
	if (song && by && now) {
		UIButtonConfiguration *cmp = [UIButtonConfiguration grayButtonConfiguration];
		cmp.image = [UIImage systemImageNamed:@"chevron.right"];
		__weak typeof(self) weakCmp = self;
		[self row:RLL(@"Compare Providers") control:[UIButton buttonWithConfiguration:cmp primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
			RLSettingsViewController *s = weakCmp;
			UISheetPresentationController *sheet = s.navigationController.sheetPresentationController;
			[sheet animateChanges:^{ sheet.selectedDetentIdentifier = UISheetPresentationControllerDetentIdentifierLarge; }];
			[s.navigationController pushViewController:RLComparePage(^{ RLSettingsViewController *t = weakCmp; if (t) t->_stale = YES; }) animated:YES];
		}]]];
	}
	UISegmentedControl *trPos = [[UISegmentedControl alloc] initWithItems:@[ RLL(@"Below"), RLL(@"Above") ]];
	trPos.selectedSegmentIndex = RLNum(@"trPos", 0) > 0;
	[self row:RLL(@"Translation Position") control:trPos];
	[self toggle:@"trPop" title:RLL(@"Show on Current Line Only") def:NO];
	UIView *pop = _stack.arrangedSubviews.lastObject;
	pop.hidden = !trPos.selectedSegmentIndex;
	pop.alpha = !pop.hidden;
	[trPos addAction:[UIAction actionWithHandler:^(UIAction *a) {
		NSInteger above = ((UISegmentedControl *)a.sender).selectedSegmentIndex;
		RLSet(@"trPos", @(above));
		RLSettingsChanged(@"trPos");
		[UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:1 initialSpringVelocity:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
			pop.hidden = !above;
			pop.alpha = above;
			[pop.superview layoutIfNeeded];
		} completion:nil];
	}] forControlEvents:UIControlEventValueChanged];
	UITextField *spicy = [UITextField new];
	spicy.placeholder = @"sl_pk_…";
	spicy.text = [RLDefaults stringForKey:@"rl.spicyKey"];
	spicy.borderStyle = UITextBorderStyleRoundedRect;
	spicy.autocorrectionType = UITextAutocorrectionTypeNo;
	spicy.autocapitalizationType = UITextAutocapitalizationTypeNone;
	spicy.spellCheckingType = UITextSpellCheckingTypeNo;
	spicy.clearButtonMode = UITextFieldViewModeWhileEditing;
	spicy.returnKeyType = UIReturnKeyDone;
	[spicy.widthAnchor constraintEqualToConstant:170].active = YES;
	[spicy addAction:[UIAction actionWithHandler:^(UIAction *a) { [a.sender resignFirstResponder]; }] forControlEvents:UIControlEventEditingDidEndOnExit];
	__weak typeof(self) weakSpicy = self;
	[spicy addAction:[UIAction actionWithHandler:^(UIAction *a) {
		NSString *k = [((UITextField *)a.sender).text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
		if ([k isEqualToString:[RLDefaults stringForKey:@"rl.spicyKey"] ?: @""]) return;
		RLSet(@"spicyKey", k);
		[RLDefaults removeObjectForKey:@"rl.spicyRefused"];
		RLSettingsChanged(@"spicyKey");
		dispatch_async(dispatch_get_main_queue(), ^{ [weakSpicy build]; });
	}] forControlEvents:UIControlEventEditingDidEnd];
	[self row:RLL(@"Spicy Lyrics Key") control:spicy];
	NSString *spicyKey = [RLDefaults stringForKey:@"rl.spicyKey"] ?: @"", *refused = [RLDefaults stringForKey:@"rl.spicyRefused"];
	UILabel *spicyNote = [UILabel new];
	spicyNote.font = [UIFont systemFontOfSize:13];
	spicyNote.textColor = refused || [spicyKey hasPrefix:@"sl_sk_"] ? UIColor.systemRedColor : UIColor.secondaryLabelColor;
	spicyNote.numberOfLines = 0;
	spicyNote.text = refused ? [NSString stringWithFormat:RLL(@"Key rejected (%@). In the dashboard, client access must allow \"No origin header\"."), refused]
		: [spicyKey hasPrefix:@"sl_sk_"] ? RLL(@"That's a secret key. Paste the publishable key (sl_pk_…).")
		: RLHasDefaultSpicyKey() ? (spicyKey.length ? RLL(@"Using the key you entered. Clear it to use the built-in one.") : RLL(@"Using the built-in key. Paste your own to replace it."))
		: RLL(@"Optional. Needs a free key of your own: developers.spicylyrics.org → create an application → turn on client access with \"No origin header\" allowed → paste the publishable key.");
	[_stack addArrangedSubview:spicyNote];
	[self toggle:@"blurInactive" title:RLL(@"Blur Inactive") def:YES];
	[self toggle:@"dots" title:RLL(@"Dots During Instrumental Breaks") def:YES];
	[self toggle:@"brackets" title:RLL(@"Bracketed Ad-libs & Duets") def:YES];
	[self toggle:@"dimSub" title:RLL(@"Dim Translations & Background Vocals") def:YES];
	[self toggle:@"duetVoice" title:RLL(@"Split Duets by Voice") def:YES];
	[self toggle:@"rise" title:RLL(@"Rising Words (Syllable style)") def:YES];
	[self toggle:@"realStars" title:RLL(@"Real Constellations (Constellations style)") def:YES];
	[self toggle:@"bounce" title:RLL(@"Staggered Scroll (lines follow one by one)") def:YES];
	[self toggle:@"replayOnRecord" title:RLL(@"Restart from 0 when screen recording starts") def:NO];
	[self toggle:@"shakeOpen" title:RLL(@"Shake to Open Settings") def:YES];
	[self toggle:@"holdOpen" title:RLL(@"Long Press Lyrics Button to Open Settings") def:YES];
	UISegmentedControl *style = [[UISegmentedControl alloc] initWithItems:@[ RLL(@"Line"), RLL(@"Word"), RLL(@"Syllable"), RLL(@"Stars"), RLL(@"Ink") ]];
	style.selectedSegmentIndex = (NSInteger)RLNum(@"style", 2);
	[style addAction:[UIAction actionWithHandler:^(UIAction *a) {
		RLSet(@"style", @(((UISegmentedControl *)a.sender).selectedSegmentIndex));
		RLSettingsChanged(@"style");
	}] forControlEvents:UIControlEventValueChanged];
	[self row:RLL(@"Lyrics Style") control:style];
	[self slider:@"glow" title:RLL(@"Text Glow") min:0 max:1 def:0.6];
	[self slider:@"fontScale" title:RLL(@"Font Size (vs. original)") min:0.7 max:1.5 def:1.14];
	UIButtonConfiguration *fc = [UIButtonConfiguration grayButtonConfiguration];
	fc.title = RLFontName(RLFontMain);
	__weak typeof(self) weakFont = self;
	[self row:RLL(@"Fonts") control:[UIButton buttonWithConfiguration:fc primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
		UISheetPresentationController *sheet = weakFont.navigationController.sheetPresentationController;
		[sheet animateChanges:^{ sheet.selectedDetentIdentifier = UISheetPresentationControllerDetentIdentifierLarge; }];
		[weakFont.navigationController pushViewController:RLFontPage() animated:YES];
	}]]];

	UIStepper *st = [UIStepper new];
	st.minimumValue = -2000;
	st.maximumValue = 2000;
	st.stepValue = 50;
	st.value = RLNum(@"offsetMs", 0);
	[st addAction:[UIAction actionWithHandler:^(UIAction *a) {
		RLSet(@"offsetMs", @(st.value));
		[self updateOffsetLabel];
	}] forControlEvents:UIControlEventValueChanged];
	_offsetLabel = [self row:@"" control:st];
	[self updateOffsetLabel];

	UIButtonConfiguration *lc = [UIButtonConfiguration grayButtonConfiguration];
	lc.title = RLL(@"Reload Lyrics");
	__weak typeof(self) weakReload = self;
	[_stack addArrangedSubview:[UIButton buttonWithConfiguration:lc primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
		RLClearCache();
		[RLStore.shared refetch:YES];
		[weakReload dismissViewControllerAnimated:YES completion:nil];
	}]]];

	UIButtonConfiguration *canvasConf = [UIButtonConfiguration grayButtonConfiguration];
	canvasConf.title = RLL(@"Reload Canvas");
	[_stack addArrangedSubview:[UIButton buttonWithConfiguration:canvasConf primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
		RLCanvasReload();
		[weakReload dismissViewControllerAnimated:YES completion:nil];
	}]]];

	UIButtonConfiguration *pc = [UIButtonConfiguration grayButtonConfiguration];
	pc.title = RLL(@"Replay from Start (for recording)");
	[_stack addArrangedSubview:[UIButton buttonWithConfiguration:pc primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
		[weakReload dismissViewControllerAnimated:YES completion:^{ RLReplay(); }];
	}]]];

	UIButtonConfiguration *rc = [UIButtonConfiguration grayButtonConfiguration];
	rc.title = RLL(@"Reset to Defaults");
	rc.baseForegroundColor = UIColor.systemRedColor;
	__weak typeof(self) weakSelf = self;
	[_stack addArrangedSubview:[UIButton buttonWithConfiguration:rc primaryAction:[UIAction actionWithHandler:^(UIAction *a) { [weakSelf confirmReset]; }]]];

	UILabel *hint = [UILabel new];
	hint.text = RLL(@"Lyrics late? Tap +. Early? Tap −. Shake the device to open this sheet.");
	hint.numberOfLines = 0;
	hint.font = [UIFont systemFontOfSize:13];
	hint.textColor = UIColor.secondaryLabelColor;
	[_stack addArrangedSubview:hint];

	UIButtonConfiguration *cc = [UIButtonConfiguration plainButtonConfiguration];
	cc.title = RLL(@"Based on Radiant Lyrics (radiant-lyrics.org) by meowarex");
	cc.contentInsets = NSDirectionalEdgeInsetsZero;
	cc.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attrs) {
		NSMutableDictionary *d = [attrs mutableCopy];
		d[NSFontAttributeName] = [UIFont systemFontOfSize:12];
		return d;
	};
	cc.baseForegroundColor = UIColor.secondaryLabelColor;
	UIButton *credit = [UIButton buttonWithConfiguration:cc primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
		[UIApplication.sharedApplication openURL:[NSURL URLWithString:@"https://radiant-lyrics.org"] options:@{} completionHandler:nil];
	}]];
	credit.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
	[_stack addArrangedSubview:credit];
}

void RLResetSettings(void) {
	NSMutableArray<NSString *> *keys = [NSMutableArray array];
	for (NSString *k in RLDefaults.dictionaryRepresentation)
		if ([k hasPrefix:@"rl."]) [keys addObject:[k substringFromIndex:3]];
	for (NSString *k in keys) [RLDefaults removeObjectForKey:[@"rl." stringByAppendingString:k]];
	for (NSString *k in keys) RLSettingsChanged(k);
}

- (void)confirmReset {
	UIAlertController *ac = [UIAlertController alertControllerWithTitle:RLL(@"Reset all settings?") message:nil preferredStyle:UIAlertControllerStyleAlert];
	[ac addAction:[UIAlertAction actionWithTitle:RLL(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
	__weak typeof(self) weakSelf = self;
	[ac addAction:[UIAlertAction actionWithTitle:RLL(@"Reset") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
		RLResetSettings();
		[weakSelf build];
	}]];
	[self presentViewController:ac animated:YES completion:nil];
}

- (void)updateOffsetLabel {
	_offsetLabel.text = [NSString stringWithFormat:RLL(@"Sync Offset  %+.0fms"), RLNum(@"offsetMs", 0)];
}

- (UILabel *)row:(NSString *)text control:(UIView *)control {
	UILabel *l = [UILabel new];
	l.text = text;
	l.font = [UIFont systemFontOfSize:16];
	l.numberOfLines = 0;
	[l setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
	[control setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
	UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[ l, control ]];
	row.spacing = 12;
	row.alignment = UIStackViewAlignmentCenter;
	[_stack addArrangedSubview:row];
	return l;
}

- (void)showRoman {
	BOOL on = RLBool(@"romanize", NO);
	[UIView animateWithDuration:0.25 animations:^{
		for (UIView *r in self->_romanRows) r.hidden = !on;
	}];
}

- (UIView *)toggle:(NSString *)key title:(NSString *)title def:(BOOL)def {
	UISwitch *sw = [UISwitch new];
	sw.on = RLBool(key, def);
	__weak typeof(self) weak = self;
	__weak UISwitch *weakSw = sw;
	[sw addAction:[UIAction actionWithHandler:^(UIAction *a) {
		RLSet(key, @(weakSw.on));
		RLSettingsChanged(key);
		if ([key isEqualToString:@"romanize"]) [weak showRoman];
	}] forControlEvents:UIControlEventValueChanged];
	return [self row:title control:sw].superview;
}

- (void)slider:(NSString *)key title:(NSString *)title min:(float)min max:(float)max def:(float)def {
	UISlider *sl = [UISlider new];
	sl.minimumValue = min;
	sl.maximumValue = max;
	sl.value = RLNum(key, def);
	[sl.widthAnchor constraintEqualToConstant:160].active = YES;
	[sl addAction:[UIAction actionWithHandler:^(UIAction *a) { RLSet(key, @(sl.value)); }] forControlEvents:UIControlEventValueChanged];
	[sl addAction:[UIAction actionWithHandler:^(UIAction *a) {
		RLSettingsChanged(key);
	}] forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
	[self row:title control:sl];
}
@end

#pragma mark - Lyrics view

@interface RLLyricsView () <UIScrollViewDelegate>
- (void)tick;
@end

@interface RLDisplayProxy : NSObject
@property (nonatomic, weak) RLLyricsView *target;
@end
@implementation RLDisplayProxy
- (void)tick:(CADisplayLink *)link { [_target tick]; }
@end

@implementation RLLyricsView {
	UIScrollView *_scroll;
	CAGradientLayer *_fade;
	NSArray<RLLine *> *_lines;
	NSMutableArray<RLLineView *> *_lineViews;
	NSMutableIndexSet *_activeSet;
	RLDotsView *_dots;
	NSInteger _focus, _brk;
	BOOL _brkOpen;
	CGSize _builtSize;
	UIEdgeInsets _insets;
	CGFloat _tidalAlpha, _nativeSize, _nativeMargin, _anchor, _gap, _tidalCS, _tidalOff, _tidalPad;
	BOOL _measured, _unsynced;
	BOOL _dragging;
	double _lastUserScroll, _tidalAt;
	CADisplayLink *_link;
	UITextView *_credit;
	UIView<RLStage> *_stage;
}

static void RLTextLayers(CALayer *layer, CALayer *root, NSMutableArray<NSValue *> *out, int depth) {
	if (depth > 14) return;
	for (CALayer *l in layer.sublayers) {
		CGRect r = [l convertRect:l.bounds toLayer:root];
		if (l.contents && r.size.height >= 14 && r.size.height <= 300 && r.size.width >= 20) [out addObject:[NSValue valueWithCGRect:r]];
		RLTextLayers(l, root, out, depth + 1);
	}
}

static BOOL RLMeasureNative(UIScrollView *tidal, CGFloat *size, CGFloat *margin) {
	NSMutableArray<NSValue *> *rects = [NSMutableArray array];
	RLTextLayers(tidal.layer, tidal.layer, rects, 0);
	NSCountedSet *heights = [NSCountedSet set];
	CGFloat minX = CGFLOAT_MAX;
	for (NSValue *v in rects) {
		[heights addObject:@(round(v.CGRectValue.size.height))];
		minX = MIN(minX, CGRectGetMinX(v.CGRectValue));
	}
	CGFloat line = 0;
	for (NSNumber *h in heights)
		if ([heights countForObject:h] >= 3 && (!line || h.doubleValue < line)) line = h.doubleValue;
	NSString *sample = [[RLStore.shared.lines.firstObject.main valueForKey:@"text"] componentsJoinedByString:@""];
	CGFloat ratio = ceil([sample.length ? sample : @"Ag" sizeWithAttributes:@{ NSFontAttributeName: [UIFont fontWithName:@"SquareSansDisplay-Bold" size:100] ?: [UIFont systemFontOfSize:100 weight:UIFontWeightBold] }].height) / 100;
	CGFloat s = line / ratio;
	RLLog(@"native lyrics: %lu layers, line height %.1f -> font %.1f, margin %.1f", (unsigned long)rects.count, line, s, minX);
	if (s < 16 || s > 48) return NO;
	*size = s;
	*margin = minX >= 8 && minX <= 60 ? minX : 24;
	return YES;
}

static RLLyricsView *gCache;

+ (instancetype)attachTo:(UIScrollView *)tidal {
	RLLyricsView *v = gCache ?: [[self alloc] initWithFrame:tidal.frame];
	gCache = v;
	CGFloat size = 0, margin = 0;
	if (!v->_measured && RLMeasureNative(tidal, &size, &margin)) {
		v->_measured = YES;
		if (fabs(size - v->_nativeSize) > 0.5 || fabs(margin - v->_nativeMargin) > 0.5) v->_builtSize = CGSizeZero;
		v->_nativeSize = size;
		v->_nativeMargin = margin;
		RLSet(@"nativeSize", @(size));
		RLSet(@"nativeMargin", @(margin));
	}
	if (!v->_nativeSize) v->_nativeSize = 28, v->_nativeMargin = 24;
	v->_focus = -2;
	v->_lastUserScroll = 0;
	v.transform = CGAffineTransformIdentity;
	v.frame = tidal.frame;
	v->_tidal = tidal;
	v->_tidalAlpha = tidal.alpha > 0.01 ? tidal.alpha : 1;
	v->_insets = tidal.adjustedContentInset;
	[tidal.superview insertSubview:v aboveSubview:tidal];
	tidal.alpha = 0;
	[v reload];
	return v;
}

RLLyricsView *RLLyricsPrebuild(void) {
	double size = RLNum(@"nativeSize", 0);
	if (gCache || size <= 0) return gCache;
	RLLyricsView *v = [[RLLyricsView alloc] initWithFrame:UIScreen.mainScreen.bounds];
	v->_nativeSize = size;
	v->_nativeMargin = RLNum(@"nativeMargin", 24);
	gCache = v;
	[v reload];
	return v;
}

- (void)detach {
	self.tidal.alpha = _tidalAlpha;
	[_link invalidate];
	_link = nil;
	[self removeFromSuperview];
}

- (instancetype)initWithFrame:(CGRect)frame {
	if ((self = [super initWithFrame:frame])) {
		_lineViews = [NSMutableArray array];
		_activeSet = [NSMutableIndexSet indexSet];
		_focus = -2;
		_brk = -1;
		_scroll = [[UIScrollView alloc] initWithFrame:self.bounds];
		_scroll.delegate = self;
		_scroll.showsVerticalScrollIndicator = NO;
		_scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
		[_scroll addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapLyrics:)]];
		[self addSubview:_scroll];
		_fade = [CAGradientLayer layer];
		_fade.colors = @[ (id)UIColor.clearColor.CGColor, (id)UIColor.whiteColor.CGColor, (id)UIColor.whiteColor.CGColor, (id)UIColor.clearColor.CGColor ];
		self.layer.mask = _fade;
	}
	return self;
}

- (void)dealloc { [_link invalidate]; }

- (void)didMoveToWindow {
	[super didMoveToWindow];
	[_link invalidate];
	_link = nil;
	if (!self.window) return;
	RLDisplayProxy *proxy = [RLDisplayProxy new];
	proxy.target = self;
	_link = [CADisplayLink displayLinkWithTarget:proxy selector:@selector(tick:)];
	_link.preferredFrameRateRange = CAFrameRateRangeMake(30, 60, 60);
	[_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (CGFloat)anchorY {
	UIWindow *w = self.window;
	CGFloat headerBottom = (w ? w.safeAreaInsets.top : 47) + 184 - (w ? [self convertPoint:CGPointZero toView:nil].y : 0);
	return MAX(40, MIN(MAX(_insets.top, headerBottom), self.bounds.size.height * 0.5));
}

- (void)layoutSubviews {
	[super layoutSubviews];
	_scroll.frame = self.bounds;
	CGFloat a = [self anchorY];
	BOOL moved = fabs(a - _anchor) > 1;
	if (moved) _anchor = a;
	CGFloat h = MAX(1, self.bounds.size.height);
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	_fade.frame = self.bounds;
	_fade.locations = @[ @0, @(MIN(0.45, (_insets.top + 36) / h)), @(MAX(0.55, 1 - (_insets.bottom + 60) / h)), @1 ];
	[CATransaction commit];
	// only width changes the line wrapping; TIDAL animates height and position every frame while
	// the cover resizes, and rebuilding every line for that dropped frames
	if (self.bounds.size.width != _builtSize.width) [self rebuild];
	else if (moved || self.bounds.size.height != _builtSize.height) {
		_builtSize = self.bounds.size;
		[self relayout];
		if (_focus >= 0 && !_dragging && _lastUserScroll == 0) [self scrollToFocus:NO bounce:NO];
	}
}

static void RLControlsTop(CALayer *layer, CALayer *root, id skip, CGFloat h, CGFloat *top, int depth) {
	if (depth > 16) return;
	for (CALayer *l in layer.sublayers) {
		if (l.hidden || l.opacity < 0.05 || l == root || l.delegate == skip) continue;
		if (l.contents) {
			CGRect r = [l convertRect:l.bounds toLayer:root];
			if (r.size.height >= 10 && r.size.height <= 120 && r.size.width >= 10 && CGRectGetMinY(r) > h * 0.45 && CGRectGetMinY(r) < h) *top = MIN(*top, CGRectGetMinY(r));
		}
		RLControlsTop(l, root, skip, h, top, depth + 1);
	}
}

- (CGFloat)controlsTop {
	CGFloat h = self.bounds.size.height, top = h + 100;
	UIView *hv = RLPlayerView();
	if (hv) RLControlsTop(hv.layer, self.layer, self.tidal, h, &top, 0);
	static CGFloat last;
	if (fabs(top - last) > 1) last = top, RLLog(@"controls top %.0f of %.0f", top, h);
	return top;
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
	// TIDAL's SwiftUI controls aren't UIViews above us, so only claim touches between the mask's fades
	CGFloat h = self.bounds.size.height;
	if (point.y < [_fade.locations[1] doubleValue] * h || point.y > [_fade.locations[2] doubleValue] * h) return nil;
	if (point.y > [self controlsTop] - 32) return nil;
	if (_stage) return _credit && CGRectContainsPoint(_credit.frame, point) ? [super hitTest:point withEvent:event] : nil;
	UIView *hit = [super hitTest:point withEvent:event];
	if (!hit || _scroll.isDecelerating) return hit;
	CGPoint p = [self convertPoint:point toView:_scroll];
	if (_credit && CGRectContainsPoint(_credit.frame, p)) return hit;
	for (RLLineView *lv in _lineViews)
		if (CGRectContainsPoint(CGRectInset(lv.frame, -8, -12), p)) return hit;
	return nil;
}

- (void)reload {
	if (RLStore.shared.lines == _lines) return;
	_lines = RLStore.shared.lines;
	[self rebuild];
}

- (void)rebuild {
	for (UIView *v in _lineViews) [v removeFromSuperview];
	[_lineViews removeAllObjects];
	[_activeSet removeAllIndexes];
	[_dots removeFromSuperview];
	_dots = nil;
	[_credit removeFromSuperview];
	_credit = nil;
	[_stage removeFromSuperview];
	_stage = nil;
	_scroll.hidden = NO;
	_brk = -1;
	_brkOpen = NO;
	_focus = -2;
	_unsynced = [[_lines valueForKeyPath:@"@max.start"] doubleValue] <= 0;
	_builtSize = self.bounds.size;
	if (!_lines.count || _builtSize.width <= 0) { _scroll.contentSize = CGSizeZero; return; }

	CGFloat size = _nativeSize * RLNum(@"fontScale", 1.14), margin = _nativeMargin, width = _builtSize.width - 2 * margin;
	_gap = _nativeSize * 1.145 * RLNum(@"lineGap", 1);
	NSInteger style = (NSInteger)RLNum(@"style", 2);
	if (style >= 3 && !_unsynced) {
		RLStore *st = RLStore.shared;
		_stage = style == 3 ? RLStarsMake(_lines, self.bounds) : RLInkMake(_lines, self.bounds, st.duration, [NSString stringWithFormat:@"%@\n%@", st.title, st.artist]);
		_stage.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
		[self insertSubview:_stage aboveSubview:_scroll];
		_scroll.hidden = YES;
	} else {
		for (RLLine *line in _lines) {
			RLLineView *lv = [[RLLineView alloc] initWithLine:line width:width size:size];
			lv.layer.position = CGPointMake(line.right ? margin + width : margin, 0);
			[_lineViews addObject:lv];
		}
		_dots = [[RLDotsView alloc] initWithSize:size];
		_dots.hidden = YES;
		[_scroll addSubview:_dots];
	}
	NSAttributedString *credit = RLCredit(_lines);
	if (credit) {
		NSMutableAttributedString *text = [credit mutableCopy];
		[text addAttributes:@{ NSFontAttributeName: RLLyricFont(RLFontCredit, 12), NSForegroundColorAttributeName: [UIColor colorWithWhite:1 alpha:0.4] } range:NSMakeRange(0, text.length)];
		_credit = [UITextView new];
		_credit.editable = NO;
		_credit.scrollEnabled = NO;
		_credit.backgroundColor = UIColor.clearColor;
		_credit.textContainerInset = UIEdgeInsetsZero;
		_credit.textContainer.lineFragmentPadding = 0;
		_credit.linkTextAttributes = @{ NSForegroundColorAttributeName: [UIColor colorWithWhite:1 alpha:0.5], NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle) };
		_credit.attributedText = text;
		// sizeThatFits on an unsized UITextView is too tall and lifts the credit mid-screen
		CGFloat creditH = ceil([text boundingRectWithSize:CGSizeMake(width, CGFLOAT_MAX) options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading context:nil].size.height);
		_credit.frame = CGRectMake(margin, 0, width, creditH);
		// don't clip fallback glyphs
		_credit.clipsToBounds = NO;
		[_stage ? self : _scroll addSubview:_credit];
	}
	[self relayout];
	[self tick];
}

- (void)retranslate {
	BOOL changed = NO;
	for (RLLineView *lv in _lineViews) changed |= [lv refreshTr];
	if (!changed) return;
	RLEase(0.5, ^{
		[self relayout];
		if (self->_focus >= 0 && !self->_dragging && self->_lastUserScroll == 0) [self scrollToFocus:NO bounce:NO];
	});
}

- (void)restart {
	_dragging = NO;
	_lastUserScroll = 0;
	[self rebuild];
}

- (void)relayout {
	if (_stage) {
		CGRect f = _credit.frame;
		UIWindow *w = self.window;
		CGFloat bottom = [_fade.locations[2] doubleValue] * self.bounds.size.height;
		if (w) bottom = MIN(bottom, [self convertPoint:CGPointMake(0, w.bounds.size.height - w.safeAreaInsets.bottom - 52) fromView:nil].y);
		_credit.frame = (CGRect){ CGPointMake(f.origin.x, bottom - f.size.height), f.size };
		return;
	}
	CGFloat y = _anchor;
	for (NSUInteger i = 0; i < _lineViews.count; i++) {
		RLLineView *lv = _lineViews[i];
		if (_brkOpen && (NSInteger)i == _brk) {
			CGSize s = _dots.bounds.size;
			CGRect f = { CGPointMake(lv.line.right ? lv.layer.position.x - s.width : lv.layer.position.x, y), s };
			[UIView performWithoutAnimation:^{ self->_dots.frame = f; }];
			y += s.height + _gap;
		}
		lv.top = y;
		lv.bounds = CGRectMake(0, 0, lv.bounds.size.width, lv.height);
		lv.layer.position = CGPointMake(lv.layer.position.x, y + lv.height / 2);
		y += lv.height + _gap;
	}
	// credit sits right under the last line
	if (_credit) {
		_credit.frame = (CGRect){ CGPointMake(_credit.frame.origin.x, y), _credit.frame.size };
		y += _credit.frame.size.height;
	}
	CGFloat pad = MAX(_insets.bottom + 120, _tidalPad - 40) - (!_credit ? 0 : _tidalPad > 300 ? 80 : 36);
	_scroll.contentSize = CGSizeMake(_builtSize.width, MAX(_builtSize.height, y + pad));
}

- (void)scrollToFocus:(BOOL)animated bounce:(BOOL)bounce {
	CGFloat h = _scroll.bounds.size.height;
	RLLineView *lv = _focus >= 0 ? _lineViews[_focus] : nil;
	CGFloat y = _brkOpen && _focus == _brk ? CGRectGetMidY(_dots.frame) - h * 0.4 : lv ? lv.top + lv.height / 2 - h * 0.4 : 0;
	y = MAX(0, MIN(y, _scroll.contentSize.height - h));
	if (!animated) { _scroll.contentOffset = CGPointMake(0, y); return; }
	if (bounce) { [self bounceTo:y]; return; }
	[UIView animateWithDuration:0.8 delay:0 usingSpringWithDamping:1 initialSpringVelocity:0
	                    options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
	                 animations:^{ self->_scroll.contentOffset = CGPointMake(0, y); } completion:nil];
}

- (void)bounceTo:(CGFloat)y {
	CGFloat cur = (_scroll.layer.presentationLayer ?: _scroll.layer).bounds.origin.y, delta = y - cur, h = _scroll.bounds.size.height;
	[_scroll.layer removeAllAnimations];
	[UIView performWithoutAnimation:^{ self->_scroll.contentOffset = CGPointMake(0, y); }];
	if (fabs(delta) < 2) return;
	static NSUInteger n;
	NSString *key = [NSString stringWithFormat:@"bounce%lu", (unsigned long)++n];
	CAMediaTimingFunction *curve = [CAMediaTimingFunction functionWithControlPoints:0.41 :0 :0.12 :0.99];
	CFTimeInterval now = CACurrentMediaTime();
	CGFloat top = MIN(cur, y) - 60, bottom = MAX(cur, y) + h + 60;
	CABasicAnimation *(^wave)(NSInteger) = ^CABasicAnimation *(NSInteger i) {
		CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"position.y"];
		a.additive = YES;
		a.fromValue = @(delta);
		a.toValue = @0;
		a.duration = 0.4;
		a.beginTime = now + MAX(0, i - self->_focus) * 0.03;
		a.fillMode = kCAFillModeBackwards;
		a.timingFunction = curve;
		return a;
	};
	for (NSInteger i = 0; i < (NSInteger)_lineViews.count; i++) {
		RLLineView *lv = _lineViews[i];
		if (lv.top + lv.height < top || lv.top > bottom) continue;
		[lv.layer addAnimation:wave(i) forKey:key];
	}
	// credit moves with the last line as one piece, not jumping or trailing on its own
	if (_credit && CGRectGetMaxY(_credit.frame) >= top && _credit.frame.origin.y <= bottom) [_credit.layer addAnimation:wave((NSInteger)_lineViews.count - 1) forKey:key];
}

- (BOOL)followTidal {
	UIScrollView *t = self.tidal;
	if (!t || t.superview != self.superview) return NO;
	if (!CGSizeEqualToSize(self.bounds.size, t.bounds.size)) self.bounds = (CGRect){ CGPointZero, t.bounds.size };
	if (!CGPointEqualToPoint(self.center, t.center)) self.center = t.center;
	if (!CGAffineTransformEqualToTransform(self.transform, t.transform)) self.transform = t.transform;
	if (t.alpha > 0) t.alpha = 0;
	NSArray *subs = self.superview.subviews;
	NSUInteger i = [subs indexOfObjectIdenticalTo:t];
	if (i + 1 >= subs.count || subs[i + 1] != self) [self.superview insertSubview:self aboveSubview:t];
	if (!UIEdgeInsetsEqualToEdgeInsets(t.adjustedContentInset, _insets)) {
		_insets = t.adjustedContentInset;
		if (_focus >= 0) _focus = -3;
	}
	if (fabs([self anchorY] - _anchor) > 1) [self setNeedsLayout];
	if (t.contentSize.height != _tidalCS || (!_tidalPad && t.contentOffset.y != _tidalOff) || CACurrentMediaTime() - _tidalAt > 1) [self measureTidalPad:t];
	return YES;
}

- (void)measureTidalPad:(UIScrollView *)t {
	_tidalAt = CACurrentMediaTime();
	_tidalCS = t.contentSize.height;
	_tidalOff = t.contentOffset.y;
	NSMutableArray<NSValue *> *rects = [NSMutableArray array];
	RLTextLayers(t.layer, t.layer, rects, 0);
	CGFloat bottom = 0;
	for (NSValue *v in rects) bottom = MAX(bottom, CGRectGetMaxY(v.CGRectValue));
	CGFloat pad = bottom >= _tidalCS - t.bounds.size.height ? _tidalCS - bottom : 0;
	if (fabs(pad - _tidalPad) < 1) return;
	if (pad < _tidalPad && _lastUserScroll > 0 && !_dragging && !_unsynced) _lastUserScroll = 0;
	_tidalPad = pad;
	RLLog(@"tidal pad %.0f (content %.0f)", pad, _tidalCS);
	if (_focus >= 0) _focus = -3;
	[self relayout];
}

- (void)tick {
	if (![self followTidal]) { [self detach]; return; }
	CGFloat shown = RLStore.shared.between ? 0 : 1;
	if (_stage) {
		if (_stage.alpha != shown) [UIView animateWithDuration:0.25 animations:^{ self->_stage.alpha = self->_credit.alpha = shown; }];
		[_stage tick:RLStore.shared.now playing:RLStore.shared.playing];
		return;
	}
	if (_scroll.alpha != shown) [UIView animateWithDuration:0.25 animations:^{ self->_scroll.alpha = shown; }];
	double t = _unsynced ? -1 : RLStore.shared.now, now = CACurrentMediaTime();

	NSMutableIndexSet *active = [NSMutableIndexSet indexSet];
	NSInteger last = -1, brk = -1;
	double sungTo = 0, bs = 0, be = 0;
	BOOL dots = RLBool(@"dots", YES);
	for (NSUInteger i = 0; i < _lineViews.count; i++) {
		RLLine *l = _lineViews[i].line;
		double next = i + 1 < _lineViews.count ? _lineViews[i + 1].line.start : INFINITY;
		if (t >= l.start && t < MAX(l.end, MIN(l.end + 2.5, next))) [active addIndex:i];
		if (t >= l.start) last = i;
		if (dots && brk < 0 && t >= sungTo && t < l.start && l.start - sungTo >= kBreakMin) brk = i, bs = sungTo, be = l.start;
		sungTo = MAX(sungTo, l.end);
	}
	if (brk >= 0) [active removeAllIndexes];
	BOOL open = brk >= 0 && t < be - kBreakClose, moved = open != _brkOpen || (open && brk != _brk);
	_brk = brk;
	_brkOpen = open;
	_dots.hidden = !open;
	if (open) [_dots update:t from:bs to:be];
	__block BOOL grew = NO, shrank = NO;
	[_activeSet enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
		if ([active containsIndex:i]) return;
		RLLineView *lv = self->_lineViews[i];
		CGFloat before = lv.height;
		lv.active = NO;
		shrank |= lv.height != before;
	}];
	CGFloat glow = RLNum(@"glow", 0.6);
	NSInteger style = (NSInteger)RLNum(@"style", 2);
	[active enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
		RLLineView *lv = self->_lineViews[i];
		CGFloat before = lv.height;
		lv.active = YES;
		grew |= lv.height != before;
		[lv update:t glow:glow style:style];
	}];
	_activeSet = active;
	for (RLLineView *lv in _lineViews) [lv move:t on:style == 2];

	static const CGFloat kBlurEm[] = { 0, 0.035, 0.05, 0.06, 0.07 };
	BOOL blur = RLBool(@"blurInactive", YES) && !_dragging && _lastUserScroll == 0 && (last >= 0 || brk >= 0);
	NSInteger from = active.count ? (NSInteger)active.firstIndex : last;
	for (NSUInteger i = 0; i < _lineViews.count; i++) {
		NSInteger d = brk >= 0 ? MIN(4, (NSInteger)i >= brk ? (NSInteger)i - brk + open : brk - (NSInteger)i)
		            : [active containsIndex:i] || (NSInteger)i == from ? 0 : active.count ? MIN(4, labs((NSInteger)i - from)) : 4;
		[_lineViews[i] setBlurEm:blur ? kBlurEm[d] : 0];
	}
	if (grew || shrank || moved) {
		RLEase(grew || open ? 0.5 : 0.3, ^{ [self relayout]; });
		if (_focus >= 0 && !_dragging && _lastUserScroll == 0) [self scrollToFocus:YES bounce:NO];
	}

	CGFloat y = _scroll.contentOffset.y, h = _scroll.bounds.size.height;
	for (RLLineView *lv in _lineViews) {
		BOOL near = lv.top + lv.height >= y - h && lv.top <= y + 2 * h;
		if (near && !lv.superview) [_scroll insertSubview:lv atIndex:0];
		else if (!near && lv.superview) [lv removeFromSuperview];
		[lv setDrawn:near];
	}

	NSInteger focus = brk >= 0 ? brk : active.count ? (NSInteger)active.firstIndex : last;
	if (_lastUserScroll > 0 && !_dragging && !_unsynced && now - _lastUserScroll > 3) { _lastUserScroll = 0; _focus = -3; }
	if (focus != _focus && !_dragging && _lastUserScroll == 0) {
		BOOL animated = _focus != -2;
		BOOL next = RLBool(@"bounce", YES) && _focus >= 0 && focus > _focus && focus - _focus <= 2 && active.count <= 1;
		_focus = focus;
		[self scrollToFocus:animated bounce:next];
	}
}

- (void)tapLyrics:(UITapGestureRecognizer *)g {
	if (_unsynced) return;
	CGPoint p = [g locationInView:_scroll];
	for (RLLineView *lv in _lineViews)
		if (CGRectContainsPoint(CGRectInset(lv.frame, -8, -12), p)) {
			[RLStore.shared seek:lv.line.start + 0.01];
			_lastUserScroll = 0;
			_focus = -3;
			return;
		}
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)s { _dragging = YES; }
- (void)scrollViewDidEndDragging:(UIScrollView *)s willDecelerate:(BOOL)d {
	_dragging = NO;
	_lastUserScroll = CACurrentMediaTime();
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)s { _lastUserScroll = CACurrentMediaTime(); }
@end

void RLOpenSettings(UIViewController *from) {
	while (from.presentedViewController) from = from.presentedViewController;
	if ([from isKindOfClass:UINavigationController.class] && [((UINavigationController *)from).viewControllers.firstObject isKindOfClass:RLSettingsViewController.class]) return;
	UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[RLSettingsViewController new]];
	nav.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
	if (@available(iOS 17.0, *)) nav.sheetPresentationController.traitOverrides.userInterfaceStyle = UIUserInterfaceStyleDark;
	nav.sheetPresentationController.detents = @[ UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent ];
	nav.sheetPresentationController.prefersGrabberVisible = YES;
	[from presentViewController:nav animated:YES completion:nil];
}
