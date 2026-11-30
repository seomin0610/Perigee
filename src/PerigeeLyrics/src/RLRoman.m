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

static NSString *RLToLatin(NSString *s) { return [s stringByApplyingTransform:NSStringTransformToLatin reverse:NO] ?: s; }

static NSString *RLJapaneseLatin(NSString *s) {
	CFStringTokenizerRef tok = CFStringTokenizerCreate(NULL, (__bridge CFStringRef)s, CFRangeMake(0, s.length), kCFStringTokenizerUnitWord, (__bridge CFLocaleRef)[NSLocale localeWithLocaleIdentifier:@"ja"]);
	NSMutableArray *words = [NSMutableArray array];
	CFIndex at = 0;
	while (CFStringTokenizerAdvanceToNextToken(tok) != kCFStringTokenizerTokenNone) {
		CFRange r = CFStringTokenizerGetCurrentTokenRange(tok);
		if (r.location > at) [words addObject:RLToLatin([s substringWithRange:NSMakeRange(at, r.location - at)])];
		NSString *latin = CFBridgingRelease(CFStringTokenizerCopyCurrentTokenAttribute(tok, kCFStringTokenizerAttributeLatinTranscription));
		[words addObject:latin.length ? latin : RLToLatin([s substringWithRange:NSMakeRange(r.location, r.length)])];
		at = r.location + r.length;
	}
	CFRelease(tok);
	if (at < (CFIndex)s.length) [words addObject:RLToLatin([s substringFromIndex:at])];
	return [words componentsJoinedByString:@" "];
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
	BOOL any = NO;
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
		else RLSpread(line, run, k == RLJapanese ? ^(NSString *s) { return RLJapaneseLatin(s); } : ^(NSString *s) { return RLToLatin(s); }, pieces);
		if (k != RLOther) [before addIndex:i];
		if (k == RLChinese || k == RLJapanese) [after addIndex:end - 1];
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

void RLRomanize(NSArray<RLLine *> *lines) {
	BOOL japanese = NO;
	for (RLLine *l in lines)
		for (RLSyl *s in l.main)
			for (NSUInteger i = 0; !japanese && i < s.text.length; i++) japanese = RLKana([s.text characterAtIndex:i]);
	for (RLLine *l in lines) {
		NSArray *main = RLRomanSyls(l.main, japanese), *bg = RLRomanSyls(l.bg, japanese);
		if (main == l.main && bg == l.bg) continue;
		RLInLang(l, @"");
		l.main = main;
		l.bg = bg;
	}
}
