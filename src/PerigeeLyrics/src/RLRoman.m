// Ported from AETHER app/ui/lyrics/Romaniser.kt (GPL-3.0)
#import "RL.h"
#import "RLHangul.h"

typedef NS_ENUM(int, RLScript) { RLPlain, RLKorean, RLChinese, RLJapanese, RLOther };

static UTF32Char RLCharAt(NSString *s, NSUInteger i) {
	unichar c = [s characterAtIndex:i];
	return CFStringIsSurrogateHighCharacter(c) && i + 1 < s.length ? CFStringGetLongCharacterForSurrogatePair(c, [s characterAtIndex:i + 1]) : c;
}

static BOOL RLKana(UTF32Char c) { return (c >= 0x3040 && c <= 0x30FF) || (c >= 0x31F0 && c <= 0x31FF) || (c >= 0xFF66 && c <= 0xFF9F); }

static RLScript RLScriptAt(NSString *s, NSUInteger i, BOOL japanese) {
	UTF32Char c = RLCharAt(s, i);
	if (c >= 0xAC00 && c <= 0xD7A3) return RLKorean;
	if (RLKana(c)) return RLJapanese;
	if ((c >= 0x3400 && c <= 0x9FFF) || (c >= 0xF900 && c <= 0xFAFF) || (c >= 0x20000 && c <= 0x3FFFF) || c == 0x3005) return japanese ? RLJapanese : RLChinese;
	BOOL latin = c < 0x370 || (c >= 0x1D00 && c < 0x1F00) || (c >= 0x2C60 && c <= 0x2C7F) || (c >= 0xA720 && c <= 0xA7FF) || (c >= 0xFF21 && c <= 0xFF5A);
	return !latin && CFCharacterSetIsLongCharacterMember(CFCharacterSetGetPredefined(kCFCharacterSetLetter), c) ? RLOther : RLPlain;
}

static NSString *RLParticle(NSString *t) { return @{ @"は": @"わ", @"へ": @"え", @"を": @"お" }[t]; }

static NSString *RLToLatin(NSString *s) { return [s stringByApplyingTransform:NSStringTransformToLatin reverse:NO] ?: s; }

static NSString *RLJapaneseLatin(NSString *s) {
	CFStringTokenizerRef tok = CFStringTokenizerCreate(NULL, (__bridge CFStringRef)s, CFRangeMake(0, s.length), kCFStringTokenizerUnitWord, (__bridge CFLocaleRef)[NSLocale localeWithLocaleIdentifier:@"ja"]);
	NSMutableArray *words = [NSMutableArray array];
	CFIndex at = 0;
	while (CFStringTokenizerAdvanceToNextToken(tok) != kCFStringTokenizerTokenNone) {
		CFRange r = CFStringTokenizerGetCurrentTokenRange(tok);
		if (r.location > at) [words addObject:RLToLatin([s substringWithRange:NSMakeRange(at, r.location - at)])];
		NSString *latin = CFBridgingRelease(CFStringTokenizerCopyCurrentTokenAttribute(tok, kCFStringTokenizerAttributeLatinTranscription)), *particle = RLParticle([s substringWithRange:NSMakeRange(r.location, r.length)]);
		[words addObject:particle ? RLToLatin(particle) : latin.length ? latin : RLToLatin([s substringWithRange:NSMakeRange(r.location, r.length)])];
		at = r.location + r.length;
	}
	CFRelease(tok);
	if (at < (CFIndex)s.length) [words addObject:RLToLatin([s substringFromIndex:at])];
	return [words componentsJoinedByString:@" "];
}

static NSString *RLKanaHangul(NSString *s) {
	static NSString *base = @"아아이이우우에에오오카가키기쿠구케게코고사자시지스즈세제소조타다치지앗츠즈테데토도나니누네노하바파히비피후부푸헤베페호보포마미무메모야야유유요요라리루레로와와이에오응부카케";
	s = [s stringByApplyingTransform:NSStringTransformFullwidthToHalfwidth reverse:YES] ?: s;
	s = [s stringByApplyingTransform:NSStringTransformHiraganaToKatakana reverse:YES] ?: s;
	NSMutableString *out = [NSMutableString string];
	unichar prev = 0;
	for (NSUInteger i = 0; i < s.length; i++) {
		unichar c = [s characterAtIndex:i], last = out.length ? [out characterAtIndex:out.length - 1] : 0;
		BOOL open = prev && last >= 0xAC00 && last <= 0xD7A3 && (last - 0xAC00) % 28 == 0;
		int ini = (last - 0xAC00) / 588, w = prev == 0x3075 || prev == 0x3046;
		int vow = c == 0x3083 ? 2 : c == 0x3085 ? 17 : c == 0x3087 ? 12 : c == 0x308E ? 9 : c == 0x3041 ? (w ? 9 : 0) : c == 0x3043 ? (w ? 16 : 20) : c == 0x3045 ? 13 : c == 0x3047 ? (w ? 15 : 5) : c == 0x3049 ? (w ? 14 : 8) : -1;
		if (vow >= 0 && open) {
			[out replaceCharactersInRange:NSMakeRange(out.length - 1, 1) withString:[NSString stringWithFormat:@"%C", (unichar)(0xAC00 + (ini * 21 + vow) * 28)]];
			prev = c;
		} else if ((c == 0x3063 || c == 0x3093) && open) {
			[out replaceCharactersInRange:NSMakeRange(out.length - 1, 1) withString:[NSString stringWithFormat:@"%C", (unichar)(last + (c == 0x3063 ? 19 : 4))]];
			prev = 0;
		} else if (c == 0x3063 && !open) {
		} else if (c >= 0x3041 && c <= 0x3096) {
			[out appendString:[base substringWithRange:NSMakeRange(c - 0x3041, 1)]];
			prev = c;
		} else {
			[out appendFormat:@"%C", (unichar)(c == 0x30FC ? '-' : c)];
			prev = 0;
		}
	}
	return out;
}

static NSString *RLJapaneseHangul(NSString *s) {
	CFStringTokenizerRef tok = CFStringTokenizerCreate(NULL, (__bridge CFStringRef)s, CFRangeMake(0, s.length), kCFStringTokenizerUnitWord, (__bridge CFLocaleRef)[NSLocale localeWithLocaleIdentifier:@"ja"]);
	NSMutableString *out = [NSMutableString string];
	CFIndex at = 0;
	while (CFStringTokenizerAdvanceToNextToken(tok) != kCFStringTokenizerTokenNone) {
		CFRange r = CFStringTokenizerGetCurrentTokenRange(tok);
		if (r.location > at) [out appendString:RLKanaHangul([s substringWithRange:NSMakeRange(at, r.location - at)])];
		NSString *word = [s substringWithRange:NSMakeRange(r.location, r.length)], *kana = RLParticle(word);
		BOOL han = NO;
		for (NSUInteger i = 0; i < word.length && !han; i++) han = !RLKana([word characterAtIndex:i]) && [NSCharacterSet.letterCharacterSet characterIsMember:[word characterAtIndex:i]];
		if (!kana && han) {
			NSString *latin = CFBridgingRelease(CFStringTokenizerCopyCurrentTokenAttribute(tok, kCFStringTokenizerAttributeLatinTranscription));
			kana = latin.length ? [latin stringByApplyingTransform:NSStringTransformLatinToHiragana reverse:NO] : nil;
		}
		[out appendString:RLKanaHangul(kana ?: word)];
		at = r.location + r.length;
	}
	CFRelease(tok);
	if (at < (CFIndex)s.length) [out appendString:RLKanaHangul([s substringFromIndex:at])];
	return out;
}

static void RLSpread(NSString *line, NSRange run, NSString *(^latin)(NSString *), NSMutableArray<NSString *> *pieces) {
	NSString *full = latin([line substringWithRange:run]);
	NSUInteger done = 0, at = run.location;
	while (at < NSMaxRange(run)) {
		NSUInteger next = NSMaxRange([line rangeOfComposedCharacterSequenceAtIndex:at]), cut = full.length;
		if (next < NSMaxRange(run)) cut = MIN(full.length, MAX(done, [full commonPrefixWithString:latin([line substringWithRange:NSMakeRange(run.location, next - run.location)]) options:NSLiteralSearch].length));
		pieces[at] = [full substringWithRange:NSMakeRange(done, cut - done)];
		done = cut, at = next;
	}
}

static NSArray<RLSyl *> *RLRomanSyls(NSArray<RLSyl *> *syls, BOOL japanese) {
	NSString *line = [[syls valueForKey:@"text"] componentsJoinedByString:@""];
	NSUInteger n = line.length, i = 0;
	NSMutableArray<NSString *> *pieces = [NSMutableArray arrayWithCapacity:n];
	for (NSUInteger k = 0; k < n; k++) [pieces addObject:@""];
	NSMutableIndexSet *before = [NSMutableIndexSet indexSet], *after = [NSMutableIndexSet indexSet];
	static NSDictionary *wide;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		wide = @{ @"，": @",", @"。": @".", @"！": @"!", @"？": @"?", @"、": @",", @"：": @":", @"；": @";", @"（": @"(", @"）": @")", @"「": @"“", @"」": @"”", @"『": @"“", @"』": @"”", @"～": @"~", @"　": @" " };
	});
	BOOL any = NO, hangul = japanese && RLBool(@"jaHangul", NO);
	while (i < n) {
		NSRange r = [line rangeOfComposedCharacterSequenceAtIndex:i];
		RLScript k = RLScriptAt(line, i, japanese);
		if (k == RLPlain) {
			NSString *c = [line substringWithRange:r];
			pieces[i] = wide[c] ?: c;
			i = NSMaxRange(r);
			continue;
		}
		any = YES;
		NSUInteger end = NSMaxRange(r);
		if (k != RLChinese)
			while (end < n && RLScriptAt(line, end, japanese) == k) end = NSMaxRange([line rangeOfComposedCharacterSequenceAtIndex:end]);
		NSRange run = NSMakeRange(i, end - i);
		if (k == RLKorean) {
			unichar syl[run.length];
			int ends[run.length];
			char out[run.length * 8 + 1];
			[line getCharacters:syl range:run];
			RLHangul(syl, (int)run.length, out, ends);
			for (NSUInteger j = 0, from = 0; j < run.length; from = ends[j++])
				pieces[i + j] = [[NSString alloc] initWithBytes:out + from length:ends[j] - from encoding:NSASCIIStringEncoding];
		} else if (k == RLChinese) pieces[i] = [[line substringWithRange:run] stringByApplyingTransform:NSStringTransformMandarinToLatin reverse:NO] ?: @"";
		else RLSpread(line, run, k == RLJapanese ? (hangul ? ^(NSString *s) { return RLJapaneseHangul(s); } : ^(NSString *s) { return RLJapaneseLatin(s); }) : ^(NSString *s) { return RLToLatin(s); }, pieces);
		if (k != RLOther && !(hangul && k == RLJapanese)) [before addIndex:i];
		if (k == RLChinese || (k == RLJapanese && !hangul)) [after addIndex:end - 1];
		i = end;
	}
	if (!any) return syls;

	NSCharacterSet *ws = NSCharacterSet.whitespaceAndNewlineCharacterSet, *closers = [NSCharacterSet characterSetWithCharactersInString:@",.!?;:)”"], *openers = [NSCharacterSet characterSetWithCharactersInString:@"(“\"'¿¡"];
	NSMutableArray<NSMutableString *> *texts = [NSMutableArray array];
	NSMutableString *tail;
	NSUInteger at = 0;
	for (RLSyl *s in syls) {
		NSMutableString *t = [NSMutableString string];
		[texts addObject:t];
		for (NSUInteger j = at; j < at + s.text.length; j++) {
			NSString *p = [pieces[j] stringByAppendingString:[after containsIndex:j] ? @" " : @""];
			if ([before containsIndex:j] && tail && ![openers characterIsMember:[tail characterAtIndex:tail.length - 1]]) p = [@" " stringByAppendingString:p];
			for (NSUInteger k = 0; k < p.length; k++) {
				unichar c = [p characterAtIndex:k], last = tail ? [tail characterAtIndex:tail.length - 1] : 0;
				if ([ws characterIsMember:c]) {
					if (!last || [ws characterIsMember:last]) continue;
					c = ' ';
				} else if ([closers characterIsMember:c] && last == ' ') {
					[tail deleteCharactersInRange:NSMakeRange(tail.length - 1, 1)];
					if (!tail.length) tail = [texts filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]].lastObject;
				}
				[t appendFormat:@"%C", c];
				tail = t;
			}
		}
		at += s.text.length;
	}
	if ([tail hasSuffix:@" "]) [tail deleteCharactersInRange:NSMakeRange(tail.length - 1, 1)];

	NSMutableArray<RLSyl *> *out = [NSMutableArray array];
	[syls enumerateObjectsUsingBlock:^(RLSyl *s, NSUInteger k, BOOL *stop) {
		NSString *t = texts[k];
		RLSyl *prev = out.lastObject;
		if ([t stringByTrimmingCharactersInSet:ws].length) [out addObject:RLMakeSyl(t, s.start, s.end)];
		else if (prev) {
			prev.end = MAX(prev.end, s.end);
			if (t.length && ![prev.text hasSuffix:@" "]) prev.text = [prev.text stringByAppendingString:@" "];
		}
	}];
	if (!out.count) return syls;
	out.firstObject.start = syls.firstObject.start;
	return out;
}

static BOOL RLHan(unichar c) { return (c >= 0x3400 && c <= 0x9FFF) || (c >= 0xF900 && c <= 0xFAFF) || c == 0x3005 || CFStringIsSurrogateHighCharacter(c); }

static void RLRubySyls(NSArray<RLSyl *> *syls) {
	NSString *line = [[syls valueForKey:@"text"] componentsJoinedByString:@""];
	BOOL han = NO;
	for (NSUInteger i = 0; i < line.length && !han; i++) han = RLHan([line characterAtIndex:i]);
	if (!han) return;
	NSMutableArray<NSNumber *> *starts = [NSMutableArray array];
	NSUInteger at = 0;
	for (RLSyl *s in syls) [starts addObject:@(at)], at += s.text.length;
	NSMutableArray<NSMutableArray *> *found = [NSMutableArray array];
	for (NSUInteger k = 0; k < syls.count; k++) [found addObject:[NSMutableArray array]];
	CFStringTokenizerRef tok = CFStringTokenizerCreate(NULL, (__bridge CFStringRef)line, CFRangeMake(0, line.length), kCFStringTokenizerUnitWord, (__bridge CFLocaleRef)[NSLocale localeWithLocaleIdentifier:@"ja"]);
	while (CFStringTokenizerAdvanceToNextToken(tok) != kCFStringTokenizerTokenNone) {
		CFRange r = CFStringTokenizerGetCurrentTokenRange(tok);
		NSString *word = [line substringWithRange:NSMakeRange(r.location, r.length)];
		BOOL any = NO;
		for (NSUInteger i = 0; i < word.length && !any; i++) any = RLHan([word characterAtIndex:i]);
		if (!any) continue;
		NSString *latin = CFBridgingRelease(CFStringTokenizerCopyCurrentTokenAttribute(tok, kCFStringTokenizerAttributeLatinTranscription));
		NSString *reading = latin.length ? [latin stringByApplyingTransform:NSStringTransformLatinToHiragana reverse:NO] : nil;
		NSString *plain = [word stringByApplyingTransform:NSStringTransformHiraganaToKatakana reverse:YES] ?: word;
		if (!reading.length || [reading rangeOfCharacterFromSet:[NSCharacterSet characterSetWithRange:NSMakeRange('A', 'z' - 'A' + 1)]].location != NSNotFound) continue;
		NSUInteger a = 0, b = 0, n = word.length, m = reading.length;
		while (a < n && a < m && !RLHan([word characterAtIndex:a]) && [plain characterAtIndex:a] == [reading characterAtIndex:a]) a++;
		while (b < n - a && b < m - a && !RLHan([word characterAtIndex:n - 1 - b]) && [plain characterAtIndex:n - 1 - b] == [reading characterAtIndex:m - 1 - b]) b++;
		if (n - a - b == 0 || m - a - b == 0) continue;
		NSUInteger loc = r.location + a, k = 0;
		while (k + 1 < syls.count && starts[k + 1].unsignedIntegerValue <= loc) k++;
		[found[k] addObject:@[ @(loc - starts[k].unsignedIntegerValue), @(n - a - b), [reading substringWithRange:NSMakeRange(a, m - a - b)] ]];
	}
	CFRelease(tok);
	[syls enumerateObjectsUsingBlock:^(RLSyl *s, NSUInteger k, BOOL *stop) { s.ruby = found[k].count ? found[k] : nil; }];
}

void RLFurigana(NSArray<RLLine *> *lines) {
	BOOL japanese = NO;
	for (RLLine *l in lines)
		for (RLSyl *s in l.main)
			for (NSUInteger i = 0; !japanese && i < s.text.length; i++) japanese = RLKana([s.text characterAtIndex:i]);
	if (japanese)
		for (RLLine *l in lines) RLRubySyls(l.main);
}

void RLRomanize(NSArray<RLLine *> *lines, BOOL below) {
	BOOL japanese = NO;
	for (RLLine *l in lines)
		for (RLSyl *s in l.main)
			for (NSUInteger i = 0; !japanese && i < s.text.length; i++) japanese = RLKana([s.text characterAtIndex:i]);
	for (RLLine *l in lines) {
		if (below) {
			NSArray<RLSyl *> *ro = RLRomanSyls(l.ro ?: l.main, japanese);
			l.ro = ro != l.main && ![RLLineKey([[ro valueForKey:@"text"] componentsJoinedByString:@""]) isEqualToString:RLLineKey([[l.main valueForKey:@"text"] componentsJoinedByString:@""])] ? ro : nil;
			continue;
		}
		NSArray *main = RLRomanSyls(l.main, japanese), *bg = RLRomanSyls(l.bg, japanese);
		if (main == l.main && bg == l.bg) continue;
		RLInLang(l, @"");
		l.main = main;
		l.bg = bg;
	}
}
