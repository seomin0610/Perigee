#import "RL.h"
#import <os/log.h>
#import <CommonCrypto/CommonDigest.h>
#import <objc/runtime.h>
#import <NaturalLanguage/NaturalLanguage.h>

@implementation RLSyl
@end
@implementation RLLine
@end

static id RLAs(id v, Class c) { return [v isKindOfClass:c] ? v : nil; }

static NSMutableArray<NSString *> *gLog;

void RLLogLine(NSString *line) {
	os_log(OS_LOG_DEFAULT, "[PerigeeLyrics] %{public}@", line);
	static NSDateFormatter *f;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		gLog = [NSMutableArray array];
		f = [NSDateFormatter new];
		f.dateFormat = @"HH:mm:ss";
	});
	@synchronized(gLog) {
		[gLog addObject:[NSString stringWithFormat:@"%@ %@", [f stringFromDate:NSDate.date], line]];
		if (gLog.count > 60) [gLog removeObjectAtIndex:0];
	}
}

NSArray<NSString *> *RLLogLines(void) {
	if (!gLog) return @[];
	@synchronized(gLog) { return [gLog copy]; }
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

static NSInteger RLSend(NSString *url, NSDictionary *headers, NSData *post, NSTimeInterval timeout, NSData **out) {
	NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:timeout];
	[headers enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSString *v, BOOL *stop) { [req setValue:v forHTTPHeaderField:k]; }];
	if (post) req.HTTPMethod = @"POST", req.HTTPBody = post;
	__block NSInteger status = 0;
	__block NSData *body;
	dispatch_semaphore_t sem = dispatch_semaphore_create(0);
	[[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
		status = e ? 0 : ((NSHTTPURLResponse *)r).statusCode;
		body = d;
		dispatch_semaphore_signal(sem);
	}] resume];
	dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
	if (out) *out = body;
	return status;
}

NSInteger RLGet(NSString *url, NSDictionary *headers, NSTimeInterval timeout, NSData **out) { return RLSend(url, headers, nil, timeout, out); }
NSInteger RLPost(NSString *url, NSDictionary *headers, NSData *body, NSTimeInterval timeout, NSData **out) { return RLSend(url, headers, body, timeout, out); }

NSString *RLEnc(NSString *s) {
	static NSCharacterSet *ok;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ ok = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"]; });
	return [s stringByAddingPercentEncodingWithAllowedCharacters:ok] ?: @"";
}

static NSCache *gLyricsCache;

void RLClearCache(void) { [gLyricsCache removeAllObjects]; }

static const NSUInteger kRLDiskMax = 5000;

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

static NSArray<RLLine *> *RLParseAs(NSString *source, NSData *d, BOOL romanize) {
	if (!d.length) return nil;
	NSAttributedString *credit;
	NSArray *lines = [source isEqualToString:@"musixmatch"] ? RLParseMxm(d)
		: [source isEqualToString:@"spicy"] ? RLParseSpicy(d, romanize, &credit)
		: [source isEqualToString:@"lrclib"] || [source isEqualToString:@"kugou"] ? RLParseLrclib(d)
		: [source isEqualToString:@"youlyplus"] ? RLParseYouly(d)
		: [source isEqualToString:@"paxsenix"] ? RLParsePax(d, romanize)
		: RLParseTTML(d, romanize);
	if (lines.count && RLBool(@"brackets", YES)) lines = RLBrackets(lines);
	if (!lines.count) return nil;
	if (romanize) RLRomanize(lines);
	objc_setAssociatedObject(lines, @selector(RLSourceName:), RLSourceLabel(source), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	objc_setAssociatedObject(lines, @selector(RLCredit:), credit ?: [[NSAttributedString alloc] initWithString:[NSString stringWithFormat:RLL(@"Lyrics provided by %@", @"가사 제공: %@"), RLSourceLabel(source)]], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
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
	return [NSString stringWithFormat:@"%@\n%@\n%d1", title, artist, RLBool(@"romanize", NO)];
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
	for (RLLine *l in lines)
		for (RLSyl *s in l.main)
			if (s.end - s.start > 0.001) return 2;
	return 0;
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
@property (nonatomic) NSArray<RLLine *> *lines;
@property (nonatomic, copy) NSString *source, *pick;
@property (nonatomic) NSData *payload;
@property (nonatomic) NSInteger score;
@property (nonatomic) NSMutableArray<RLJob *> *seen;
@property (nonatomic) NSSet<NSString *> *grams;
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
	// Musixmatch word timing is often off: its word sync beats line-only sources but loses to any other word source
	c.score = ([source isEqualToString:@"musixmatch"] ? MIN(RLScore(lines), 1) : RLScore(lines)) * 10 + (NSInteger)(kRLSources.count - [kRLSources indexOfObject:source]);
	c.grams = RLGrams(lines);
	return c;
}

// sources agreeing outrank better timing (a source can answer another song with the same title); the user's pick outranks both
static RLJob *RLBest(NSArray<RLJob *> *seen, NSString *pick, NSInteger *agree) {
	RLJob *best;
	NSInteger bestRank = NSIntegerMin;
	for (RLJob *x in seen) {
		NSInteger n = 0;
		for (RLJob *y in seen) n += y != x && RLSameWords(x.grams, y.grams);
		NSInteger rank = ([x.source isEqualToString:pick] ? 1000000 : 0) + n * 100 + x.score;
		if (rank <= bestRank) continue;
		bestRank = rank, best = x;
		if (agree) *agree = n;
	}
	return best;
}

static BOOL RLChoose(RLJob *j) {
	NSInteger agree = 0;
	RLJob *best = RLBest(j.seen, j.pick, &agree);
	if (!best || best.lines == j.lines) return NO;
	RLLog(@"%@: %lu lines (score %ld, %ld agree%@)%@", best.source, (unsigned long)best.lines.count, (long)best.score, (long)agree, [best.source isEqualToString:j.pick] ? @", picked" : @"", j.lines ? [@" replacing " stringByAppendingString:j.source] : @"");
	j.lines = best.lines;
	j.source = best.source;
	return YES;
}

static void RLDeliver(NSArray *dones, NSArray *lines) {
	for (void (^f)(NSArray *) in dones) dispatch_async(dispatch_get_main_queue(), ^{ f(lines); });
}

static RLJob *RLFromDisk(NSString *base, BOOL romanize) {
	RLJob *j = [RLJob new];
	j.seen = [NSMutableArray array];
	for (NSString *source in kRLSources) {
		NSString *path = RLDiskFile(base, source);
		RLJob *c = RLCandidate(source, [NSData dataWithContentsOfFile:path], romanize);
		if (!c) continue;
		[NSFileManager.defaultManager setAttributes:@{ NSFileModificationDate: NSDate.date } ofItemAtPath:path error:nil];
		[j.seen addObject:c];
	}
	if (!j.seen.count) return nil;
	RLLog(@"%lu sources from disk cache", (unsigned long)j.seen.count);
	return j;
}

static void RLDiskWrite(NSString *base, NSArray<RLJob *> *seen) {
	for (NSString *s in kRLSources) [NSFileManager.defaultManager removeItemAtPath:RLDiskFile(base, s) error:nil];
	for (RLJob *c in seen) [c.payload writeToFile:RLDiskFile(base, c.source) atomically:YES];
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
		NSString *autoSource = RLBest(j.seen, nil, NULL).source;
		dispatch_async(dispatch_get_main_queue(), ^{ done(sources, autoSource); });
	});
}
