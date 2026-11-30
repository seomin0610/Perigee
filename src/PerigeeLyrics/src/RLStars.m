// Constellations ported from AETHER (Constellations.kt, WordTiming.kt), GPL-3.0.
#import "RL.h"
#import "RLSky.h"

static BOOL RLUnspaced(unichar c) {
	return (c >= 0x3400 && c <= 0x9FFF) || (c >= 0x3040 && c <= 0x30FF) || (c >= 0x3000 && c <= 0x303F) || (c >= 0xFF00 && c <= 0xFFEF) || (c >= 0xF900 && c <= 0xFAFF) || (c >= 0x0E00 && c <= 0x0E7F);
}

static BOOL RLPunct(unichar c) { return [NSCharacterSet.punctuationCharacterSet characterIsMember:c]; }

static double RLSyllables(NSString *word) {
	static NSString *vowels = @"aeiouyàáâãäåæèéêëìíîïòóôõöøùúûüýÿœ";
	NSString *w = word.lowercaseString;
	NSMutableString *letters = [NSMutableString string];
	NSInteger groups = 0;
	BOOL inVowel = NO;
	for (NSUInteger i = 0; i < w.length; i++) {
		unichar c = [w characterAtIndex:i];
		if (![NSCharacterSet.letterCharacterSet characterIsMember:c]) continue;
		[letters appendFormat:@"%C", c];
		if ((c >= 0xAC00 && c <= 0xD7A3) || RLUnspaced(c)) { groups++; inVowel = NO; continue; }
		BOOL v = [vowels rangeOfCharacterFromSet:[NSCharacterSet characterSetWithRange:NSMakeRange(c, 1)]].location != NSNotFound;
		if (v && !inVowel) groups++;
		inVowel = v;
	}
	if (groups > 1 && [letters hasSuffix:@"e"] && ![letters hasSuffix:@"le"] && letters.length > 3) groups--;
	return MAX(1, groups);
}

static NSArray<NSValue *> *RLPieces(NSString *word) {
	NSMutableArray<NSValue *> *out = [NSMutableArray array];
	NSUInteger i = 0, n = word.length;
	while (i < n) {
		NSUInteger from = i;
		unichar c = [word characterAtIndex:i];
		if (RLUnspaced(c) && !RLPunct(c)) {
			i++;
			while (i < n && (CFStringIsSurrogateLowCharacter([word characterAtIndex:i]) || [NSCharacterSet.nonBaseCharacterSet characterIsMember:[word characterAtIndex:i]] || RLPunct([word characterAtIndex:i]))) i++;
		} else {
			while (i < n && !(RLUnspaced([word characterAtIndex:i]) && !RLPunct([word characterAtIndex:i]))) i++;
		}
		NSRange r = NSMakeRange(from, i - from);
		BOOL onlyPunct = YES;
		for (NSUInteger k = r.location; k < NSMaxRange(r); k++) onlyPunct &= RLPunct([word characterAtIndex:k]);
		if (out.count && onlyPunct) {
			NSRange prev = out.lastObject.rangeValue;
			out[out.count - 1] = [NSValue valueWithRange:NSMakeRange(prev.location, NSMaxRange(r) - prev.location)];
		} else [out addObject:[NSValue valueWithRange:r]];
	}
	return out;
}

NSArray<RLSyl *> *RLUnits(RLLine *l, double next, BOOL split, double *endOut) {
	NSMutableString *text = [NSMutableString string];
	NSMutableArray<NSNumber *> *offs = [NSMutableArray array];
	double lo = INFINITY, hi = -INFINITY;
	for (RLSyl *s in l.main) {
		[offs addObject:@(text.length)];
		[text appendString:s.text];
		lo = MIN(lo, s.start), hi = MAX(hi, s.start);
	}
	static NSRegularExpression *re;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ re = [NSRegularExpression regularExpressionWithPattern:@"\\S+" options:0 error:nil]; });
	NSArray<NSTextCheckingResult *> *ms = [re matchesInString:text options:0 range:NSMakeRange(0, text.length)];
	if (endOut) *endOut = l.start;
	if (!ms.count) return @[];
	NSUInteger n = ms.count;
	NSUInteger (^sylAt)(NSUInteger) = ^NSUInteger(NSUInteger pos) {
		NSUInteger k = 0;
		for (NSUInteger j = 0; j < offs.count && offs[j].unsignedIntegerValue <= pos; j++) k = j;
		return k;
	};
	BOOL timed = hi - lo > 0.001;
	for (NSTextCheckingResult *m in ms) timed &= [offs containsObject:@(m.range.location)];
	double starts[n], weights[n], total = 0;
	for (NSUInteger i = 0; i < n; i++) {
		NSString *w = [text substringWithRange:ms[i].range];
		NSString *prev = i ? [text substringWithRange:ms[i - 1].range] : nil;
		weights[i] = RLSyllables(w) + (prev && [@",;:.!?—–" containsString:[prev substringFromIndex:prev.length - 1]] ? 0.5 : 0);
		total += weights[i];
	}
	double window = l.end > l.start ? l.end - l.start : isfinite(next) && next > l.start ? (next - l.start) * 0.85 : total * 0.3;
	double span = MIN(window, total * 0.38), last = l.start, before = 0;
	for (NSUInteger i = 0; i < n; i++) {
		if (timed) starts[i] = last = MAX(last, l.main[sylAt(ms[i].range.location)].start);
		else starts[i] = l.start + span * before / total, before += weights[i];
	}
	last = starts[n - 1];
	double end = timed ? (l.end > last ? l.end : last + RLSyllables([text substringWithRange:ms[n - 1].range]) * 0.3) : l.start + span;
	end = isfinite(next) && next > last ? MAX(MIN(end, next), last) : MAX(end, last);
	if (endOut) *endOut = end;

	NSMutableArray<RLSyl *> *out = [NSMutableArray array];
	for (NSUInteger i = 0; i < n; i++) {
		NSRange wr = ms[i].range;
		NSString *word = [text substringWithRange:wr];
		BOOL unspaced = NO;
		for (NSUInteger k = 0; k < word.length && !unspaced; k++) unspaced = RLUnspaced([word characterAtIndex:k]);
		if (!split || !unspaced) { [out addObject:RLMakeSyl(word, starts[i], i + 1 < n ? starts[i + 1] : end)]; continue; }
		double until = i + 1 < n ? starts[i + 1] : end;
		NSArray<NSValue *> *pieces = RLPieces(word);
		for (NSUInteger j = 0; j < pieces.count; j++) {
			NSRange pr = pieces[j].rangeValue;
			double at = starts[i] + MAX(0, until - starts[i]) * j / pieces.count;
			if (timed) {
				NSUInteger pos = wr.location + pr.location, k = sylAt(pos), off = offs[k].unsignedIntegerValue;
				RLSyl *s = l.main[k];
				at = s.start + (s.end - s.start) * (double)(pos - off) / MAX(1, s.text.length);
			}
			[out addObject:RLMakeSyl([word substringWithRange:pr], MAX(starts[i], at), until)];
		}
	}
	return out;
}

#pragma mark - Springs

typedef struct { double response, damping; } RLSpring;
static const RLSpring kCameraSpring = { 1.15, 0.78 }, kZoomSpring = { 0.7, 0.82 }, kPopSpring = { 0.52, 0.62 }, kBloomSpring = { 0.38, 0.82 }, kFadeSpring = { 0.34, 1 }, kDrawSpring = { 0.5, 1 }, kDimSpring = { 0.95, 1 };

static void RLSolve(RLSpring s, double x0, double v0, double t, double *x, double *v) {
	double w = 2 * M_PI / s.response, z = s.damping;
	if (fabs(z - 1) < 1e-5) {
		double b = v0 + w * x0, e = exp(-w * t);
		*x = (x0 + b * t) * e, *v = (b - w * (x0 + b * t)) * e;
		return;
	}
	double wd = w * sqrt(1 - z * z), b = (v0 + z * w * x0) / wd, e = exp(-z * w * t), c = cos(wd * t), sn = sin(wd * t);
	*x = e * (x0 * c + b * sn), *v = e * ((b * wd - x0 * z * w) * c - (x0 * wd + b * z * w) * sn);
}

static double RLProgress(RLSpring s, double t) {
	if (t <= 0) return 0;
	double x, v;
	RLSolve(s, -1, 0, t, &x, &v);
	return 1 + x;
}

typedef struct { double value, velocity, target, from, v0, elapsed, unit; } RLFluid;

static RLFluid RLFluidAt(double v, double unit) { return (RLFluid){ v, 0, v, v, 0, 0, unit }; }

static void RLFluidTo(RLFluid *f, double to) {
	if (to == f->target) return;
	f->from = f->value, f->v0 = f->velocity, f->target = to, f->elapsed = 0;
}

static void RLFluidStep(RLFluid *f, RLSpring s, double dt) {
	f->elapsed += dt;
	double x, v;
	RLSolve(s, f->from - f->target, f->v0, f->elapsed, &x, &v);
	if (fabs(x / f->unit) < 0.5 && fabs(v / f->unit) < 5) f->value = f->target, f->velocity = 0;
	else f->value = f->target + x, f->velocity = v;
}

#pragma mark - Sky

static uint64_t RLMix(uint64_t *state) {
	uint64_t z = (*state += 0x9E3779B97F4A7C15ULL);
	z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
	z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
	return z ^ (z >> 31);
}
static double RLRand(uint64_t *state) { return (RLMix(state) >> 40) / (double)(1 << 24); }

@interface RLStar : NSObject {
@public
	CGPoint at;
	NSString *word;
	double start;
	CALayer *halo, *cross, *bigGlow, *big, *small;
}
@end
@implementation RLStar
@end

@interface RLFigure : NSObject {
@public
	CGPoint centre, nameAt;
	NSArray<RLStar *> *stars;
	NSArray<NSNumber *> *edges;
	NSString *name;
	double start, end, move, want, shown;
	NSInteger prev, track;
	BOOL keep;
	CALayer *root;
	CAShapeLayer *lineGlow, *line;
}
@end
@implementation RLFigure
@end

static NSInteger RLPickSky(NSUInteger k, uint64_t *rnd, NSMutableIndexSet *used) {
	NSMutableArray<NSNumber *> *fresh = [NSMutableArray array], *all = [NSMutableArray array];
	for (NSUInteger c = 0; c < sizeof(kSky) / sizeof(kSky[0]); c++)
		if (kSky[c].n == k) {
			[all addObject:@(c)];
			if (![used containsIndex:c]) [fresh addObject:@(c)];
		}
	NSArray<NSNumber *> *picks = fresh.count ? fresh : all;
	if (!picks.count) return -1;
	NSInteger c = picks[MIN(picks.count - 1, (NSUInteger)(RLRand(rnd) * picks.count))].integerValue;
	[used addIndex:c];
	return c;
}

typedef struct { CGPoint centre; double dev, dir; NSInteger last; } RLTrack;

static BOOL RLLongPart(NSArray<RLLine *> *lines, NSUInteger i) {
	NSUInteger j = i;
	while (j < lines.count && lines[j].right == lines[i].right) j++;
	return (j < lines.count ? lines[j].start : lines[j - 1].end) - lines[i].start >= 6;
}

static NSArray<RLFigure *> *RLChart(NSArray<RLLine *> *lines, CGFloat w, CGFloat h, BOOL real) {
	NSMutableArray<RLFigure *> *figures = [NSMutableArray array];
	NSMutableIndexSet *used = [NSMutableIndexSet indexSet];
	RLTrack tracks[2] = { { CGPointZero, 0, 1, -1 }, { CGPointZero, 0, 1, -1 } };
	NSInteger on = -1;
	for (NSUInteger i = 0; i < lines.count; i++) {
		double next = i + 1 < lines.count ? lines[i + 1].start : INFINITY, end;
		NSArray<RLSyl *> *units = RLUnits(lines[i], next, YES, &end);
		if (!units.count) continue;
		uint64_t rnd = i * 7919 + 17;
		NSInteger voice = lines[i].right;
		if (on < 0) on = voice;
		else if (voice != on && RLLongPart(lines, i)) {
			RLTrack *from = &tracks[on], *to = &tracks[voice];
			if (to->last < 0) {
				double dx = from->dir * cos(from->dev), dy = 0.85 * sin(from->dev), len = hypot(dx, dy), nx = dy / len, ny = -dx / len;
				if (nx * from->dir > 0) nx = -nx, ny = -ny;
				to->centre = CGPointMake(from->centre.x + nx * w * 4.2, from->centre.y + ny * w * 4.2);
				to->dir = -from->dir, to->dev = -from->dev;
			}
			on = voice;
		}
		RLTrack *tr = &tracks[on];
		if (tr->last >= 0) {
			tr->dev = MAX(-1.25, MIN(1.25, tr->dev + (RLRand(&rnd) - 0.5) * 2.1));
			tr->centre.x += tr->dir * cos(tr->dev) * w * 0.95, tr->centre.y += sin(tr->dev) * 0.85 * w * 0.95;
		}
		CGPoint centre = tr->centre;
		NSUInteger k = units.count;
		NSMutableArray<RLStar *> *stars = [NSMutableArray array];
		NSMutableArray<NSNumber *> *edges = [NSMutableArray array];
		RLFigure *f = [RLFigure new];
		NSInteger sky = real ? RLPickSky(k, &rnd, used) : -1;
		if (sky >= 0) {
			const RLSky *c = &kSky[sky];
			CGFloat sc = MIN(c->w > 0.01 ? w * 0.74 / c->w : CGFLOAT_MAX, c->h > 0.01 ? h * 0.36 / c->h : CGFLOAT_MAX), bottom = 0;
			for (NSUInteger j = 0; j < c->n; j++) {
				RLStar *s = [RLStar new];
				s->at = CGPointMake(centre.x + kSkyXY[(c->xy + j) * 2] * sc, centre.y + kSkyXY[(c->xy + j) * 2 + 1] * sc);
				s->word = units[j].text;
				s->start = units[j].start;
				bottom = MAX(bottom, s->at.y - centre.y);
				[stars addObject:s];
			}
			for (NSUInteger e = 0; e < c->e * 2u; e++) [edges addObject:@(kSkyEdges[c->edge * 2 + e])];
			f->name = RLL(@(c->en), @(c->ko));
			f->nameAt = CGPointMake(centre.x, centre.y + bottom + 34);
		} else {
			CGFloat spread = MIN(w * 0.74, k * w * 0.15), y = 0;
			for (NSUInteger j = 0; j < k; j++) {
				CGFloat x = k == 1 ? 0 : -spread / 2 + spread * j / (k - 1) + (RLRand(&rnd) - 0.5) * w * 0.05;
				y = MAX(-h * 0.17, MIN(h * 0.17, y + (RLRand(&rnd) - 0.5) * h * 0.16));
				RLStar *s = [RLStar new];
				s->at = CGPointMake(centre.x + x, centre.y + y);
				s->word = units[j].text;
				s->start = units[j].start;
				[stars addObject:s];
				if (j) [edges addObjectsFromArray:@[ @(j - 1), @(j) ]];
			}
		}
		f->centre = centre;
		f->stars = stars;
		f->edges = edges;
		f->start = lines[i].start;
		f->end = end;
		f->prev = tr->last;
		f->track = on;
		f->move = figures.count && f->prev != (NSInteger)figures.count - 1 ? f->start - MIN(1.8, MAX(0.6, f->start - figures.lastObject->end + 0.6)) : f->start;
		tr->last = figures.count;
		[figures addObject:f];
	}
	return figures;
}

static void RLRadial(CGContextRef c, CGPoint o, CGFloat r, NSArray<NSNumber *> *alphas, NSArray<NSNumber *> *stops) {
	CGFloat comps[16], locs[4];
	for (NSUInteger i = 0; i < alphas.count; i++) comps[i * 4] = comps[i * 4 + 1] = comps[i * 4 + 2] = 1, comps[i * 4 + 3] = alphas[i].doubleValue, locs[i] = stops[i].doubleValue;
	CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
	CGGradientRef g = CGGradientCreateWithColorComponents(cs, comps, locs, alphas.count);
	CGContextDrawRadialGradient(c, g, o, 0, o, r, 0);
	CGGradientRelease(g);
	CGColorSpaceRelease(cs);
}

static void RLBeam(CGContextRef c, CGPoint o, CGFloat half, CGFloat thick, CGFloat alpha, BOOL vertical) {
	CGFloat comps[] = { 1, 1, 1, 0, 1, 1, 1, alpha, 1, 1, 1, 0 }, locs[] = { 0, 0.5, 1 };
	CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
	CGGradientRef g = CGGradientCreateWithColorComponents(cs, comps, locs, 3);
	CGRect r = vertical ? CGRectMake(o.x - thick / 2, o.y - half, thick, half * 2) : CGRectMake(o.x - half, o.y - thick / 2, half * 2, thick);
	CGContextSaveGState(c);
	CGContextClipToRect(c, r);
	CGContextDrawLinearGradient(c, g, vertical ? CGPointMake(o.x, o.y - half) : CGPointMake(o.x - half, o.y), vertical ? CGPointMake(o.x, o.y + half) : CGPointMake(o.x + half, o.y), 0);
	CGContextRestoreGState(c);
	CGGradientRelease(g);
	CGColorSpaceRelease(cs);
}

static UIImage *RLCrossSprite(void) {
	CGFloat s = 72;
	return [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(s, s)] imageWithActions:^(UIGraphicsImageRendererContext *r) {
		CGContextRef c = r.CGContext;
		CGPoint o = CGPointMake(s / 2, s / 2);
		CGContextSetBlendMode(c, kCGBlendModePlusLighter);
		RLRadial(c, o, s * 0.3, @[ @0.42, @0.08, @0 ], @[ @0, @0.5, @1 ]);
		RLBeam(c, o, s * 0.5, s * 0.012, 0.95, YES);
		RLBeam(c, o, s * 0.5, s * 0.05, 0.18, YES);
		RLBeam(c, o, s * 0.3, s * 0.011, 0.9, NO);
		RLBeam(c, o, s * 0.3, s * 0.045, 0.15, NO);
		CGContextSaveGState(c);
		CGContextTranslateCTM(c, o.x, o.y);
		CGContextRotateCTM(c, M_PI_4);
		RLBeam(c, CGPointZero, s * 0.11, s * 0.008, 0.5, YES);
		RLBeam(c, CGPointZero, s * 0.11, s * 0.008, 0.5, NO);
		CGContextRestoreGState(c);
		RLRadial(c, o, s * 0.04, @[ @1, @0 ], @[ @0, @1 ]);
	}];
}

static UIImage *RLGlowSprite(void) {
	CGFloat s = 64;
	return [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(s, s)] imageWithActions:^(UIGraphicsImageRendererContext *r) {
		RLRadial(r.CGContext, CGPointMake(s / 2, s / 2), s / 2, @[ @1, @0.36, @0 ], @[ @0, @0.35, @1 ]);
	}];
}

static CALayer *RLImageLayer(UIImage *img, CALayer *into) {
	CALayer *l = [CALayer layer];
	l.contents = (id)img.CGImage;
	l.contentsScale = img.scale;
	l.bounds = (CGRect){ CGPointZero, img.size };
	l.hidden = YES;
	[into addSublayer:l];
	return l;
}

static void RLStamp(CALayer *l, CGPoint at, CGFloat extent, CGFloat alpha, CGFloat stretch) {
	l.hidden = alpha <= 0.004 || extent <= 0.5;
	if (l.hidden) return;
	l.bounds = CGRectMake(0, 0, extent * stretch, extent);
	l.position = at;
	l.opacity = MIN(alpha, 1);
}

static CGFloat RLFit(CGFloat x, CGFloat half, CGFloat lo, CGFloat hi) {
	CGFloat dx = x + half > hi ? hi - (x + half) : 0;
	return x + dx - half < lo ? lo - (x - half) : dx;
}

static void RLWordAt(CALayer *l, CGPoint at, CGFloat dx, CGFloat dy, CGFloat scale, CGFloat alpha) {
	l.hidden = alpha <= 0.004;
	if (l.hidden) return;
	CGSize s = l.bounds.size;
	l.position = CGPointMake(at.x + dx, at.y + scale * (-s.height / 2 - 14 + dy));
	l.transform = CATransform3DMakeScale(scale, scale, 1);
	l.opacity = alpha;
}

@interface RLStarsView : UIView <RLStage>
@end

#define kDust 150

@implementation RLStarsView {
	NSArray<RLFigure *> *_figures;
	NSMutableArray<CALayer *> *_dust;
	double _dx[kDust], _dy[kDust], _da[kDust], _dp[kDust];
	CALayer *_sky;
	RLFluid _cx, _cy, _zoom;
	double _last, _seconds;
	NSMutableArray<RLFigure *> *_open;
	UIImage *_cross, *_glow;
	UIFont *_bigFont, *_smallFont;
}

- (instancetype)initWithLines:(NSArray<RLLine *> *)lines frame:(CGRect)frame {
	if (!(self = [super initWithFrame:frame])) return nil;
	self.userInteractionEnabled = NO;
	CGFloat w = frame.size.width, h = frame.size.height;
	_figures = RLChart(lines, w, h, RLBool(@"realStars", YES));
	_cross = RLCrossSprite();
	_glow = RLGlowSprite();
	_bigFont = RLLyricFont(RLFontMain, 32);
	_smallFont = RLLyricFont(RLFontTr, 10);
	_dust = [NSMutableArray array];
	uint64_t rnd = 2026;
	for (NSUInteger i = 0; i < kDust; i++) {
		_dx[i] = RLRand(&rnd) * w, _dy[i] = RLRand(&rnd) * h;
		CGFloat r = 0.6 + RLRand(&rnd) * 1.2;
		_da[i] = 0.08 + RLRand(&rnd) * 0.32, _dp[i] = RLRand(&rnd) * 6.28;
		CALayer *d = [CALayer layer];
		d.bounds = CGRectMake(0, 0, r * 2, r * 2);
		d.cornerRadius = r;
		d.backgroundColor = UIColor.whiteColor.CGColor;
		[self.layer addSublayer:d];
		[_dust addObject:d];
	}
	_sky = [CALayer layer];
	[self.layer addSublayer:_sky];
	CGPoint c = _figures.firstObject ? _figures.firstObject->centre : CGPointZero;
	_cx = RLFluidAt(c.x, 1), _cy = RLFluidAt(c.y, 1), _zoom = RLFluidAt(1, 1 / 400.0);
	_open = [NSMutableArray array];
	return self;
}

- (UIImage *)label:(NSString *)word big:(BOOL)big {
	NSDictionary *attrs = @{ NSFontAttributeName: big ? _bigFont : _smallFont, NSForegroundColorAttributeName: big ? UIColor.whiteColor : [UIColor colorWithWhite:1 alpha:0.6] };
	CGSize s = [word sizeWithAttributes:attrs];
	s = CGSizeMake(ceil(s.width) + 2, ceil(s.height));
	return [[[UIGraphicsImageRenderer alloc] initWithSize:s] imageWithActions:^(UIGraphicsImageRendererContext *r) { [word drawAtPoint:CGPointMake(1, 0) withAttributes:attrs]; }];
}

- (void)open:(RLFigure *)f {
	if (f->root) return;
	f->root = [CALayer layer];
	[_sky addSublayer:f->root];
	f->lineGlow = [CAShapeLayer layer];
	f->line = [CAShapeLayer layer];
	for (CAShapeLayer *l in @[ f->lineGlow, f->line ]) {
		l.fillColor = nil;
		l.lineCap = kCALineCapRound;
		l.strokeColor = [UIColor colorWithWhite:1 alpha:l == f->line ? 0.5 : 0.07].CGColor;
		l.lineWidth = l == f->line ? 1 : 6;
		[f->root addSublayer:l];
	}
	if (f->name) {
		CALayer *n = RLImageLayer([self label:f->name big:NO], f->root);
		n.position = f->nameAt;
		n.opacity = 0.55;
		n.hidden = NO;
	}
	for (RLStar *s in f->stars) {
		s->halo = RLImageLayer(_glow, f->root);
		s->cross = RLImageLayer(_cross, f->root);
		s->bigGlow = RLImageLayer(_glow, f->root);
		s->big = RLImageLayer([self label:s->word big:YES], f->root);
		s->small = RLImageLayer([self label:s->word big:NO], f->root);
		s->small.anchorPoint = CGPointZero;
		CGFloat sw = s->small.bounds.size.width;
		s->small.position = CGPointMake(s->at.x + 5 + sw > f->centre.x + self.bounds.size.width / 2 - 8 ? s->at.x - 5 - sw : s->at.x + 5, s->at.y + 4);
	}
}

- (void)want:(NSInteger)i alpha:(double)a {
	if (i < 0 || i >= (NSInteger)_figures.count) return;
	RLFigure *f = _figures[i];
	if (!f->root) {
		[self open:f];
		f->shown = 0;
		[_open addObject:f];
	}
	f->keep = YES;
	f->want = MAX(f->want, a);
}

- (void)close:(RLFigure *)f {
	[f->root removeFromSuperlayer];
	f->root = nil;
}

- (void)draw:(RLFigure *)f live:(BOOL)live t:(double)t {
	NSArray<RLStar *> *stars = f->stars;
	CGFloat lo = f->centre.x - self.bounds.size.width / 2 + 16, hi = f->centre.x + self.bounds.size.width / 2 - 16;
	NSUInteger shown = stars.count;
	if (live) {
		shown = 0;
		for (RLStar *s in stars) shown += s->start <= t;
	}
	CGMutablePathRef p = CGPathCreateMutable();
	for (NSUInteger e = 0; e + 1 < f->edges.count; e += 2) {
		NSUInteger j = f->edges[e + 1].unsignedIntegerValue;
		if (j >= shown) continue;
		CGPoint a = stars[f->edges[e].unsignedIntegerValue]->at, b = stars[j]->at;
		double reach = live ? RLProgress(kDrawSpring, t - stars[j]->start) : 1;
		CGPathMoveToPoint(p, NULL, a.x, a.y);
		CGPathAddLineToPoint(p, NULL, a.x + (b.x - a.x) * reach, a.y + (b.y - a.y) * reach);
	}
	f->lineGlow.path = f->line.path = p;
	CGPathRelease(p);
	for (NSUInteger j = 0; j < stars.count; j++) {
		RLStar *s = stars[j];
		if (j >= shown) {
			s->halo.hidden = s->cross.hidden = s->bigGlow.hidden = s->big.hidden = s->small.hidden = YES;
			continue;
		}
		double over = j + 1 < shown ? stars[j + 1]->start : live && t >= f->end ? f->end : INFINITY;
		CGPoint at = s->at;
		if (live && t < over) {
			double since = t - s->start, pop = RLProgress(kPopSpring, since), bloom = RLProgress(kBloomSpring, since), seen = RLProgress(kFadeSpring, since);
			RLStamp(s->halo, at, 190, 0.075 * seen, 1);
			RLStamp(s->cross, at, 42 * (1.6 - 0.6 * bloom), 1, 1);
			CGFloat grow = 0.72 + 0.28 * pop, rise = (1 - pop) * 10;
			CGSize b = s->big.bounds.size;
			CGFloat dx = RLFit(at.x, grow * b.width / 2, lo, hi);
			CGPoint mid = CGPointMake(at.x + dx, at.y + grow * (-b.height / 2 - 14 + rise));
			RLStamp(s->bigGlow, mid, b.height * 2.2 * grow, 0.3 * seen, MAX(1, b.width / b.height * 0.62));
			RLWordAt(s->big, at, dx, rise, grow, seen);
			s->small.hidden = YES;
		} else {
			double settled = isinf(over) ? 1 : RLProgress(kFadeSpring, t - over);
			s->halo.hidden = s->bigGlow.hidden = YES;
			RLStamp(s->cross, at, 17 + 20 * (1 - settled), 0.68, 1);
			CGFloat shrink = 1 - 0.45 * settled;
			if (settled < 0.999 && live) RLWordAt(s->big, at, RLFit(at.x, shrink * s->big.bounds.size.width / 2, lo, hi), 0, shrink, 1 - settled);
			else s->big.hidden = YES;
			s->small.hidden = settled <= 0.004;
			s->small.opacity = 0.9 * settled;
		}
	}
}

- (void)tick:(double)t playing:(BOOL)playing {
	double now = CACurrentMediaTime(), dt = _last ? MAX(0, MIN(0.1, now - _last)) : 0;
	_last = now;
	_seconds += dt;
	NSInteger n = _figures.count, current = -1, aim = 0;
	for (NSInteger i = 0; i < n; i++) {
		if (_figures[i]->start <= t) current = i;
		if (_figures[i]->move <= t) aim = i;
	}
	CGPoint target = n ? _figures[aim]->centre : CGPointZero;
	CGSize size = self.bounds.size;
	if (UIAccessibilityIsReduceMotionEnabled()) {
		_cx = RLFluidAt(target.x, 1), _cy = RLFluidAt(target.y, 1);
	} else {
		RLFluidTo(&_cx, target.x), RLFluidTo(&_cy, target.y);
		RLFluidStep(&_cx, kCameraSpring, dt), RLFluidStep(&_cy, kCameraSpring, dt);
		double far = MAX(0, hypot(target.x - _cx.value, target.y - _cy.value) / size.width - 1.4) * 0.16;
		RLFluidTo(&_zoom, 1 - MIN(0.5, MAX(0, MIN(0.14, hypot(_cx.velocity, _cy.velocity) / (size.width * 3.2))) + far));
		RLFluidStep(&_zoom, kZoomSpring, dt);
	}
	CGFloat k = _zoom.value;
	CGPoint focus = CGPointMake(size.width / 2, size.height * 0.45);

	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	for (NSUInteger i = 0; i < kDust; i++) {
		CGFloat px = fmod(fmod(_dx[i] - _cx.value * 0.25, size.width) + size.width, size.width);
		CGFloat py = fmod(fmod(_dy[i] - _cy.value * 0.25, size.height) + size.height, size.height);
		_dust[i].position = CGPointMake(px, py);
		_dust[i].opacity = _da[i] * (0.62 + 0.38 * sin(_seconds * 0.9 + _dp[i]));
	}
	_sky.frame = self.bounds;
	_sky.sublayerTransform = CATransform3DMakeAffineTransform(CGAffineTransformMake(k, 0, 0, k, focus.x - k * _cx.value, focus.y - k * _cy.value));
	for (RLFigure *f in _open) f->want = 0, f->keep = NO;
	[self want:current + 1 alpha:0];
	if (current >= 0) {
		RLFigure *cur = _figures[current];
		double dim = RLProgress(kDimSpring, t - cur->start);
		[self want:current alpha:1];
		[self want:current - 1 alpha:cur->prev == current - 1 ? 1 - 0.72 * dim : 1 - 0.6 * dim];
		NSInteger x = current;
		for (NSInteger depth = 1, p; depth <= 3 && (p = _figures[x]->prev) >= 0; depth++, x = p) {
			if (p != current - 1) [self want:p alpha:p != x - 1 ? 0.4 : 0.28 / depth];
			if (p != x - 1) break;
		}
		for (NSInteger i = current - 1; i >= 0; i--)
			if (_figures[i]->track != cur->track) {
				[self want:i alpha:0.4];
				break;
			}
	}
	double ease = 1 - exp(-dt / 0.3);
	for (RLFigure *f in [_open copy]) {
		f->shown += (f->want - f->shown) * ease;
		if (!f->keep && f->shown < 0.01) {
			[self close:f];
			[_open removeObject:f];
			continue;
		}
		f->root.hidden = f->shown <= 0.01;
		if (f->root.hidden) continue;
		f->root.opacity = f->shown;
		[self draw:f live:current >= 0 && f == _figures[current] t:t];
	}
	[CATransaction commit];
}
@end

UIView<RLStage> *RLStarsMake(NSArray<RLLine *> *lines, CGRect frame) {
	return [[RLStarsView alloc] initWithLines:lines frame:frame];
}
