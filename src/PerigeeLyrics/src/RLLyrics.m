#import "RL.h"
#import <os/log.h>
#import <CommonCrypto/CommonDigest.h>
#import <objc/runtime.h>
#import <NaturalLanguage/NaturalLanguage.h>
#import <sys/xattr.h>

@implementation RLSyl
@end
@implementation RLLine
// LockLyrics reads this by KVC
- (NSString *)trText {
	NSMutableString *s = [NSMutableString string];
	for (RLSyl *y in RLTrFor(self)) [s appendString:y.text ?: @""];
	return s;
}
@end

static id RLAs(id v, Class c) { return [v isKindOfClass:c] ? v : nil; }

void RLLogLine(NSString *line) {
	os_log(OS_LOG_DEFAULT, "[PerigeeLyrics] %{public}@", line);
}

NSString *RLCollapse(NSString *s) {
	static NSRegularExpression *re;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ re = [NSRegularExpression regularExpressionWithPattern:@"\\s+" options:0 error:nil]; });
	return [re stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@" "];
}

NSArray<RLSyl *> *RLWords(NSString *text, double t) {
	NSMutableArray *out = [NSMutableArray array];
	NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"\\S+\\s*" options:0 error:nil];
	for (NSTextCheckingResult *m in [re matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
		RLSyl *s = [RLSyl new];
		s.text = [text substringWithRange:m.range];
		s.start = s.end = t;
		[out addObject:s];
	}
	return out;
}

NSArray<NSNumber *> *RLSides(NSArray *singers, NSDictionary<NSString *, NSString *> *types) {
	NSMutableDictionary<NSString *, NSNumber *> *map = [NSMutableDictionary dictionary];
	NSInteger persons = 0;
	for (NSString *sid in singers) {
		if (!RLAs(sid, NSString.class) || map[sid]) continue;
		NSString *type = types[sid];
		if (!type) type = [sid isEqualToString:@"v1000"] ? @"group" : [sid isEqualToString:@"v2000"] ? @"other" : @"person";
		map[sid] = @(!([type isEqualToString:@"group"] || [type isEqualToString:@"other"]) && ++persons == 2);
	}
	NSMutableArray *sides = [NSMutableArray array];
	NSInteger right = 0, total = 0;
	for (NSString *sid in singers) {
		BOOL has = RLAs(sid, NSString.class) != nil, r = has && [map[sid] boolValue];
		if (has) total++;
		if (r) right++;
		[sides addObject:@(r)];
	}
	if (total && llround(right * 100.0 / total) >= 85)
		for (NSUInteger i = 0; i < sides.count; i++) sides[i] = @(![sides[i] boolValue]);
	return sides;
}

// A line already in the target language gets no translation. NaturalLanguage counts characters, so
// "Ling, ling 결국 알게 될 거야" came out English; a Hangul/kana/Han character weighs two letters and only the
// heavier side of a mixed line is recognized.
BOOL RLInLang(RLLine *l, NSString *lang) {
	if (!l.lang) {
		NSString *s = [[l.main valueForKey:@"text"] componentsJoinedByString:@""];
		NSMutableString *wide = [NSMutableString string], *rest = [NSMutableString string];
		NSUInteger letters = 0;
		for (NSUInteger i = 0; i < s.length; i++) {
			unichar c = [s characterAtIndex:i];
			BOOL cjk = (c >= 0x1100 && c <= 0x11FF) || (c >= 0x3040 && c <= 0x30FF) || (c >= 0x3130 && c <= 0x318F) || (c >= 0x3400 && c <= 0x9FFF) || (c >= 0xAC00 && c <= 0xD7A3);
			if (!cjk && [NSCharacterSet.letterCharacterSet characterIsMember:c]) letters++;
			[cjk ? wide : rest appendFormat:@"%C", c];
		}
		NLLanguageRecognizer *r = [NLLanguageRecognizer new];
		[r processString:wide.length * 2 > letters ? wide : rest];
		l.lang = r.dominantLanguage ?: @"";
	}
	return [l.lang hasPrefix:lang];
}

NSString *RLLineKey(NSString *s) {
	return [[s.lowercaseString componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet] componentsJoinedByString:@""];
}

RLSyl *RLMakeSyl(NSString *text, double start, double end) {
	RLSyl *s = [RLSyl new];
	s.text = text;
	s.start = start;
	s.end = MAX(start, end);
	return s;
}

RLLine *RLMakeLine(double start, double end, NSMutableArray<RLSyl *> *main, NSMutableArray<RLSyl *> *bg, NSString *keyText, BOOL right) {
	if (!main.count) { [main addObjectsFromArray:bg]; [bg removeAllObjects]; }
	for (RLSyl *b in bg.copy) {
		b.text = [[b.text stringByReplacingOccurrencesOfString:@"(" withString:@""] stringByReplacingOccurrencesOfString:@")" withString:@""];
		if (![b.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length) [bg removeObject:b];
	}
	NSString *joined = [[main valueForKey:@"text"] componentsJoinedByString:@""];
	if (![joined stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) return nil;
	RLLine *line = [RLLine new];
	line.start = start;
	line.end = end;
	for (RLSyl *x in [main arrayByAddingObjectsFromArray:bg]) line.end = MAX(line.end, x.end);
	line.main = main;
	line.bg = bg;
	line.key = RLLineKey(keyText.length ? keyText : joined);
	line.right = right;
	return line;
}

static NSArray<RLSyl *> *RLCutAtMarks(RLSyl *s) {
	NSString *t = s.text;
	NSMutableArray<NSString *> *pieces = [NSMutableArray array];
	NSUInteger from = 0;
	for (NSUInteger i = 0; i < t.length; i++) {
		unichar c = [t characterAtIndex:i];
		if ((c == '(' || c == '[' || c == '{') && i > from) {
			[pieces addObject:[t substringWithRange:NSMakeRange(from, i - from)]];
			from = i;
		}
		if (c == ')' || c == ']' || c == '}') {
			NSUInteger end = i + 1;
			while (end < t.length && [t characterAtIndex:end] == ' ') end++;
			if (end < t.length) {
				[pieces addObject:[t substringWithRange:NSMakeRange(from, end - from)]];
				from = end;
				i = end - 1;
			}
		}
	}
	if (from < t.length) [pieces addObject:[t substringFromIndex:from]];
	if (pieces.count < 2) return @[ s ];
	NSMutableArray<RLSyl *> *out = [NSMutableArray array];
	double at = s.start;
	for (NSUInteger i = 0; i < pieces.count; i++) {
		double end = i + 1 == pieces.count ? s.end : at + (s.end - s.start) * pieces[i].length / t.length;
		[out addObject:RLMakeSyl(pieces[i], at, end)];
		at = end;
	}
	return out;
}

// (text) [text] = ad-libs to the background row, {text} = second singer on its own right-side line
static NSArray<RLLine *> *RLBrackets(NSArray<RLLine *> *lines) {
	NSCharacterSet *marks = [NSCharacterSet characterSetWithCharactersInString:@"()[]{}"];
	NSMutableArray<RLLine *> *out = [NSMutableArray array];
	for (RLLine *line in lines) {
		if ([[[line.main valueForKey:@"text"] componentsJoinedByString:@""] rangeOfCharacterFromSet:marks].location == NSNotFound) {
			[out addObject:line];
			continue;
		}
		NSMutableArray<NSArray *> *runs = [NSMutableArray array];
		NSInteger paren = 0, brace = 0;
		RLSyl *last;
		for (RLSyl *whole in line.main)
			for (RLSyl *s in RLCutAtMarks(whole)) {
				NSInteger opensP = 0, closesP = 0, opensB = 0, closesB = 0;
				for (NSUInteger i = 0; i < s.text.length; i++) switch ([s.text characterAtIndex:i]) {
						case '(': case '[': opensP++; break;
						case ')': case ']': closesP++; break;
						case '{': opensB++; break;
						case '}': closesB++; break;
					}
				BOOL bg = paren > 0 || opensP, braced = brace > 0 || opensB;
				paren = MAX(0, paren + opensP - closesP);
				brace = MAX(0, brace + opensB - closesB);
				NSString *text = [[s.text componentsSeparatedByCharactersInSet:marks] componentsJoinedByString:@""];
				if (![text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length) {
					if (last && [s.text hasSuffix:@" "] && ![last.text hasSuffix:@" "]) last.text = [last.text stringByAppendingString:@" "];
					continue;
				}
				RLSyl *piece = RLMakeSyl(text, s.start, s.end);
				if (!runs.count || [runs.lastObject[0] boolValue] != braced) [runs addObject:@[ @(braced), [NSMutableArray array], [NSMutableArray array] ]];
				[runs.lastObject[bg ? 2 : 1] addObject:piece];
				last = piece;
			}
		NSUInteger mainRun = [runs indexOfObjectPassingTest:^BOOL(NSArray *r, NSUInteger i, BOOL *stop) { return ![r[0] boolValue]; }];
		if (mainRun == NSNotFound) mainRun = 0;
		[runs enumerateObjectsUsingBlock:^(NSArray *r, NSUInteger i, BOOL *stop) {
			BOOL isMain = i == mainRun, braced = [r[0] boolValue];
			NSMutableArray<RLSyl *> *main = r[1], *bg = r[2];
			if (isMain) [bg addObjectsFromArray:line.bg];
			double s0 = INFINITY, e0 = -INFINITY;
			for (RLSyl *x in [main arrayByAddingObjectsFromArray:bg]) s0 = MIN(s0, x.start), e0 = MAX(e0, x.end);
			BOOL timed = e0 - s0 > 0.001;
			RLLine *l = RLMakeLine(timed ? s0 : line.start, timed ? s0 : line.end, main, bg, isMain ? line.key : nil, braced || line.right);
			if (!l) return;
			if (isMain) l.tr = line.tr, l.mx = line.mx;
			else l.key = @"";
			[out addObject:l];
		}];
	}
	return out;
}

#pragma mark - Network

static NSInteger RLSend(NSString *url, NSDictionary *headers, NSData *post, NSTimeInterval timeout, NSData **out, NSHTTPURLResponse **resp) {
	NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:timeout];
	[headers enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSString *v, BOOL *stop) { [req setValue:v forHTTPHeaderField:k]; }];
	if (post) req.HTTPMethod = @"POST", req.HTTPBody = post;
	__block NSInteger status = 0;
	__block NSData *body;
	__block NSHTTPURLResponse *http;
	dispatch_semaphore_t sem = dispatch_semaphore_create(0);
	[[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
		status = e ? 0 : ((NSHTTPURLResponse *)r).statusCode;
		http = [r isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)r : nil;
		body = d;
		dispatch_semaphore_signal(sem);
	}] resume];
	dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
	if (out) *out = body;
	if (resp) *resp = http;
	return status;
}

NSInteger RLGet(NSString *url, NSDictionary *headers, NSTimeInterval timeout, NSData **out) { return RLSend(url, headers, nil, timeout, out, NULL); }
NSInteger RLGetFull(NSString *url, NSDictionary *headers, NSTimeInterval timeout, NSData **out, NSHTTPURLResponse **resp) { return RLSend(url, headers, nil, timeout, out, resp); }
NSInteger RLPost(NSString *url, NSDictionary *headers, NSData *body, NSTimeInterval timeout, NSData **out) { return RLSend(url, headers, body, timeout, out, NULL); }

NSString *RLEnc(NSString *s) {
	static NSCharacterSet *ok;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ ok = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"]; });
	return [s stringByAddingPercentEncodingWithAllowedCharacters:ok] ?: @"";
}

static NSCache *gLyricsCache;

void RLClearCache(void) { [gLyricsCache removeAllObjects]; }

static const NSUInteger kRLDiskMax = 5000;
static const NSTimeInterval kRLSpicyKeep = 29 * 86400;

static double RLFetchedAt(NSString *path) {
	double t = 0;
	return getxattr(path.fileSystemRepresentation, "rl.fetched", &t, sizeof t, 0, 0) == sizeof t ? t : 0;
}

static BOOL RLSpicyOld(NSString *path) { return NSDate.date.timeIntervalSince1970 - RLFetchedAt(path) > kRLSpicyKeep; }

static void RLSpicySweep(NSString *dir) {
	NSDirectoryEnumerator<NSURL *> *e = [NSFileManager.defaultManager enumeratorAtURL:[NSURL fileURLWithPath:dir] includingPropertiesForKeys:@[ NSURLFileSizeKey ] options:0 errorHandler:nil];
	for (NSURL *u in e) {
		if (![u.pathExtension isEqualToString:@"spicy"]) continue;
		NSNumber *size;
		[u getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
		if (size.longLongValue && RLSpicyOld(u.path)) [NSData.data writeToURL:u atomically:NO];
	}
}

void RLPruneDisk(NSString *dir, NSUInteger max) {
	NSFileManager *fm = NSFileManager.defaultManager;
	NSArray<NSURL *> *files = [fm contentsOfDirectoryAtURL:[NSURL fileURLWithPath:dir] includingPropertiesForKeys:@[ NSURLContentModificationDateKey ] options:0 error:nil];
	if (files.count <= max) return;
	NSDate *(^date)(NSURL *) = ^NSDate *(NSURL *u) { NSDate *d; [u getResourceValue:&d forKey:NSURLContentModificationDateKey error:nil]; return d ?: NSDate.distantPast; };
	files = [files sortedArrayUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) { return [date(b) compare:date(a)]; }];
	for (NSURL *u in [files subarrayWithRange:NSMakeRange(max, files.count - max)]) [fm removeItemAtURL:u error:nil];
}

static NSString *RLDiskPath(NSString *key) {
	static NSString *dir;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		dir = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"RadiantTidal"];
		[NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
		RLPruneDisk(dir, kRLDiskMax);
		RLSpicySweep(dir);
		RLSpicySweep([NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"PerigeeOffline"]);
	});
	NSData *k = [key dataUsingEncoding:NSUTF8StringEncoding];
	unsigned char h[CC_SHA256_DIGEST_LENGTH];
	CC_SHA256(k.bytes, (CC_LONG)k.length, h);
	NSMutableString *name = [NSMutableString string];
	for (int i = 0; i < 16; i++) [name appendFormat:@"%02x", h[i]];
	return [dir stringByAppendingPathComponent:name];
}

NSString *RLCacheBase(NSString *key) { return RLDiskPath(key); }

#define kRLSources (@[ @"spicy", @"unison", @"binilyrics", @"betterlyrics", @"youlyplus", @"paxsenix", @"lrclib", @"kugou", @"musixmatch" ])

static NSString *RLDiskFile(NSString *base, NSString *source) {
	return [base stringByAppendingPathExtension:source];
}

NSString *RLSourceLabel(NSString *source) {
	return source ? @{ @"spicy": @"Spicy Lyrics", @"unison": @"Unison", @"binilyrics": @"BiniLyrics", @"musixmatch": @"Musixmatch", @"lrclib": @"LRCLIB", @"betterlyrics": @"BetterLyrics", @"youlyplus": @"YouLy+", @"paxsenix": @"Paxsenix", @"kugou": @"KuGou" }[source] : nil;
}

static BOOL RLJunk(RLLine *l) {
	static NSRegularExpression *re;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		re = [NSRegularExpression regularExpressionWithPattern:@"^(?:(?:作词|作詞|作曲|编曲|編曲|词|詞|曲|制作人|製作人|监制|監製|混音|母带|和声|和聲|录音|錄音|出品|发行|發行|OP|SP|작사|작곡|편곡|lyrics(?: by)?|lyricist|written by|composed by|composer|arranged by|arranger|produced by|producer|music by|words by)\\s*[:：].*"
			@"|\\[\\s*(?:verse|chorus|pre-chorus|post-chorus|bridge|intro|outro|hook|refrain|interlude|instrumental|break|drop|벌스|후렴|브릿지|간주|인트로|아웃트로|훅)\\b[^\\]]*\\]"
			@"|.*(?:not for commercial use|著作权|著作權|未经许可|未經許可|不得翻唱).*)$" options:NSRegularExpressionCaseInsensitive error:nil];
	});
	NSString *s = [[[l.main valueForKey:@"text"] componentsJoinedByString:@""] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
	return [re firstMatchInString:s options:0 range:NSMakeRange(0, s.length)] != nil;
}

static NSArray<RLLine *> *RLParseAs(NSString *source, NSData *d, BOOL romanize) {
	if (!d.length) return nil;
	BOOL hangul = romanize && RLBool(@"jaHangul", NO), below = romanize && RLBool(@"romanBelow", NO);
	__block NSAttributedString *credit;
	NSArray<RLLine *> *(^parse)(BOOL) = ^NSArray<RLLine *> *(BOOL roman) {
		NSAttributedString *c;
		NSArray *lines = [source isEqualToString:@"musixmatch"] ? RLParseMxm(d)
			: [source isEqualToString:@"spicy"] ? RLParseSpicy(d, roman, &c)
			: [source isEqualToString:@"unison"] ? RLParseUnison(d, roman, &c)
			: [source isEqualToString:@"lrclib"] || [source isEqualToString:@"kugou"] ? RLParseLrclib(d)
			: [source isEqualToString:@"youlyplus"] ? RLParseYouly(d)
			: [source isEqualToString:@"paxsenix"] ? RLParsePax(d, roman)
			: RLParseTTML(d, roman);
		if (!credit) credit = c;
		lines = [lines filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(RLLine *l, id b) { return !RLJunk(l); }]];
		return lines.count && RLBool(@"brackets", YES) ? RLBrackets(lines) : lines;
	};
	NSArray<RLLine *> *lines = parse(romanize && !hangul && !below);
	if (!lines.count) return nil;
	if (below && !hangul && ![@[ @"musixmatch", @"lrclib", @"kugou", @"youlyplus" ] containsObject:source]) {
		NSMutableDictionary<NSString *, RLLine *> *by = [NSMutableDictionary dictionary];
		for (RLLine *r in parse(YES)) by[[NSString stringWithFormat:@"%.2f\n%@", r.start, r.key]] = r;
		for (RLLine *l in lines) l.ro = by[[NSString stringWithFormat:@"%.2f\n%@", l.start, l.key]].main;
	}
	if (romanize) RLRomanize(lines, below);
	if (RLBool(@"furigana", NO)) RLFurigana(lines);
	objc_setAssociatedObject(lines, @selector(RLSourceName:), RLSourceLabel(source), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	objc_setAssociatedObject(lines, @selector(RLCredit:), credit ?: [source isEqualToString:@"binilyrics"] ? RLProvidedBy(@"BiniLyrics (lrc.red)", [NSURL URLWithString:@"https://lrc.red"]) : RLProvidedBy(RLSourceLabel(source), nil), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	return lines;
}

NSString *RLSourceName(NSArray<RLLine *> *lines) { return lines ? objc_getAssociatedObject(lines, @selector(RLSourceName:)) : nil; }
NSAttributedString *RLCredit(NSArray<RLLine *> *lines) { return lines ? objc_getAssociatedObject(lines, @selector(RLCredit:)) : nil; }

double RLClock(NSString *s) {
	double t = 0;
	for (NSString *p in [s componentsSeparatedByString:@":"]) t = t * 60 + p.doubleValue;
	return t;
}

// trailing 1: the disk cache keeps every source's answer, older entries only held the winner
static NSString *RLFetchKey(NSString *title, NSString *artist) {
	BOOL roman = RLBool(@"romanize", NO);
	return [NSString stringWithFormat:@"%@\n%@\n%d1%@%@%@", title, artist, roman, roman && RLBool(@"jaHangul", NO) ? @"h" : @"", roman && RLBool(@"romanBelow", NO) ? @"b" : @"", RLBool(@"furigana", NO) ? @"f" : @""];
}

static NSString *RLPickKey(NSString *title, NSString *artist) { return [NSString stringWithFormat:@"%@\n%@", title, artist]; }

NSString *RLPicked(NSString *title, NSString *artist) { return [RLDefaults dictionaryForKey:@"rl.picks"][RLPickKey(title, artist)]; }

void RLPick(NSString *title, NSString *artist, NSString *source) {
	NSMutableDictionary *picks = [[RLDefaults dictionaryForKey:@"rl.picks"] mutableCopy] ?: [NSMutableDictionary dictionary];
	picks[RLPickKey(title, artist)] = source;
	RLSet(@"picks", picks);
}

static NSInteger RLScore(NSArray<RLLine *> *lines) {
	if ([[lines valueForKeyPath:@"@max.start"] doubleValue] <= 0) return -1;
	NSInteger timed = 0, multi = 0, even = 0;
	for (RLLine *l in lines) {
		NSUInteger n = 0;
		double lo = INFINITY, hi = 0, plo = INFINITY, phi = 0;
		for (RLSyl *s in l.main) {
			double d = s.end - s.start;
			if (d <= 0.001) continue;
			double per = d / MAX(1, [s.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length);
			n++, lo = MIN(lo, d), hi = MAX(hi, d), plo = MIN(plo, per), phi = MAX(phi, per);
		}
		if (!n) continue;
		timed++;
		if (n < 3) continue;
		multi++;
		if (hi - lo < 0.02 || phi < plo * 1.1) even++;
	}
	if (!timed) return 0;
	return multi >= 3 && even * 10 >= multi * 8 ? 1 : 2;
}

static BOOL RLCensored(NSString *s) {
	static NSRegularExpression *censor;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ censor = [NSRegularExpression regularExpressionWithPattern:@"\\*{2,}|\\w\\*+\\w" options:0 error:nil]; });
	return [censor firstMatchInString:s options:0 range:NSMakeRange(0, s.length)] != nil;
}

static NSInteger RLExtras(NSArray<RLLine *> *lines) {
	BOOL clean = YES, duet = NO, bg = NO;
	NSInteger overlaps = 0;
	RLLine *prev = nil;
	for (RLLine *l in lines) {
		if (prev && l.start > prev.start && l.start < prev.end - 0.5) overlaps++;
		prev = l;
		bg |= l.bg.count > 0;
		duet |= l.right;
		NSString *s = [[[l.main arrayByAddingObjectsFromArray:l.bg ?: @[]] valueForKey:@"text"] componentsJoinedByString:@" "];
		if (clean && RLCensored(s)) clean = NO;
	}
	return (overlaps >= 2) * 8 + clean * 4 + duet * 2 + bg;
}

static NSString *RLScriptOf(NSArray<RLLine *> *lines) {
	NSCharacterSet *letter = NSCharacterSet.letterCharacterSet;
	NSUInteger hangul = 0, cjk = 0, letters = 0;
	for (RLLine *l in lines) {
		NSString *s = [[l.main valueForKey:@"text"] componentsJoinedByString:@""];
		for (NSUInteger i = 0; i < s.length; i++) {
			unichar c = [s characterAtIndex:i];
			if (![letter characterIsMember:c]) continue;
			letters++;
			if ((c >= 0xAC00 && c <= 0xD7A3) || (c >= 0x1100 && c <= 0x11FF) || (c >= 0x3130 && c <= 0x318F)) hangul++;
			else if ((c >= 0x3040 && c <= 0x30FF) || (c >= 0x3400 && c <= 0x9FFF)) cjk++;
		}
	}
	return [NSString stringWithFormat:@"%d%d", hangul * 20 > letters, cjk * 20 > letters];
}

static NSDictionary<NSString *, NSNumber *> *RLStarts(NSArray<RLLine *> *lines) {
	NSMutableDictionary *m = [NSMutableDictionary dictionary];
	NSCountedSet *keys = [NSCountedSet set];
	for (RLLine *l in lines)
		if (l.key.length >= 4) [keys addObject:l.key], m[l.key] = @(l.start);
	for (NSString *k in keys)
		if ([keys countForObject:k] > 1) [m removeObjectForKey:k];
	return m;
}

static double RLOffset(NSDictionary *a, NSDictionary *b) {
	NSMutableArray<NSNumber *> *d = [NSMutableArray array];
	[a enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSNumber *t, BOOL *stop) {
		if (b[k]) [d addObject:@(t.doubleValue - [b[k] doubleValue])];
	}];
	if (d.count < 3) return NAN;
	return [[d sortedArrayUsingSelector:@selector(compare:)][d.count / 2] doubleValue];
}

static NSSet<NSString *> *RLGrams(NSArray<RLLine *> *lines) {
	NSMutableSet *g = [NSMutableSet set];
	for (RLLine *l in lines)
		for (NSUInteger i = 0; i + 3 <= l.key.length; i++) [g addObject:[l.key substringWithRange:NSMakeRange(i, 3)]];
	return g;
}

// Measured on 9 songs: the same song from two sources shares >= 93% of its trigrams, two different songs <= 39%.
static BOOL RLSameWords(NSSet *a, NSSet *b) {
	if (!a.count || !b.count) return YES;
	NSMutableSet *both = [a mutableCopy];
	[both intersectSet:b];
	return both.count >= 0.6 * MIN(a.count, b.count);
}

@interface RLJob : NSObject
@property (nonatomic) NSMutableArray *dones, *keeps, *settles;
@property (nonatomic) NSArray<RLLine *> *lines, *raw;
@property (nonatomic) NSUInteger fixed;
@property (nonatomic, copy) NSString *source, *pick, *script;
@property (nonatomic) NSData *payload;
@property (nonatomic) NSInteger score, timing, extras, agree;
@property (nonatomic) BOOL shifted, minority;
@property (nonatomic) NSMutableArray<RLJob *> *seen;
@property (nonatomic) NSSet<NSString *> *grams;
@property (nonatomic) NSDictionary<NSString *, NSNumber *> *starts;
@property (nonatomic) NSDate *fetched;
@property (nonatomic) NSMutableArray<NSString *> *stale;
@end
@implementation RLJob
@end

static RLJob *RLCandidate(NSString *source, NSData *d, BOOL romanize) {
	NSArray *lines = RLParseAs(source, d, romanize);
	if (!lines) return nil;
	RLJob *c = [RLJob new];
	c.lines = lines;
	c.source = source;
	c.payload = d;
	c.fetched = NSDate.date;
	c.timing = RLScore(lines);
	c.extras = RLExtras(lines);
	// Musixmatch word timing is often off: its word sync beats line-only sources but loses to any other word source
	NSInteger timing = c.timing < 2 ? MIN(c.timing, 0) : [source isEqualToString:@"musixmatch"] ? 1 : 2;
	c.score = timing * 80 + ((c.extras & 3) + (c.extras >> 3)) * 10 + (NSInteger)(kRLSources.count - [kRLSources indexOfObject:source]);
	c.grams = RLGrams(lines);
	c.script = RLScriptOf(lines);
	if (c.timing >= 0) c.starts = RLStarts(lines);
	return c;
}

// sources agreeing outrank better timing (a source can answer another song with the same title); the user's pick outranks both
static NSInteger RLRank(RLJob *x, NSArray<RLJob *> *seen, NSString *pick) {
	NSCountedSet *scripts = [NSCountedSet set];
	NSUInteger top = 0;
	for (RLJob *y in seen) [scripts addObject:y.script];
	for (NSString *s in scripts) top = MAX(top, [scripts countForObject:s]);
	NSInteger n = 0, compared = 0, off = 0;
	for (RLJob *y in seen) {
		if (y == x || !RLSameWords(x.grams, y.grams)) continue;
		n++;
		double o = x.starts && y.starts ? RLOffset(x.starts, y.starts) : NAN;
		if (isnan(o)) continue;
		compared++;
		off += fabs(o) > 1.0;
	}
	x.agree = n;
	x.shifted = compared >= 2 && off * 2 > compared;
	x.minority = [scripts countForObject:x.script] < top;
	return ([x.source isEqualToString:pick] ? 100000000 : 0) + n * 10000 - x.minority * 1000 - x.shifted * 300 + x.score;
}

static RLJob *RLBest(NSArray<RLJob *> *seen, NSString *pick) {
	RLJob *best;
	NSInteger bestRank = NSIntegerMin;
	for (RLJob *x in seen) {
		NSInteger rank = RLRank(x, seen, pick);
		if (rank > bestRank) bestRank = rank, best = x;
	}
	return best;
}

@interface RLToken : NSObject
@property (nonatomic, copy) NSString *word, *norm;
@property (nonatomic) NSUInteger line, part;
@property (nonatomic) NSRange core;
@property (nonatomic) double at;
@property (nonatomic) BOOL censored;
@end
@implementation RLToken
@end

static NSArray<RLToken *> *RLTokens(NSArray<RLLine *> *lines) {
	static NSRegularExpression *word;
	static NSCharacterSet *keep;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		word = [NSRegularExpression regularExpressionWithPattern:@"\\S+" options:0 error:nil];
		NSMutableCharacterSet *k = NSCharacterSet.alphanumericCharacterSet.mutableCopy;
		[k addCharactersInString:@"*"];
		keep = k;
	});
	NSMutableArray<RLToken *> *out = [NSMutableArray array];
	[lines enumerateObjectsUsingBlock:^(RLLine *l, NSUInteger li, BOOL *stop) {
		NSArray *parts = @[ l.main ?: @[], l.bg ?: @[] ];
		for (NSUInteger part = 0; part < 2; part++) {
			NSString *joined = [[parts[part] valueForKey:@"text"] componentsJoinedByString:@""];
			for (NSTextCheckingResult *m in [word matchesInString:joined options:0 range:NSMakeRange(0, joined.length)]) {
				NSUInteger a = m.range.location, b = NSMaxRange(m.range);
				while (a < b && ![keep characterIsMember:[joined characterAtIndex:a]]) a++;
				while (b > a && ![keep characterIsMember:[joined characterAtIndex:b - 1]]) b--;
				if (a == b) continue;
				RLToken *t = [RLToken new];
				t.core = NSMakeRange(a, b - a);
				t.word = [joined substringWithRange:t.core];
				t.norm = [[t.word.lowercaseString componentsSeparatedByCharactersInSet:keep.invertedSet] componentsJoinedByString:@""];
				t.line = li, t.part = part, t.at = l.start;
				t.censored = RLCensored(t.word);
				[out addObject:t];
			}
		}
	}];
	return out;
}

static BOOL RLFits(RLToken *a, RLToken *b) {
	if (!a.censored) return [a.norm isEqualToString:b.norm];
	NSString *head = [a.norm substringToIndex:[a.norm rangeOfString:@"*"].location];
	NSString *tail = [a.norm substringFromIndex:NSMaxRange([a.norm rangeOfString:@"*" options:NSBackwardsSearch])];
	return b.norm.length > head.length + tail.length && (!head.length || [b.norm hasPrefix:head]) && (!tail.length || [b.norm hasSuffix:tail]);
}

// the same word in another source, 2+ of the 2 words on each side lining up; repeats go to the nearest in time
static RLToken *RLDonor(NSArray<RLToken *> *mine, NSInteger i, NSArray<RLToken *> *o) {
	RLToken *found;
	NSInteger most = 0;
	double near = INFINITY;
	for (NSInteger j = 0; j < (NSInteger)o.count; j++) {
		if (o[j].censored || !RLFits(mine[i], o[j])) continue;
		NSInteger hits = 0;
		for (NSInteger d = -2; d <= 2; d++)
			if (d && i + d >= 0 && j + d >= 0 && i + d < (NSInteger)mine.count && j + d < (NSInteger)o.count) hits += RLFits(mine[i + d], o[j + d]);
		double gap = fabs(o[j].at - mine[i].at);
		if (hits >= 2 && (hits > most || (hits == most && gap < near))) most = hits, near = gap, found = o[j];
	}
	return found;
}

static NSString *RLFill(NSString *mask, NSString *word) {
	if (mask.length != word.length) {
		BOOL cap = [NSCharacterSet.uppercaseLetterCharacterSet characterIsMember:[mask characterAtIndex:0]];
		return cap ? [[word substringToIndex:1].uppercaseString stringByAppendingString:[word substringFromIndex:1]] : word;
	}
	NSMutableString *s = mask.mutableCopy;
	for (NSUInteger k = 0; k < s.length; k++)
		if ([s characterAtIndex:k] == '*') [s replaceCharactersInRange:NSMakeRange(k, 1) withString:[word substringWithRange:NSMakeRange(k, 1)]];
	return s;
}

// same length keeps every syllable's timing, otherwise the syllables under the word merge into one
static void RLReplace(NSMutableArray<RLSyl *> *syls, NSRange r, NSString *with) {
	NSInteger first = -1, last = -1;
	NSUInteger at = 0, firstAt = 0, lastAt = 0;
	for (NSUInteger i = 0; i < syls.count; i++) {
		NSUInteger len = syls[i].text.length;
		if (at + len > r.location && at < NSMaxRange(r)) {
			if (first < 0) first = i, firstAt = at;
			last = i, lastAt = at;
		}
		at += len;
	}
	if (first < 0) return;
	if (with.length == r.length) {
		at = firstAt;
		for (NSInteger i = first; i <= last; i++) {
			NSString *t = syls[i].text;
			NSRange in = NSIntersectionRange(NSMakeRange(at, t.length), r);
			syls[i] = RLMakeSyl([t stringByReplacingCharactersInRange:NSMakeRange(in.location - at, in.length) withString:[with substringWithRange:NSMakeRange(in.location - r.location, in.length)]], syls[i].start, syls[i].end);
			at += t.length;
		}
		return;
	}
	NSString *head = [syls[first].text substringToIndex:r.location - firstAt], *tail = [syls[last].text substringFromIndex:NSMaxRange(r) - lastAt];
	syls[first] = RLMakeSyl([NSString stringWithFormat:@"%@%@%@", head, with, tail], syls[first].start, syls[last].end);
	[syls removeObjectsInRange:NSMakeRange(first + 1, last - first)];
}

static NSArray<RLLine *> *RLUncensor(RLJob *best, NSArray<RLJob *> *seen, NSUInteger *fixed) {
	*fixed = 0;
	if (best.extras & 4) return best.lines;
	NSMutableDictionary<NSString *, NSNumber *> *ranks = [NSMutableDictionary dictionary];
	NSMutableArray<RLJob *> *donors = [NSMutableArray array];
	for (RLJob *y in seen)
		if (y != best && RLSameWords(best.grams, y.grams)) [donors addObject:y], ranks[y.source] = @(RLRank(y, seen, nil));
	if (!donors.count) return best.lines;
	[donors sortUsingComparator:^NSComparisonResult(RLJob *a, RLJob *b) { return [ranks[b.source] compare:ranks[a.source]]; }];
	NSMutableArray<NSArray<RLToken *> *> *pools = [NSMutableArray array];
	for (RLJob *y in donors) [pools addObject:RLTokens(y.lines)];
	NSArray<RLToken *> *mine = RLTokens(best.lines);
	NSMutableDictionary<NSNumber *, NSMutableArray *> *edits = [NSMutableDictionary dictionary];
	for (NSInteger i = 0; i < (NSInteger)mine.count; i++) {
		RLToken *w = mine[i], *found;
		if (!w.censored) continue;
		for (NSArray<RLToken *> *o in pools)
			if ((found = RLDonor(mine, i, o))) break;
		if (!found) continue;
		if (!edits[@(w.line)]) edits[@(w.line)] = [NSMutableArray array];
		[edits[@(w.line)] addObject:@[ w, RLFill(w.word, found.word) ]];
		(*fixed)++;
	}
	if (!*fixed) return best.lines;
	NSMutableArray<RLLine *> *out = best.lines.mutableCopy;
	[edits enumerateKeysAndObjectsUsingBlock:^(NSNumber *li, NSMutableArray *list, BOOL *stop) {
		RLLine *src = out[li.unsignedIntegerValue], *l = [RLLine new];
		NSMutableArray *main = src.main.mutableCopy, *bg = src.bg.mutableCopy ?: [NSMutableArray array];
		for (NSArray *e in [list reverseObjectEnumerator]) {
			RLToken *w = e[0];
			RLReplace(w.part ? bg : main, w.core, e[1]);
		}
		l.start = src.start, l.end = src.end, l.main = main, l.bg = bg, l.tr = src.tr, l.ro = src.ro, l.mx = src.mx;
		l.key = src.key, l.lang = src.lang, l.right = src.right, l.trOwn = src.trOwn;
		out[li.unsignedIntegerValue] = l;
	}];
	NSArray *res = out.copy;
	objc_setAssociatedObject(res, @selector(RLSourceName:), RLSourceName(best.lines), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	objc_setAssociatedObject(res, @selector(RLCredit:), RLCredit(best.lines), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	return res;
}

static BOOL RLChoose(RLJob *j) {
	RLJob *best = RLBest(j.seen, j.pick);
	if (!best) return NO;
	NSUInteger fixed;
	NSArray *lines = RLUncensor(best, j.seen, &fixed);
	if (best.lines == j.raw && fixed == j.fixed) return NO;
	RLLog(@"%@: %lu lines (score %ld, %ld agree%@%@)%@", best.source, (unsigned long)best.lines.count, (long)best.score, (long)best.agree, [best.source isEqualToString:j.pick] ? @", picked" : @"", fixed ? [NSString stringWithFormat:@", %lu uncensored", (unsigned long)fixed] : @"", j.lines ? [@" replacing " stringByAppendingString:j.source] : @"");
	j.lines = lines;
	j.raw = best.lines;
	j.fixed = fixed;
	j.source = best.source;
	return YES;
}

static void RLDeliver(NSArray *dones, NSArray *lines) {
	for (void (^f)(NSArray *) in dones) dispatch_async(dispatch_get_main_queue(), ^{ f(lines); });
}

static RLJob *RLFromDisk(NSString *base, BOOL romanize) {
	RLJob *j = [RLJob new];
	j.seen = [NSMutableArray array];
	j.stale = [NSMutableArray array];
	NSFileManager *fm = NSFileManager.defaultManager;
	for (NSString *source in kRLSources) {
		NSString *path = RLDiskFile(base, source);
		NSData *d = [NSData dataWithContentsOfFile:path];
		if (!d) continue;
		if ([source isEqualToString:@"spicy"] && (!d.length || RLSpicyOld(path))) {
			if (d.length) [NSData.data writeToFile:path atomically:NO];
			[j.stale addObject:source];
			continue;
		}
		if ([source isEqualToString:@"unison"] && d.length && *(const char *)d.bytes != '{') [j.stale addObject:source];
		RLJob *c = RLCandidate(source, d, romanize);
		if (!c) continue;
		double t = RLFetchedAt(path);
		if (t) c.fetched = [NSDate dateWithTimeIntervalSince1970:t];
		[fm setAttributes:@{ NSFileModificationDate: NSDate.date } ofItemAtPath:path error:nil];
		[j.seen addObject:c];
	}
	if (!j.seen.count) return nil;
	RLLog(@"%lu sources from disk cache", (unsigned long)j.seen.count);
	return j;
}

static void RLDiskWrite(NSString *base, NSArray<RLJob *> *seen) {
	NSFileManager *fm = NSFileManager.defaultManager;
	for (NSString *s in kRLSources) [fm removeItemAtPath:RLDiskFile(base, s) error:nil];
	for (RLJob *c in seen) {
		NSString *path = RLDiskFile(base, c.source);
		double t = c.fetched.timeIntervalSince1970;
		if ([c.payload writeToFile:path atomically:YES]) setxattr(path.fileSystemRepresentation, "rl.fetched", &t, sizeof t, 0, 0);
	}
}

static dispatch_queue_t gFetchQ;
static NSMutableDictionary<NSString *, RLJob *> *gJobs;

// Every source is asked at once; the first answer shows and a better one (word timing over line timing)
// replaces it, so done can run more than once.
static void RLFetchIn(NSString *title, NSString *artist, NSString *isrc, double duration, BOOL flush, NSString *keep, void (^done)(NSArray<RLLine *> *lines), dispatch_block_t settled) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		gFetchQ = dispatch_queue_create("rl.fetch", DISPATCH_QUEUE_SERIAL);
		gLyricsCache = [NSCache new];
		gJobs = [NSMutableDictionary dictionary];
	});
	dispatch_queue_t queue = gFetchQ;
	BOOL romanize = RLBool(@"romanize", NO);
	NSString *key = RLFetchKey(title, artist), *pick = RLPicked(title, artist);

	dispatch_async(queue, ^{
		RLJob *job = gJobs[key];
		if (job) {
			[job.dones addObject:done];
			if (keep) [job.keeps addObject:keep];
			if (settled) [job.settles addObject:settled];
			job.pick = pick;
			if (RLChoose(job)) RLDeliver(job.dones, job.lines);
			else if (job.lines) RLDeliver(@[ done ], job.lines);
			return;
		}
		NSString *base = RLDiskPath(key), *kept = keep ?: [RLOfflineDir(title, artist, duration) stringByAppendingPathComponent:@"lyrics"];
		RLJob *hit = flush ? nil : [gLyricsCache objectForKey:key] ?: RLFromDisk(base, romanize) ?: (kept ? RLFromDisk(kept, romanize) : nil);
		if (hit) {
			[gLyricsCache setObject:hit forKey:key];
			hit.pick = pick;
			RLChoose(hit);
			RLDeliver(@[ done ], hit.lines);
			if (keep) RLDiskWrite(keep, hit.seen);
			NSArray<NSString *> *stale = hit.stale;
			hit.stale = nil;
			for (NSString *s in stale) {
				dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
					RLJob *c = RLCandidate(s, [s isEqualToString:@"spicy"] ? RLSpicyGet(title, artist, isrc, duration) : RLUnisonGet(title, artist, duration), romanize);
					if (c) dispatch_async(queue, ^{
						[hit.seen filterUsingPredicate:[NSPredicate predicateWithFormat:@"source != %@", s]];
						[hit.seen addObject:c];
						if (RLChoose(hit)) RLDeliver(@[ done ], hit.lines);
						RLDiskWrite(base, hit.seen);
						if (kept) RLDiskWrite(kept, hit.seen);
					});
				});
			}
			if (settled) settled();
			return;
		}
		if (flush) RLDiskWrite(base, nil);
		RLJob *j = [RLJob new];
		j.dones = [NSMutableArray arrayWithObject:done];
		j.keeps = [NSMutableArray arrayWithObjects:kept, nil];
		j.settles = [NSMutableArray arrayWithObjects:settled, nil];
		j.seen = [NSMutableArray array];
		j.pick = pick;
		gJobs[key] = j;

		void (^offer)(NSString *, NSData *) = ^(NSString *source, NSData *d) {
			RLJob *c = RLCandidate(source, d, romanize);
			if (c) dispatch_async(queue, ^{
				[j.seen addObject:c];
				if (RLChoose(j)) RLDeliver(j.dones, j.lines);
			});
		};
		dispatch_group_t group = dispatch_group_create();
		dispatch_queue_t net = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
		dispatch_group_async(group, net, ^{ offer(@"unison", RLUnisonGet(title, artist, duration)); });
		dispatch_group_async(group, net, ^{ offer(@"binilyrics", RLBiniGet(title, artist, isrc, duration)); });
		dispatch_group_async(group, net, ^{ offer(@"lrclib", RLLrclibGet(title, artist, duration)); });
		dispatch_group_async(group, net, ^{ offer(@"spicy", RLSpicyGet(title, artist, isrc, duration)); });
		dispatch_group_async(group, net, ^{ offer(@"musixmatch", RLMxmGet(title, artist, isrc, duration)); });
		dispatch_group_async(group, net, ^{ offer(@"betterlyrics", RLBetterGet(title, artist, duration)); });
		dispatch_group_async(group, net, ^{ offer(@"youlyplus", RLYoulyGet(title, artist, isrc, duration)); });
		dispatch_group_async(group, net, ^{ offer(@"paxsenix", RLPaxGet(title, artist, duration)); });
		dispatch_group_async(group, net, ^{ offer(@"kugou", RLKugouGet(title, artist, duration)); });
		dispatch_group_notify(group, queue, ^{
			[gJobs removeObjectForKey:key];
			if (j.lines) {
				[gLyricsCache setObject:j forKey:key];
				RLDiskWrite(base, j.seen);
				for (NSString *k in j.keeps) RLDiskWrite(k, j.seen);
			} else RLDeliver(j.dones, nil);
			j.dones = nil;
			RLLog(@"lyrics settled: %@", j.source ?: @"none");
			for (dispatch_block_t f in j.settles) f();
		});
	});
}

void RLFetch(NSString *title, NSString *artist, NSString *isrc, double duration, BOOL flush, void (^done)(NSArray<RLLine *> *lines)) {
	RLFetchIn(title, artist, isrc, duration, flush, nil, done, nil);
}

void RLFetchKeep(NSString *title, NSString *artist, NSString *isrc, double duration, NSString *keep, dispatch_block_t settled) {
	RLFetchIn(title, artist, isrc, duration, NO, keep, ^(NSArray<RLLine *> *lines) {}, settled);
}

void RLProviders(NSString *title, NSString *artist, void (^done)(NSArray<NSString *> *sources, NSString *autoSource)) {
	if (!gFetchQ || !title || !artist) { done(@[], nil); return; }
	NSString *key = RLFetchKey(title, artist);
	dispatch_async(gFetchQ, ^{
		RLJob *j = gJobs[key] ?: [gLyricsCache objectForKey:key];
		if (!j && (j = RLFromDisk(RLDiskPath(key), RLBool(@"romanize", NO)))) [gLyricsCache setObject:j forKey:key];
		NSArray *have = [j.seen valueForKey:@"source"] ?: @[];
		NSArray *sources = [kRLSources filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF IN %@", have]];
		NSString *autoSource = RLBest(j.seen, nil).source;
		dispatch_async(dispatch_get_main_queue(), ^{ done(sources, autoSource); });
	});
}

void RLCompareLyrics(NSString *title, NSString *artist, void (^done)(NSArray<NSDictionary *> *items)) {
	if (!gFetchQ || !title || !artist) { done(@[]); return; }
	NSString *key = RLFetchKey(title, artist);
	dispatch_async(gFetchQ, ^{
		RLJob *j = gJobs[key] ?: [gLyricsCache objectForKey:key];
		if (!j && (j = RLFromDisk(RLDiskPath(key), RLBool(@"romanize", NO)))) [gLyricsCache setObject:j forKey:key];
		NSMutableDictionary<NSString *, NSNumber *> *ranks = [NSMutableDictionary dictionary];
		NSMutableArray<NSDictionary *> *items = [NSMutableArray array];
		for (RLJob *x in j.seen) ranks[x.source] = @(RLRank(x, j.seen, nil));
		for (RLJob *x in [j.seen sortedArrayUsingComparator:^NSComparisonResult(RLJob *a, RLJob *b) { return [ranks[b.source] compare:ranks[a.source]]; }]) {
			NSMutableArray *tags = [NSMutableArray arrayWithObject:@[ RLL(@"Unsynced"), RLL(@"Line sync"), RLL(@"Evenly split"), RLL(@"Word sync") ][x.timing + 1]];
			if (!(x.extras & 4)) [tags addObject:RLL(@"Censored")];
			if (x.extras & 2) [tags addObject:RLL(@"Duet")];
			if (x.extras & 1) [tags addObject:RLL(@"Background vocals")];
			if (x.extras & 8) [tags addObject:RLL(@"Overlapping lines")];
			if (x.shifted) [tags addObject:RLL(@"Timing off")];
			if (x.minority) [tags addObject:RLL(@"Different script")];
			if (x.agree) [tags addObject:[NSString stringWithFormat:RLL(@"Matches %ld"), (long)x.agree]];
			[tags addObject:[NSString stringWithFormat:RLL(@"%lu lines"), (unsigned long)x.lines.count]];
			[items addObject:@{ @"source": x.source, @"label": RLSourceLabel(x.source), @"lines": x.lines, @"tags": tags }];
		}
		dispatch_async(dispatch_get_main_queue(), ^{ done(items); });
	});
}
