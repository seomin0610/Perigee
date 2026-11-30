// The watch app has neither TIDAL's Offliner store nor Perigee Lyrics' canvas/cover cache, so
// RLOffline.m (iOS-only, sqlite3 + TIDAL's offline DB) is not built into TidalWatchLyrics.
// RLLyrics.m still calls RLOfflineDir for the offline fallback, so resolve it to "nothing kept".
#import "../PerigeeLyrics/src/RL.h"

NSString *RLOfflineDir(NSString *title, NSString *artist, double duration) {
	return nil;
}

NSDictionary *RLOfflineTrack(NSString *trackId) {
	return nil;
}

void RLOfflineTasks(NSData *data) {
}
