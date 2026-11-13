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

static NSArray *RLPresets(NSArray<NSNumber *> *values, NSString *(^name)(double)) {
	NSMutableArray *out = [NSMutableArray array];
	for (NSNumber *v in values) [out addObject:@[ v, name(v.doubleValue) ]];
	return out;
}

@interface RLSettings : NSObject
@end

@implementation RLSettings
+ (NSArray *)ttSections {
	NSString *(^pct)(double) = ^NSString *(double v) { return [NSString stringWithFormat:@"%.0f%%", v * 100]; };
	NSMutableArray<NSNumber *> *offsets = [NSMutableArray array];
	for (int ms = -1000; ms <= 1000; ms += 50) [offsets addObject:@(ms)];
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
		   @"footer": ^NSString *{ return [RLL(@"Based on Radiant Lyrics (radiant-lyrics.org) by meowarex. Hold the lyrics button or shake the device on the lyrics screen for quick settings.", @"meowarex의 Radiant Lyrics (radiant-lyrics.org) 기반이에요. 가사 화면에서 가사 버튼을 꾹 누르거나 기기를 흔들면 빠른 설정이 열려요.") stringByAppendingString:RLSourceName(RLStore.shared.lines) ? [RLL(@"\nThis song: ", @"\n이 곡: ") stringByAppendingString:RLSourceName(RLStore.shared.lines)] : @""]; } },
		@{ @"header": RLL(@"Lyrics", @"가사"), @"items": @[
			   choice(@"style", @"Lyrics Style", @"가사 스타일", @2, @[ @[ @0, RLL(@"Line", @"줄") ], @[ @1, RLL(@"Word", @"단어") ], @[ @2, RLL(@"Syllable", @"음절") ] ]),
			   sw(@"blurInactive", @"Blur Inactive", @"비활성 줄 흐리게", YES),
			   sw(@"dots", @"Dots During Instrumental Breaks", @"간주 중 점 표시", YES),
			   sw(@"bounce", @"Staggered Scroll", @"줄이 하나씩 따라오는 스크롤", YES),
			   choice(@"glow", @"Text Glow", @"글로우", @0.6, RLPresets(@[ @0, @0.2, @0.4, @0.6, @0.8, @1 ], pct)),
			   choice(@"fontScale", @"Font Size (vs. original)", @"글자 크기 (원본 대비)", @1.14, @[ @[ @0.8, @"80%" ], @[ @0.9, @"90%" ], @[ @1, @"100%" ], @[ @1.14, @"114%" ], @[ @1.25, @"125%" ], @[ @1.4, @"140%" ] ]),
			   choice(@"offsetMs", @"Sync Offset", @"싱크 보정", @0, RLPresets(offsets, ^NSString *(double v) { return [NSString stringWithFormat:@"%+.0fms", v]; })),
		   ],
		   @"footer": RLL(@"Lyrics late? Pick +. Early? Pick −.", @"가사가 늦으면 +, 빠르면 −.") },
		@{ @"header": RLL(@"Backdrop", @"배경"), @"items": @[
			   sw(@"backdrop", @"Custom Backdrop (Kawarp)", @"배경 효과 (Kawarp)", YES),
			   sw(@"motion", @"Animate Backdrop", @"배경 움직임", YES),
			   sw(@"fadeTint", @"Auto Bottom Fade Color", @"하단 그라데이션 색 자동 선택", YES),
			   sw(@"animCover", @"Animated Covers (Apple Music)", @"움직이는 앨범 커버 (Apple Music)", YES),
		   ] },
		@{ @"header": RLL(@"Romanization & Translation", @"로마자 표기와 번역"), @"items": @[
			   sw(@"romanize", @"Romanize Lyrics", @"로마자 표기", NO),
			   sw(@"tr", @"Show Translation", @"번역 표시", NO),
			   @{ @"type": @"choice", @"key": @"rl.trLang", @"default": RLTrLang(), @"title": RLL(@"Translation Language", @"번역 언어"), @"options": trLangs, @"visible": trOn,
			      @"set": ^(id v) { RLSettingsChanged(@"trLang"); } },
		   ],
		   @"footer": RLL(@"Translations: Musixmatch, NAVER VIBE, NetEase", @"번역: Musixmatch, NAVER VIBE, NetEase") },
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
			   return RLL(@"Optional. Needs a free key of your own: developers.spicylyrics.org → create an application → turn on client access with \"No origin header\" allowed → paste the publishable key.", @"선택 사항. 본인 무료 키가 필요해요: developers.spicylyrics.org에서 앱 만들기 → client access 켜고 \"No origin header\" 허용 → publishable 키 붙여넣기.");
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
