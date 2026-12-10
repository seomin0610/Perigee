#import "RL.h"
#import "ServerKey.h"

// Musixmatch answers an anonymous token, which is kept: asking token.get too often gets a captcha.

static NSString *const kAPI = @"https://apic-appmobile.musixmatch.com/ws/1.1/";

static id RLAs(id v, Class c) { return [v isKindOfClass:c] ? v : nil; }

NSDictionary *RLMxm(NSString *method, NSString *query, NSInteger *status) {
	NSString *url = [NSString stringWithFormat:@"%@%@?format=json&app_id=mac-ios-v2.0&%@", kAPI, method, query];
	NSData *d;
	RLGet(url, @{ @"Accept": @"application/json", @"x-mxm-app-version": @"10.1.1", @"X-User-Agent": @"Musixmatch/2025120901 CFNetwork/3860.300.31 Darwin/25.2.0" }, 10, &d);
	NSDictionary *msg = RLAs(RLAs(d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil, NSDictionary.class)[@"message"], NSDictionary.class);
	*status = [RLAs(RLAs(msg[@"header"], NSDictionary.class)[@"status_code"], NSNumber.class) integerValue];
	return RLAs(msg[@"body"], NSDictionary.class);
}

NSString *RLMxmToken(NSString *rejected) {
	@synchronized(RLDefaults) {
		NSString *token = RLAs([RLDefaults objectForKey:@"rl.mxmToken"], NSString.class);
		if (token.length && ![token isEqualToString:rejected]) return token;
		NSInteger st;
		token = RLAs(RLMxm(@"token.get", @"", &st)[@"user_token"], NSString.class);
		RLLog(@"musixmatch: token %@ (%ld)", token.length ? @"received" : @"refused", (long)st);
		if (!token.length) return nil;
		RLSet(@"mxmToken", token);
		return token;
	}
}

static NSArray<NSArray<NSString *> *> *RLMusixmatchFor(NSString *title, NSString *artist, NSString *lang) {
	NSString *token;
	for (int attempt = 0; attempt < 2; attempt++) {
		token = RLMxmToken(token);
		if (!token) return nil;
		NSInteger st;
		NSDictionary *track = RLAs(RLMxm(@"matcher.track.get", [NSString stringWithFormat:@"usertoken=%@&q_track=%@&q_artist=%@", RLEnc(token), RLEnc(title), RLEnc(artist)], &st)[@"track"], NSDictionary.class);
		if (st == 401) continue;
		NSNumber *tid = RLAs(track[@"track_id"], NSNumber.class);
		if (!tid) { RLLog(@"musixmatch: no match for %@ — %@ (%ld)", title, artist, (long)st); return @[]; }
		NSDictionary *body = RLMxm(@"crowd.track.translations.get", [NSString stringWithFormat:@"usertoken=%@&track_id=%@&selected_language=%@&translation_fields_set=minimal&comment_format=text", RLEnc(token), tid, RLEnc(lang)], &st);
		if (st == 401) continue;
		NSMutableArray *map = [NSMutableArray array];
		for (NSDictionary *item in RLAs(body[@"translations_list"], NSArray.class)) {
			NSDictionary *t = RLAs(RLAs(item, NSDictionary.class)[@"translation"], NSDictionary.class);
			NSString *from = RLAs(t[@"snippet"], NSString.class) ?: RLAs(t[@"matched_line"], NSString.class);
			NSString *to = [RLAs(t[@"description"], NSString.class) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
			if (from.length && to.length && ![RLLineKey(to) isEqualToString:RLLineKey(from)]) [map addObject:@[ RLLineKey(from), to ]];
		}
		RLLog(@"musixmatch: %lu %@ lines for %@ — %@", (unsigned long)map.count, lang, title, artist);
		return map;
	}
	return nil;
}

// often has half. VIBE closes on 2026-12-31; after that this fails and Musixmatch is asked alone -- delete it then.
static NSArray<NSArray<NSString *> *> *RLVibeFor(NSString *title, NSString *artist) {
	NSDictionary *h = @{ @"Accept": @"application/json", @"Referer": @"https://vibe.naver.com/" };
	NSString *base = @"https://apis.naver.com/vibeWeb/musicapiweb/";
	NSData *d;
	if (RLGet([NSString stringWithFormat:@"%@v4/searchall?query=%@", base, RLEnc([NSString stringWithFormat:@"%@ %@", title, artist])], h, 8, &d) != 200) return nil;
	id json = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
	NSArray *tracks = RLAs(RLAs(RLAs(RLAs(RLAs(json, NSDictionary.class)[@"response"], NSDictionary.class)[@"result"], NSDictionary.class)[@"trackResult"], NSDictionary.class)[@"tracks"], NSArray.class);
	NSDictionary *track = RLAs(tracks.firstObject, NSDictionary.class);
	NSString *found = RLLineKey(RLAs(track[@"trackTitle"], NSString.class) ?: @""), *want = RLLineKey(title);
	NSNumber *tid = RLAs(track[@"trackId"], NSNumber.class);
	// the artist is not compared: VIBE may name them in another script (米津玄師 for Kenshi Yonezu)
	if (!tid || !found.length || !want.length || !([found hasPrefix:want] || [want hasPrefix:found])) { RLLog(@"vibe: no match for %@ — %@", title, artist); return @[]; }
	if (RLGet([NSString stringWithFormat:@"%@vibe/v4/lyric/%@", base, tid], h, 8, &d) != 200) return nil;
	json = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
	NSDictionary *sync = RLAs(RLAs(RLAs(RLAs(RLAs(json, NSDictionary.class)[@"response"], NSDictionary.class)[@"result"], NSDictionary.class)[@"lyric"], NSDictionary.class)[@"syncLyric"], NSDictionary.class);
	NSArray *orig, *ko;
	for (NSDictionary *c in RLAs(sync[@"contents"], NSArray.class)) {
		NSString *lang = RLAs(RLAs(c, NSDictionary.class)[@"languageType"], NSString.class);
		NSArray *text = RLAs(RLAs(c, NSDictionary.class)[@"text"], NSArray.class);
		if ([lang isEqualToString:@"ko"]) ko = text;
		else if (!orig) orig = text;
	}
	NSMutableArray *map = [NSMutableArray array];
	for (NSUInteger i = 0; i < MIN(orig.count, ko.count); i++) {
		NSString *from = RLAs(orig[i], NSString.class), *to = [RLAs(ko[i], NSString.class) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
		if (RLLineKey(from ?: @"").length && to.length && ![RLLineKey(to) isEqualToString:RLLineKey(from)]) [map addObject:@[ RLLineKey(from), to ]];
	}
	RLLog(@"vibe: %lu ko lines for %@ — %@ (%@)", (unsigned long)map.count, title, artist, tid);
	return map;
}

static NSDictionary<NSNumber *, NSString *> *RLLrc(NSString *lrc) {
	static NSRegularExpression *re;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ re = [NSRegularExpression regularExpressionWithPattern:@"^\\[(\\d+):(\\d+)(?:[.:](\\d+))?\\]" options:0 error:nil]; });
	NSMutableDictionary *out = [NSMutableDictionary dictionary];
	for (NSString *raw in [lrc componentsSeparatedByString:@"\n"]) {
		NSString *line = raw;
		NSMutableArray *times = [NSMutableArray array];
		NSTextCheckingResult *m;
		while ((m = [re firstMatchInString:line options:0 range:NSMakeRange(0, line.length)])) {
			NSString *frac = [m rangeAtIndex:3].location == NSNotFound ? @"" : [line substringWithRange:[m rangeAtIndex:3]];
			double t = [line substringWithRange:[m rangeAtIndex:1]].intValue * 60 + [line substringWithRange:[m rangeAtIndex:2]].intValue + (frac.length ? frac.doubleValue / pow(10, frac.length) : 0);
			[times addObject:@(llround(t * 100))];
			line = [line substringFromIndex:m.range.length];
		}
		NSString *text = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
		if (text.length) for (NSNumber *t in times) out[t] = text;
	}
	return out;
}

static NSString *RLTitleKey(NSString *s) {
	static NSRegularExpression *re;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ re = [NSRegularExpression regularExpressionWithPattern:@"[\\(\\[（][^\\)\\]）]*[\\)\\]）]" options:0 error:nil]; });
	return RLLineKey([re stringByReplacingMatchesInString:s ?: @"" options:0 range:NSMakeRange(0, s.length) withTemplate:@""]);
}

// NetEase's tlyric is Simplified Chinese, timed with the same tags as its lrc.
static NSArray<NSArray<NSString *> *> *RLNetEaseFor(NSString *title, NSString *artist) {
	NSDictionary *h = @{ @"Referer": @"https://music.163.com/", @"User-Agent": @"Mozilla/5.0" };
	NSString *base = @"https://music.163.com/api/";
	NSData *d;
	if (RLGet([NSString stringWithFormat:@"%@search/get?type=1&limit=10&s=%@", base, RLEnc([NSString stringWithFormat:@"%@ %@", title, artist])], h, 8, &d) != 200) return nil;
	id json = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
	NSArray *songs = RLAs(RLAs(RLAs(json, NSDictionary.class)[@"result"], NSDictionary.class)[@"songs"], NSArray.class);
	NSString *full = RLLineKey(title), *core = RLTitleKey(title), *who = RLLineKey(artist);
	NSNumber *sid;
	NSInteger best = -1;
	for (NSDictionary *s in songs) {
		NSString *name = RLAs(RLAs(s, NSDictionary.class)[@"name"], NSString.class) ?: @"";
		NSInteger score = [RLLineKey(name) isEqualToString:full] ? 4 : [RLTitleKey(name) isEqualToString:core] ? 2 : 0;
		for (NSDictionary *a in RLAs(s[@"artists"], NSArray.class)) {
			NSString *k = RLLineKey(RLAs(RLAs(a, NSDictionary.class)[@"name"], NSString.class) ?: @"");
			if (k.length && who.length && ([who containsString:k] || [k containsString:who])) { score++; break; }
		}
		if (score > best && RLAs(s[@"id"], NSNumber.class)) best = score, sid = s[@"id"];
	}
	if (!sid) { RLLog(@"netease: no match for %@ — %@", title, artist); return @[]; }
	if (RLGet([NSString stringWithFormat:@"%@song/lyric?id=%@&lv=1&tv=-1", base, sid], h, 8, &d) != 200) return nil;
	json = d ? RLAs([NSJSONSerialization JSONObjectWithData:d options:0 error:nil], NSDictionary.class) : nil;
	NSDictionary *orig = RLLrc(RLAs(RLAs(json[@"lrc"], NSDictionary.class)[@"lyric"], NSString.class) ?: @"");
	NSDictionary *zh = RLLrc(RLAs(RLAs(json[@"tlyric"], NSDictionary.class)[@"lyric"], NSString.class) ?: @"");
	NSMutableArray *map = [NSMutableArray array];
	for (NSNumber *t in [orig.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
		NSString *from = orig[t], *to = zh[t];
		if (RLLineKey(from).length && RLLineKey(to ?: @"").length && ![RLLineKey(to) isEqualToString:RLLineKey(from)]) [map addObject:@[ RLLineKey(from), to ]];
	}
	RLLog(@"netease: %lu zh lines for %@ — %@ (%@)", (unsigned long)map.count, title, artist, sid);
	return map;
}

// inside: a may sit anywhere in b, b's extra head and tail are free
static NSUInteger RLLev(NSString *a, NSString *b, BOOL inside) {
	NSUInteger n = b.length, prev[n + 1], cur[n + 1];
	for (NSUInteger j = 0; j <= n; j++) prev[j] = inside ? 0 : j;
	for (NSUInteger i = 1; i <= a.length; i++) {
		cur[0] = i;
		unichar x = [a characterAtIndex:i - 1];
		for (NSUInteger j = 1; j <= n; j++)
			cur[j] = MIN(MIN(prev[j] + 1, cur[j - 1] + 1), prev[j - 1] + (x != [b characterAtIndex:j - 1]));
		memcpy(prev, cur, sizeof(cur));
	}
	NSUInteger d = prev[n];
	for (NSUInteger j = 0; inside && j < n; j++) d = MIN(d, prev[j]);
	return d;
}

// ponytail: O(lines x snippets x len^2), fine for a song; index by prefix if it ever shows in a profile
static NSString *RLMatch(NSString *key, NSArray<NSArray<NSString *> *> *src, BOOL inside) {
	double best = 0.8;
	NSString *out;
	for (NSUInteger i = 0; i < src.count; i++)
		for (NSUInteger n = 1; n <= 2 && i + n <= src.count; n++) {
			// not valueForKey: on the pairs -- KVC on an NSArray maps into each pair's strings and throws
			NSString *k = src[i][0], *text = src[i][1];
			if (n == 2) k = [k stringByAppendingString:src[i + 1][0]], text = [NSString stringWithFormat:@"%@ %@", text, src[i + 1][1]];
			if (inside && (k.length < 0.6 * key.length || k.length > key.length)) continue;
			double r = 1 - (double)(inside ? RLLev(k, key, YES) : RLLev(key, k, NO)) / MAX(1, inside ? k.length : MAX(key.length, k.length));
			if (r > best) best = r, out = text;
		}
	return out;
}

// ponytail: comma nearest the halves' length ratio, else a space; word order can differ, so a space cut may land mid-phrase
static NSArray<NSString *> *RLCut(NSString *text, double ratio) {
	NSUInteger at = 0;
	double gap = 2;
	for (NSString *marks in @[ @",，、", @" " ]) {
		for (NSUInteger i = 1; i + 1 < text.length; i++) {
			double g = fabs((double)i / text.length - ratio);
			if (g < gap && [marks rangeOfString:[text substringWithRange:NSMakeRange(i, 1)]].location != NSNotFound) gap = g, at = i;
		}
		if (at) break;
	}
	NSUInteger from = at;
	if (!at) at = from = [text rangeOfComposedCharacterSequenceAtIndex:MIN(text.length - 1, MAX(1, (NSUInteger)round(text.length * ratio)))].location;
	else if ([text characterAtIndex:at] != ' ') from++;
	NSCharacterSet *ws = NSCharacterSet.whitespaceAndNewlineCharacterSet;
	return @[ [[text substringToIndex:at] stringByTrimmingCharactersInSet:ws], [[text substringFromIndex:from] stringByTrimmingCharactersInSet:ws] ];
}

static NSCache *gMaps;
static dispatch_queue_t gQueue;

static void RLTrInit(void) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		gMaps = [NSCache new];
		gQueue = dispatch_queue_create("rl.translate", DISPATCH_QUEUE_SERIAL);
	});
}

static NSString *RLMapKey(NSString *source, NSString *title, NSString *artist, NSString *lang) {
	return [NSString stringWithFormat:@"%@\n%@\n%@\n%@", source, title, artist, lang];
}

static NSArray *RLReadMap(NSString *file) {
	NSData *d = file ? [NSData dataWithContentsOfFile:file] : nil;
	NSArray *map = RLAs(d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil, NSArray.class);
	for (id pair in map)
		if (![RLAs(pair, NSArray.class) count] || [pair count] != 2 || !RLAs(pair[0], NSString.class) || !RLAs(pair[1], NSString.class)) return nil;
	if (map.count) [NSFileManager.defaultManager setAttributes:@{ NSFileModificationDate: NSDate.date } ofItemAtPath:file error:nil];
	return map.count ? map : nil;
}

static void RLWriteMap(NSArray *map, NSString *file) {
	[NSFileManager.defaultManager createDirectoryAtPath:file.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
	[[NSJSONSerialization dataWithJSONObject:map options:0 error:nil] writeToFile:file atomically:YES];
}

static NSString *RLKeptMapFile(NSString *dir, NSString *source, NSString *lang) {
	return dir ? [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.%@.json", source, lang]] : nil;
}

static void RLSaveMap(NSString *source, NSString *title, NSString *artist, NSString *lang, NSArray *map) {
	NSString *key = RLMapKey(source, title, artist, lang);
	[gMaps setObject:map forKey:key];
	if (!map.count) return;
	RLWriteMap(map, [RLCacheBase(key) stringByAppendingPathExtension:@"tr"]);
	NSString *kept = RLOfflineDir(title, artist, 0);
	if (kept) RLWriteMap(map, RLKeptMapFile([kept stringByAppendingPathComponent:@"tr"], source, lang));
}

static NSArray *RLMapFor(NSString *source, NSString *title, NSString *artist, NSString *lang, BOOL fetch) {
	NSString *key = RLMapKey(source, title, artist, lang);
	NSArray *map = [gMaps objectForKey:key];
	if (map) return map;
	NSString *kept = RLOfflineDir(title, artist, 0);
	map = RLReadMap([RLCacheBase(key) stringByAppendingPathExtension:@"tr"]) ?: RLReadMap(RLKeptMapFile([kept stringByAppendingPathComponent:@"tr"], source, lang));
	if (map) {
		[gMaps setObject:map forKey:key];
		return map;
	}
	if (!fetch || [source isEqualToString:@"perigee"]) return nil;
	map = [source isEqualToString:@"vibe"] ? RLVibeFor(title, artist) : [source isEqualToString:@"netease"] ? RLNetEaseFor(title, artist) : RLMusixmatchFor(title, artist, lang);
	if (map) RLSaveMap(source, title, artist, lang, map);
	return map;
}

static NSArray<NSString *> *RLTrOrder(NSString *lang, BOOL ai) {
	return [lang isEqualToString:@"ko"] ? (ai ? @[ @"vibe", @"perigee", @"musixmatch" ] : @[ @"vibe", @"musixmatch" ]) : [lang isEqualToString:@"zh"] ? @[ @"netease", @"musixmatch" ] : @[ @"musixmatch" ];
}

NSString *RLTrLabel(NSString *source) {
	return @{ @"vibe": @"NAVER VIBE", @"perigee": @"Perigee AI", @"musixmatch": @"Musixmatch", @"netease": @"NetEase" }[source] ?: source;
}

static NSString *RLTrPickKey(NSString *title, NSString *artist, NSString *lang) { return [NSString stringWithFormat:@"%@\n%@\n%@", title, artist, lang]; }

NSString *RLTrPicked(NSString *title, NSString *artist, NSString *lang) { return [RLDefaults dictionaryForKey:@"rl.trPicks"][RLTrPickKey(title, artist, lang)]; }

void RLTrPick(NSString *title, NSString *artist, NSString *lang, NSString *source) {
	NSMutableDictionary *picks = [[RLDefaults dictionaryForKey:@"rl.trPicks"] mutableCopy] ?: [NSMutableDictionary dictionary];
	picks[RLTrPickKey(title, artist, lang)] = source;
	RLSet(@"trPicks", picks);
}

static NSArray *RLFill(NSArray<RLLine *> *lines, NSArray<NSString *> *sources, NSString *title, NSString *artist, NSString *lang) {
	NSMutableArray *found = [NSMutableArray array];
	for (NSUInteger i = 0; i < lines.count; i++) [found addObject:NSNull.null];
	for (NSString *source in sources) {
		if (![found containsObject:NSNull.null]) break;
		NSArray *map = RLMapFor(source, title, artist, lang, YES);
		if (!map) continue;
		for (NSUInteger i = 0; i < lines.count && map.count; i++) {
			if (found[i] != NSNull.null || !lines[i].key.length) continue;
			NSString *text = RLMatch(lines[i].key, map, NO);
			if (text) found[i] = text;
		}
		for (NSUInteger i = 0; i + 1 < lines.count && map.count; i++) {
			if (found[i] != NSNull.null || found[i + 1] != NSNull.null || !lines[i].key.length || !lines[i + 1].key.length) continue;
			NSString *text = RLMatch([lines[i].key stringByAppendingString:lines[i + 1].key], map, NO);
			if (text.length < 2) continue;
			NSArray<NSString *> *two = RLCut(text, (double)lines[i].key.length / (lines[i].key.length + lines[i + 1].key.length));
			found[i] = two[0], found[i + 1] = two[1];
		}
		for (NSUInteger i = 0; i < lines.count && map.count; i++) {
			if (found[i] != NSNull.null || !lines[i].key.length) continue;
			NSString *text = RLMatch(lines[i].key, map, YES);
			if (text) found[i] = text;
		}
	}
	return found;
}

static NSUInteger RLCount(NSArray *found) {
	return [found indexesOfObjectsPassingTest:^BOOL(id x, NSUInteger i, BOOL *stop) { return x != NSNull.null; }].count;
}

static BOOL RLApply(NSArray<RLLine *> *lines, NSArray *found, NSString *lang, BOOL own) {
	BOOL changed = NO;
	for (NSUInteger i = 0; i < lines.count; i++) {
		RLLine *l = lines[i];
		NSString *text = found[i] == NSNull.null ? @"" : found[i];
		NSArray *old = l.mx[lang];
		if (old && l.trOwn == own && [[[old valueForKey:@"text"] componentsJoinedByString:@""] isEqualToString:text]) continue;
		if (!l.mx) l.mx = [NSMutableDictionary dictionary];
		l.mx[lang] = text.length ? RLWords(text, l.start) : @[];
		l.trOwn = own;
		changed = YES;
	}
	return changed;
}

static NSString *const kRLAI = @"https://perigee.waterwave.space/api/krTranslate";

static NSString *RLServerKey(void) {
#ifdef RL_SERVER_BLOB
	static const unsigned char blob[] = RL_SERVER_BLOB;
	char out[sizeof blob + 1];
	for (size_t i = 0; i < sizeof blob; i++) out[i] = (char)(blob[i] ^ ((0x5B + 7 * i) & 0xFF));
	out[sizeof blob] = 0;
	return @(out);
#else
	return @"";
#endif
}

// Cloudflare cuts at 100 s while the server keeps translating, so the same request goes again
static NSArray<NSArray<NSString *> *> *RLPerigeeFor(NSString *trackId) {
	NSData *body = [NSJSONSerialization dataWithJSONObject:@{ @"trackId": trackId } options:0 error:nil];
	for (int attempt = 0; attempt < 4; attempt++) {
		NSData *d;
		NSInteger st = RLPost(kRLAI, @{ @"Content-Type": @"application/json", @"Authorization": [@"Bearer " stringByAppendingString:RLServerKey()] }, body, 100, &d);
		NSDictionary *j = RLAs(d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil, NSDictionary.class);
		if (st == 200) {
			NSMutableArray *map = [NSMutableArray array];
			for (id item in RLAs(j[@"lines"], NSArray.class)) {
				NSDictionary *e = RLAs(item, NSDictionary.class);
				NSString *from = RLAs(e[@"en"], NSString.class) ?: @"", *to = [RLAs(e[@"ko"], NSString.class) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
				if (RLLineKey(from).length && to.length && ![RLLineKey(to) isEqualToString:RLLineKey(from)]) [map addObject:@[ RLLineKey(from), to ]];
			}
			RLLog(@"perigee ai: %lu ko lines for %@ (%@%@)", (unsigned long)map.count, trackId, j[@"source"], [j[@"cached"] boolValue] ? @", cached" : @"");
			return map;
		}
		RLLog(@"perigee ai: %ld %@ for %@", (long)st, j[@"error"] ?: @"", trackId);
		if (st == 404 || st == 422) return @[];
		if (st && st != 502 && st != 504 && st != 524) return nil;
	}
	return nil;
}

static BOOL RLHasEnglish(NSArray<RLLine *> *lines) {
	NSUInteger en = 0;
	for (RLLine *l in lines) en += l.key.length && RLInLang(l, @"en");
	return en >= 2;
}

static void RLAskAI(NSArray<RLLine *> *lines, NSString *title, NSString *artist, NSString *(^trackId)(void), int tries, void (^done)(BOOL found)) {
	NSString *tid = trackId() ?: @"";
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
		NSArray *map = RLMapFor(@"perigee", title, artist, @"ko", NO);
		if (!map && !tid.length) {
			if (tries < 3) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ RLAskAI(lines, title, artist, trackId, tries + 1, done); });
			return;
		}
		if (!map && (map = RLPerigeeFor(tid))) RLSaveMap(@"perigee", title, artist, @"ko", map);
		if (!map.count) return;
		dispatch_async(gQueue, ^{
			NSString *pick = RLTrPicked(title, artist, @"ko");
			if (pick && ![pick isEqualToString:@"perigee"]) return;
			NSArray *found = RLFill(lines, pick ? @[ pick ] : RLTrOrder(@"ko", YES), title, artist, @"ko");
			dispatch_async(dispatch_get_main_queue(), ^{
				if (RLApply(lines, found, @"ko", pick != nil)) done(YES);
			});
		});
	});
}

void RLTranslate(NSArray<RLLine *> *lines, NSString *title, NSString *artist, NSString *lang, NSString *(^trackId)(void), void (^done)(BOOL found)) {
	RLTrInit();
	if (!lines.count || !title.length || !artist.length) { done(NO); return; }
	NSString *pick = RLTrPicked(title, artist, lang);
	BOOL ai = trackId && [lang isEqualToString:@"ko"] && (!pick || [pick isEqualToString:@"perigee"]);
	dispatch_async(gQueue, ^{
		NSArray *sources = pick ? ([pick isEqualToString:@"lyrics"] ? @[] : @[ pick ]) : RLTrOrder(lang, ai);
		NSArray *found = RLFill(lines, sources, title, artist, lang);
		BOOL ask = ai && pick;
		if (ai && !pick) {
			NSArray *vibe = RLFill(lines, @[ @"vibe" ], title, artist, lang);
			for (NSUInteger i = 0; i < vibe.count; i++) ask |= lines[i].key.length && vibe[i] == NSNull.null;
		}
		dispatch_async(dispatch_get_main_queue(), ^{
			BOOL had = lines.firstObject.mx[lang] != nil;
			done((RLCount(found) || had) && RLApply(lines, found, lang, pick && ![pick isEqualToString:@"lyrics"]));
			if (ask && RLHasEnglish(lines)) RLAskAI(lines, title, artist, trackId, 0, done);
		});
	});
}

void RLTrProviders(NSArray<RLLine *> *lines, NSString *title, NSString *artist, NSString *lang, NSString *trackId, void (^done)(NSArray<NSArray *> *items)) {
	RLTrInit();
	if (!lines.count || !title.length || !artist.length) { done(@[]); return; }
	BOOL ai = [lang isEqualToString:@"ko"] && RLHasEnglish(lines);
	NSUInteger own = 0;
	for (RLLine *l in lines) own += [lang isEqualToString:@"en"] && l.tr.count;
	dispatch_async(gQueue, ^{
		NSMutableArray *items = [NSMutableArray array];
		if (own) [items addObject:@[ @"lyrics", @(own) ]];
		for (NSString *source in RLTrOrder(lang, ai)) {
			if ([source isEqualToString:@"perigee"] && !RLMapFor(source, title, artist, lang, NO)) {
				if (trackId.length) [items addObject:@[ source, @(-1) ]];
				continue;
			}
			NSUInteger n = RLCount(RLFill(lines, @[ source ], title, artist, lang));
			if (n) [items addObject:@[ source, @(n) ]];
		}
		dispatch_async(dispatch_get_main_queue(), ^{ done(items); });
	});
}

void RLTrAuto(NSArray<RLLine *> *lines, NSString *title, NSString *artist, NSString *lang, void (^done)(NSString *source)) {
	RLTrInit();
	if (!lines.count || !title.length || !artist.length) { done(nil); return; }
	NSUInteger own = 0;
	for (RLLine *l in lines) own += [lang isEqualToString:@"en"] && l.tr.count;
	BOOL ai = [lang isEqualToString:@"ko"] && RLHasEnglish(lines);
	dispatch_async(gQueue, ^{
		NSString *best = own ? @"lyrics" : nil;
		NSUInteger most = own, before = 0;
		NSMutableArray *chain = [NSMutableArray array];
		for (NSString *source in RLTrOrder(lang, ai)) {
			[chain addObject:source];
			NSUInteger now = RLCount(RLFill(lines, chain, title, artist, lang));
			if (now - before > most) most = now - before, best = source;
			before = now;
		}
		dispatch_async(dispatch_get_main_queue(), ^{ done(best); });
	});
}

void RLTrCompare(NSArray<RLLine *> *lines, NSString *title, NSString *artist, NSString *lang, void (^done)(NSArray<NSArray *> *items)) {
	RLTrInit();
	if (!lines.count || !title.length || !artist.length) { done(@[]); return; }
	NSMutableArray *own = [NSMutableArray array];
	NSUInteger n = 0;
	for (RLLine *l in lines) {
		NSString *t = [lang isEqualToString:@"en"] && l.tr.count ? [[l.tr valueForKey:@"text"] componentsJoinedByString:@""] : nil;
		[own addObject:t ?: NSNull.null];
		n += t != nil;
	}
	BOOL ai = [lang isEqualToString:@"ko"] && RLHasEnglish(lines);
	dispatch_async(gQueue, ^{
		NSMutableArray *items = [NSMutableArray array];
		if (n) [items addObject:@[ RLSourceName(lines) ?: RLL(@"Lyrics"), own ]];
		for (NSString *source in RLTrOrder(lang, ai)) {
			NSArray *found = RLFill(lines, @[ source ], title, artist, lang);
			if (RLCount(found)) [items addObject:@[ RLTrLabel(source), found ]];
		}
		dispatch_async(dispatch_get_main_queue(), ^{ done(items); });
	});
}

BOOL RLTranslateKeep(NSString *title, NSString *artist, NSString *trackId, NSString *dir) {
	RLTrInit();
	if (!title.length || !artist.length) return YES;
	NSString *lang = RLTrLang();
	BOOL ok = YES;
	for (NSString *source in RLTrOrder(lang, trackId.length > 0)) {
		NSString *file = RLKeptMapFile(dir, source, lang);
		if ([NSFileManager.defaultManager fileExistsAtPath:file]) continue;
		NSArray *map = RLMapFor(source, title, artist, lang, YES);
		if (!map && [source isEqualToString:@"perigee"] && (map = RLPerigeeFor(trackId))) RLSaveMap(source, title, artist, lang, map);
		if (!map) ok = NO;
		else if (map.count) RLWriteMap(map, file);
	}
	RLLog(@"offline translations %@ for %@: %@", lang, title, ok ? @"kept" : @"retry on next launch");
	return ok;
}
