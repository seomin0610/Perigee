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
	NSLocale *names = [NSLocale localeWithLocaleIdentifier:RLL(@"en", @"ko")];
	NSMutableArray *trLangs = [NSMutableArray array];
	for (NSString *code in kRLTrLangs) [trLangs addObject:@[ code, [names localizedStringForLanguageCode:code] ?: code ]];

	NSDictionary *(^sw)(NSString *, NSString *, NSString *, BOOL) = ^NSDictionary *(NSString *key, NSString *en, NSString *ko, BOOL def) {
		return @{ @"type": @"switch", @"key": [@"rl." stringByAppendingString:key], @"default": @(def), @"title": RLL(en, ko), @"set": ^(id v) { RLSettingsChanged(key); } };
	};
	NSDictionary *(^choice)(NSString *, NSString *, NSString *, id, NSArray *) = ^NSDictionary *(NSString *key, NSString *en, NSString *ko, id def, NSArray *options) {
		return @{ @"type": @"choice", @"key": [@"rl." stringByAppendingString:key], @"default": def, @"title": RLL(en, ko), @"options": options, @"set": ^(id v) { RLSettingsChanged(key); } };
	};
	BOOL (^trOn)(void) = ^BOOL { return RLBool(@"tr", NO); };

	return @[
		@{ @"items": @[
			   choice(@"lang", @"Language", @"언어", @0, @[ @[ @0, RLL(@"Auto", @"자동") ], @[ @1, @"English" ], @[ @2, @"한국어" ] ]),
			   sw(@"enabled", @"Use Perigee Lyrics", @"Perigee 가사 사용", YES),
		   ],
		   @"footer": ^NSString *{ return [RLL(@"Hold the lyrics button or shake the device on the lyrics screen for quick settings.", @"가사 화면에서 가사 버튼을 꾹 누르거나 기기를 흔들면 빠른 설정이 열려요.") stringByAppendingString:RLSourceName(RLStore.shared.lines) ? [RLL(@"\nThis song: ", @"\n이 곡: ") stringByAppendingString:RLSourceName(RLStore.shared.lines)] : @""]; } },
		@{ @"header": RLL(@"Lyrics", @"가사"), @"items": @[
			   choice(@"style", @"Lyrics Style", @"가사 스타일", @2, @[ @[ @0, RLL(@"Line", @"줄") ], @[ @1, RLL(@"Word", @"단어") ], @[ @2, RLL(@"Syllable", @"음절") ], @[ @3, RLL(@"Constellations", @"별자리") ], @[ @4, RLL(@"One Line", @"한 줄 필기") ] ]),
			   sw(@"blurInactive", @"Blur Inactive", @"비활성 줄 흐리게", YES),
			   sw(@"dots", @"Dots During Instrumental Breaks", @"간주 중 점 표시", YES),
			   sw(@"brackets", @"Bracketed Ad-libs & Duets", @"괄호 속 애드리브와 듀엣 분리", YES),
			   sw(@"dimSub", @"Dim Translations & Background Vocals", @"번역과 배경 보컬 어둡게", YES),
			   sw(@"duetVoice", @"Split Duets by Voice", @"목소리로 듀엣 나누기", YES),
			   sw(@"rise", @"Rising Words (Syllable style)", @"단어 떠오름 효과 (음절 스타일)", YES),
			   sw(@"realStars", @"Real Constellations (Constellations style)", @"실제 별자리 (별자리 스타일)", YES),
			   sw(@"bounce", @"Staggered Scroll", @"줄이 하나씩 따라오는 스크롤", YES),
			   @{ @"type": @"slider", @"key": @"rl.glow", @"default": @0.6, @"title": RLL(@"Text Glow", @"글로우"), @"min": @0, @"max": @1, @"step": @0.01, @"icons": @[ @"sun.min", @"sun.max" ], @"format": pct,
			      @"set": ^(id v) { RLSettingsChanged(@"glow"); } },
			   @{ @"type": @"page", @"title": RLL(@"Fonts", @"폰트"), @"value": ^NSString *{ return RLFontName(RLFontMain); }, @"page": ^UIViewController *{ return RLFontPage(); } },
			   @{ @"type": @"number", @"key": @"rl.offsetMs", @"default": @0, @"title": RLL(@"Sync Offset", @"싱크 보정"),
			      @"format": ^NSString *(double v) { return [NSString stringWithFormat:@"%+.0fms", v]; }, @"set": ^(id v) { RLSettingsChanged(@"offsetMs"); } },
		   ],
		   @"footer": RLL(@"Lyrics late? Enter +. Early? Enter −.", @"가사가 늦으면 +, 빠르면 −.") },
		@{ @"header": RLL(@"Backdrop", @"배경"), @"items": @[
			   sw(@"backdrop", @"Custom Backdrop (Kawarp)", @"배경 효과 (Kawarp)", YES),
			   sw(@"motion", @"Animate Backdrop", @"배경 움직임", YES),
			   sw(@"fadeTint", @"Auto Bottom Fade Color", @"하단 그라데이션 색 자동 선택", YES),
			   sw(@"animCover", @"Animated Covers", @"움직이는 앨범 커버", YES),
			   sw(@"artistArt", @"Artist Logos & Banners", @"아티스트 로고와 배너", YES),
			   sw(@"canvas", @"Spotify Canvas", @"Spotify Canvas", YES),
		   ] },
		@{ @"header": RLL(@"Romanization & Translation", @"로마자 표기와 번역"), @"items": @[
			   sw(@"romanize", @"Romanize Lyrics", @"로마자 표기", NO),
			   sw(@"tr", @"Show Translation", @"번역 표시", NO),
			   @{ @"type": @"choice", @"key": @"rl.trLang", @"default": RLTrLang(), @"title": RLL(@"Translation Language", @"번역 언어"), @"options": trLangs, @"visible": trOn,
			      @"set": ^(id v) { RLSettingsChanged(@"trLang"); } },
			   @{ @"type": @"choice", @"key": @"rl.trPos", @"default": @0, @"title": RLL(@"Translation Position", @"번역 위치"), @"options": @[ @[ @0, RLL(@"Below Lyrics", @"가사 아래") ], @[ @1, RLL(@"Above Lyrics", @"가사 위") ] ], @"visible": trOn,
			      @"set": ^(id v) { RLSettingsChanged(@"trPos"); } },
		   ],
		   @"footer": RLL(@"Translations: Musixmatch, NAVER VIBE, NetEase, Perigee AI (English songs to Korean)", @"번역: Musixmatch, NAVER VIBE, NetEase, Perigee AI (영어 노래의 한국어 번역)") },
		@{ @"header": @"Spicy Lyrics", @"items": @[
			   @{ @"type": @"text", @"key": @"rl.spicyKey", @"title": RLL(@"Spicy Lyrics Key", @"Spicy Lyrics 키"), @"placeholder": @"sl_pk_…", @"secure": @YES,
			      @"set": ^(id v) {
				      [RLDefaults removeObjectForKey:@"rl.spicyRefused"];
				      RLSettingsChanged(@"spicyKey");
			      } },
		   ],
		   @"footer": ^NSString *{
			   NSString *key = [RLDefaults stringForKey:@"rl.spicyKey"] ?: @"", *refused = [RLDefaults stringForKey:@"rl.spicyRefused"];
			   if (refused) return [NSString stringWithFormat:RLL(@"Key rejected (%@). In the dashboard, client access must allow \"No origin header\".", @"키가 거절됐어요 (%@). 대시보드의 client access에서 \"No origin header\"를 허용해야 해요."), refused];
			   if ([key hasPrefix:@"sl_sk_"]) return RLL(@"That's a secret key. Paste the publishable key (sl_pk_…).", @"secret 키예요. publishable 키(sl_pk_…)를 넣어주세요.");
			   NSString *own = RLL(@"Your own key: developers.spicylyrics.org → create an application → turn on client access with \"No origin header\" allowed → paste the publishable key.", @"본인 키: developers.spicylyrics.org에서 앱 만들기 → client access 켜고 \"No origin header\" 허용 → publishable 키 붙여넣기.");
			   if (!RLHasDefaultSpicyKey()) return [RLL(@"Optional. Needs a free key of your own. ", @"선택 사항. 본인 무료 키가 필요해요. ") stringByAppendingString:own];
			   NSString *state = key.length ? RLL(@"Using the key you entered. Clear it to use the built-in one. ", @"직접 입력한 키를 쓰는 중이에요. 지우면 기본 키를 써요. ") : RLL(@"Using the built-in key. ", @"기본 키를 쓰는 중이에요. ");
			   return [state stringByAppendingString:own];
		   } },
		@{ @"header": RLL(@"Opening These Settings", @"설정 여는 방법"), @"items": @[
			   sw(@"shakeOpen", @"Shake to Open Settings", @"흔들어서 설정 열기", YES),
			   sw(@"holdOpen", @"Long Press Lyrics Button to Open Settings", @"가사 버튼 꾹 눌러서 설정 열기", YES),
			   sw(@"replayOnRecord", @"Restart from 0 when screen recording starts", @"화면 녹화 시작하면 처음부터 다시 재생", NO),
		   ] },
		@{ @"items": @[
			   @{ @"type": @"action", @"title": RLL(@"Reload Lyrics", @"가사 다시 불러오기"), @"set": ^{
				   RLClearCache();
				   [RLStore.shared refetch:YES];
			   } },
			   @{ @"type": @"action", @"title": RLL(@"Reload Canvas", @"Canvas 다시 받기"), @"set": ^{ RLCanvasReload(); } },
			   @{ @"type": @"action", @"title": RLL(@"Replay from Start (for recording)", @"처음부터 다시 재생 (녹화용)"), @"set": ^{ RLReplay(); } },
			   @{ @"type": @"action", @"destructive": @YES, @"title": RLL(@"Reset to Defaults", @"기본값으로 초기화"), @"set": ^{
				   UIAlertController *ac = [UIAlertController alertControllerWithTitle:RLL(@"Reset all settings?", @"설정을 모두 초기화할까요?") message:nil preferredStyle:UIAlertControllerStyleAlert];
				   [ac addAction:[UIAlertAction actionWithTitle:RLL(@"Cancel", @"취소") style:UIAlertActionStyleCancel handler:nil]];
				   [ac addAction:[UIAlertAction actionWithTitle:RLL(@"Reset", @"초기화") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) { RLResetSettings(); }]];
				   [RLTopVC() presentViewController:ac animated:YES completion:nil];
			   } },
		   ] },
	];
}
@end
