#import "RL.h"

static UIViewController *RLTopVC(void) {
	for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
		if ([scene isKindOfClass:UIWindowScene.class])
			for (UIWindow *w in ((UIWindowScene *)scene).windows) {
				if (!w.isKeyWindow) continue;
				UIViewController *vc = w.rootViewController;
				while (vc.presentedViewController) vc = vc.presentedViewController;
				return vc;
			}
	return nil;
}

@interface RLSettings : NSObject
@end

@implementation RLSettings
+ (NSArray *)ttSections {
	NSString *(^pct)(double) = ^NSString *(double v) { return [NSString stringWithFormat:@"%.0f%%", v * 100]; };
	NSLocale *names = [NSLocale localeWithLocaleIdentifier:RLL(@"en")];
	NSMutableArray *trLangs = [NSMutableArray array];
	for (NSString *code in kRLTrLangs) [trLangs addObject:@[ code, [names localizedStringForLanguageCode:code] ?: code ]];

	NSDictionary *(^sw)(NSString *, NSString *, BOOL) = ^NSDictionary *(NSString *key, NSString *title, BOOL def) {
		return @{ @"type": @"switch", @"key": [@"rl." stringByAppendingString:key], @"default": @(def), @"title": title, @"set": ^(id v) { RLSettingsChanged(key); } };
	};
	NSDictionary *(^choice)(NSString *, NSString *, id, NSArray *) = ^NSDictionary *(NSString *key, NSString *title, id def, NSArray *options) {
		return @{ @"type": @"choice", @"key": [@"rl." stringByAppendingString:key], @"default": def, @"title": title, @"options": options, @"set": ^(id v) { RLSettingsChanged(key); } };
	};
	BOOL (^trOn)(void) = ^BOOL { return RLBool(@"tr", NO); };

	return @[
		@{ @"items": @[
			   choice(@"lang", RLL(@"Language"), @0, @[ @[ @0, RLL(@"Auto") ], @[ @1, @"English" ], @[ @2, @"한국어" ] ]),
			   sw(@"enabled", RLL(@"Use Perigee Lyrics"), YES),
		   ],
		   @"footer": ^NSString *{ return [RLL(@"Hold the lyrics button or shake the device on the lyrics screen for quick settings.") stringByAppendingString:RLSourceName(RLStore.shared.lines) ? [RLL(@"\nThis song: ") stringByAppendingString:RLSourceName(RLStore.shared.lines)] : @""]; } },
		@{ @"header": RLL(@"Lyrics"), @"items": @[
			   choice(@"style", RLL(@"Lyrics Style"), @2, @[ @[ @0, RLL(@"Line") ], @[ @1, RLL(@"Word") ], @[ @2, RLL(@"Syllable") ], @[ @3, RLL(@"Constellations") ], @[ @4, RLL(@"One Line") ] ]),
			   sw(@"blurInactive", RLL(@"Blur Inactive"), YES),
			   sw(@"dots", RLL(@"Dots During Instrumental Breaks"), YES),
			   sw(@"brackets", RLL(@"Bracketed Ad-libs & Duets"), YES),
			   sw(@"dimSub", RLL(@"Dim Translations & Background Vocals"), YES),
			   sw(@"duetVoice", RLL(@"Split Duets by Voice"), YES),
			   sw(@"rise", RLL(@"Rising Words (Syllable style)"), YES),
			   sw(@"realStars", RLL(@"Real Constellations (Constellations style)"), YES),
			   sw(@"bounce", RLL(@"Staggered Scroll"), YES),
			   @{ @"type": @"slider", @"key": @"rl.glow", @"default": @0.6, @"title": RLL(@"Text Glow"), @"min": @0, @"max": @1, @"step": @0.01, @"icons": @[ @"sun.min", @"sun.max" ], @"format": pct,
			      @"set": ^(id v) { RLSettingsChanged(@"glow"); } },
			   @{ @"type": @"page", @"title": RLL(@"Fonts"), @"value": ^NSString *{ return RLFontName(RLFontMain); }, @"page": ^UIViewController *{ return RLFontPage(); } },
			   @{ @"type": @"number", @"key": @"rl.offsetMs", @"default": @0, @"title": RLL(@"Sync Offset"),
			      @"format": ^NSString *(double v) { return [NSString stringWithFormat:@"%+.0fms", v]; }, @"set": ^(id v) { RLSettingsChanged(@"offsetMs"); } },
		   ],
		   @"footer": RLL(@"Lyrics late? Enter +. Early? Enter −.") },
		@{ @"header": RLL(@"Backdrop"), @"items": @[
			   sw(@"backdrop", RLL(@"Custom Backdrop (Kawarp)"), YES),
			   sw(@"motion", RLL(@"Animate Backdrop"), YES),
			   sw(@"fadeTint", RLL(@"Auto Bottom Fade Color"), YES),
			   sw(@"animCover", RLL(@"Animated Covers"), YES),
			   sw(@"artistArt", RLL(@"Artist Logos & Banners"), YES),
			   sw(@"canvas", RLL(@"Spotify Canvas"), YES),
		   ] },
		@{ @"header": RLL(@"Romanization & Translation"), @"items": @[
			   sw(@"romanize", RLL(@"Romanize Lyrics"), NO),
			   @{ @"type": @"switch", @"key": @"rl.romanBelow", @"default": @NO, @"title": RLL(@"Below Original"), @"indent": @YES, @"visible": ^BOOL { return RLBool(@"romanize", NO); },
			      @"set": ^(id v) { RLSettingsChanged(@"romanize"); } },
			   @{ @"type": @"switch", @"key": @"rl.jaHangul", @"default": @NO, @"title": RLL(@"Japanese in Hangul"), @"indent": @YES, @"visible": ^BOOL { return RLBool(@"romanize", NO); },
			      @"set": ^(id v) { RLSettingsChanged(@"romanize"); } },
			   sw(@"furigana", RLL(@"Furigana"), NO),
			   sw(@"tr", RLL(@"Show Translation"), NO),
			   @{ @"type": @"choice", @"key": @"rl.trLang", @"default": RLTrLang(), @"title": RLL(@"Translation Language"), @"options": trLangs, @"visible": trOn,
			      @"set": ^(id v) { RLSettingsChanged(@"trLang"); } },
			   @{ @"type": @"choice", @"key": @"rl.trPos", @"default": @0, @"title": RLL(@"Translation Position"), @"options": @[ @[ @0, RLL(@"Below Lyrics") ], @[ @1, RLL(@"Above Lyrics") ] ], @"visible": trOn,
			      @"set": ^(id v) { RLSettingsChanged(@"trPos"); } },
			   @{ @"type": @"switch", @"key": @"rl.trPop", @"default": @NO, @"title": RLL(@"Show on Current Line Only"), @"visible": ^BOOL { return trOn() && RLNum(@"trPos", 0) > 0; },
			      @"set": ^(id v) { RLSettingsChanged(@"trPop"); } },
		   ],
		   @"footer": RLL(@"Translations: Musixmatch, NAVER VIBE, NetEase, Perigee AI (English songs to Korean)") },
		@{ @"header": @"Spicy Lyrics", @"items": @[
			   @{ @"type": @"text", @"key": @"rl.spicyKey", @"title": RLL(@"Spicy Lyrics Key"), @"placeholder": @"sl_pk_…", @"secure": @YES,
			      @"set": ^(id v) {
				      [RLDefaults removeObjectForKey:@"rl.spicyRefused"];
				      RLSettingsChanged(@"spicyKey");
			      } },
		   ],
		   @"footer": ^NSString *{
			   NSString *key = [RLDefaults stringForKey:@"rl.spicyKey"] ?: @"", *refused = [RLDefaults stringForKey:@"rl.spicyRefused"];
			   if (refused) return [NSString stringWithFormat:RLL(@"Key rejected (%@). In the dashboard, client access must allow \"No origin header\"."), refused];
			   if ([key hasPrefix:@"sl_sk_"]) return RLL(@"That's a secret key. Paste the publishable key (sl_pk_…).");
			   NSString *own = RLL(@"Your own key: developers.spicylyrics.org → create an application → turn on client access with \"No origin header\" allowed → paste the publishable key.");
			   if (!RLHasDefaultSpicyKey()) return [RLL(@"Optional. Needs a free key of your own. ") stringByAppendingString:own];
			   NSString *state = key.length ? RLL(@"Using the key you entered. Clear it to use the built-in one. ") : RLL(@"Using the built-in key. ");
			   return [state stringByAppendingString:own];
		   } },
		@{ @"header": RLL(@"Opening These Settings"), @"items": @[
			   sw(@"shakeOpen", RLL(@"Shake to Open Settings"), YES),
			   sw(@"holdOpen", RLL(@"Long Press Lyrics Button to Open Settings"), YES),
			   sw(@"replayOnRecord", RLL(@"Restart from 0 when screen recording starts"), NO),
		   ] },
		@{ @"items": @[
			   @{ @"type": @"action", @"title": RLL(@"Reload Lyrics"), @"set": ^{
				   RLClearCache();
				   [RLStore.shared refetch:YES];
			   } },
			   @{ @"type": @"action", @"title": RLL(@"Reload Canvas"), @"set": ^{ RLCanvasReload(); } },
			   @{ @"type": @"action", @"title": RLL(@"Replay from Start (for recording)"), @"set": ^{ RLReplay(); } },
			   @{ @"type": @"action", @"destructive": @YES, @"title": RLL(@"Reset to Defaults"), @"set": ^{
				   UIAlertController *ac = [UIAlertController alertControllerWithTitle:RLL(@"Reset all settings?") message:nil preferredStyle:UIAlertControllerStyleAlert];
				   [ac addAction:[UIAlertAction actionWithTitle:RLL(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
				   [ac addAction:[UIAlertAction actionWithTitle:RLL(@"Reset") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) { RLResetSettings(); }]];
				   [RLTopVC() presentViewController:ac animated:YES completion:nil];
			   } },
		   ] },
	];
}
@end
