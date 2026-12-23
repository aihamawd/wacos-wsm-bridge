// wsm_mediaremote.m — Lightweight macOS MediaRemote Now Playing stream & command helper.
// Hosted by Apple's platform binary /usr/bin/ruby (-rfiddle) so macOS 15.4+/26 mediaremoted
// grants full Now Playing metadata (title, artist, album, artwork) and playback commands.
#import <Foundation/Foundation.h>
#import <CommonCrypto/CommonDigest.h>
#import <dlfcn.h>

typedef void (*MRGetInfoFn)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*MRGetPlayFn)(dispatch_queue_t, void (^)(Boolean));
typedef void (*MRRegNotifFn)(dispatch_queue_t);
typedef Boolean (*MRSendCmdFn)(unsigned int, CFDictionaryRef);

static void *g_mr = NULL;
static MRGetInfoFn g_getInfo = NULL;
static MRGetPlayFn g_getPlay = NULL;
static MRRegNotifFn g_regNotif = NULL;
static MRSendCmdFn g_sendCmd = NULL;

static void ensure_mr(void) {
    if (g_mr) return;
    g_mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (!g_mr) return;
    g_getInfo  = (MRGetInfoFn)dlsym(g_mr, "MRMediaRemoteGetNowPlayingInfo");
    g_getPlay  = (MRGetPlayFn)dlsym(g_mr, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    g_regNotif = (MRRegNotifFn)dlsym(g_mr, "MRMediaRemoteRegisterForNowPlayingNotifications");
    g_sendCmd  = (MRSendCmdFn)dlsym(g_mr, "MRMediaRemoteSendCommand");
}

static NSString *sha256_hex(NSData *data) {
    if (!data || data.length == 0) return @"";
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, hash);
    NSMutableString *s = [NSMutableString stringWithCapacity:16];
    for (int i = 0; i < 8; i++) [s appendFormat:@"%02x", hash[i]];
    return s;
}

static NSString *g_lastJson = @"";
static NSString *g_lastArtHash = @"";

static void emit_now_playing(void) {
    ensure_mr();
    if (!g_getInfo || !g_getPlay) return;
    dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
    g_getPlay(q, ^(Boolean isPlaying) {
        g_getInfo(q, ^(CFDictionaryRef d) {
            @autoreleasepool {
                NSDictionary *info = (__bridge NSDictionary *)d;
                NSString *title  = [info[@"kMRMediaRemoteNowPlayingInfoTitle"] isKindOfClass:[NSString class]] ? info[@"kMRMediaRemoteNowPlayingInfoTitle"] : @"";
                NSString *artist = [info[@"kMRMediaRemoteNowPlayingInfoArtist"] isKindOfClass:[NSString class]] ? info[@"kMRMediaRemoteNowPlayingInfoArtist"] : @"";
                NSString *album  = [info[@"kMRMediaRemoteNowPlayingInfoAlbum"] isKindOfClass:[NSString class]] ? info[@"kMRMediaRemoteNowPlayingInfoAlbum"] : @"";
                NSNumber *dur    = [info[@"kMRMediaRemoteNowPlayingInfoDuration"] isKindOfClass:[NSNumber class]] ? info[@"kMRMediaRemoteNowPlayingInfoDuration"] : @0;
                NSNumber *elap   = [info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"] isKindOfClass:[NSNumber class]] ? info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"] : @0;
                NSNumber *rate   = [info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] isKindOfClass:[NSNumber class]] ? info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] : @0;
                NSData   *art    = [info[@"kMRMediaRemoteNowPlayingInfoArtworkData"] isKindOfClass:[NSData class]] ? info[@"kMRMediaRemoteNowPlayingInfoArtworkData"] : nil;

                BOOL active = (title.length > 0 || artist.length > 0);
                BOOL playing = active && (isPlaying || rate.doubleValue > 0.01);
                NSString *artHash = (active && art.length > 0 && art.length <= 2*1024*1024) ? sha256_hex(art) : @"";

                NSMutableDictionary *out = [NSMutableDictionary dictionary];
                out[@"active"]   = @(active);
                out[@"playing"]  = @(playing);
                out[@"title"]    = title;
                out[@"artist"]   = artist;
                out[@"album"]    = album;
                out[@"duration"] = @((int)dur.doubleValue);
                out[@"elapsed"]  = @((int)elap.doubleValue);
                out[@"artHash"]  = artHash;

                NSDictionary *sig = @{@"a":@(active), @"p":@(playing), @"t":title, @"r":artist, @"l":album, @"h":artHash};
                NSData *sigData = [NSJSONSerialization dataWithJSONObject:sig options:0 error:nil];
                NSString *sigStr = [[NSString alloc] initWithData:sigData encoding:NSUTF8StringEncoding];

                @synchronized([NSProcessInfo processInfo]) {
                    if ([sigStr isEqualToString:g_lastJson]) return;
                    g_lastJson = sigStr;
                    if (artHash.length > 0 && ![artHash isEqualToString:g_lastArtHash]) {
                        g_lastArtHash = artHash;
                        out[@"artB64"] = [art base64EncodedStringWithOptions:0];
                    }
                    NSData *jd = [NSJSONSerialization dataWithJSONObject:out options:0 error:nil];
                    if (jd) {
                        fwrite(jd.bytes, 1, jd.length, stdout);
                        fputc(10, stdout);
                        fflush(stdout);
                    }
                }
            }
        });
    });
}

int mr_send_cmd(int cmd) {
    @autoreleasepool {
        ensure_mr();
        if (!g_sendCmd) return 0;
        Boolean ok = g_sendCmd((unsigned int)cmd, NULL);
        usleep(120000);
        return ok ? 1 : 0;
    }
}

void mr_stream_loop(void) {
    @autoreleasepool {
        ensure_mr();
        if (g_regNotif) {
            g_regNotif(dispatch_get_main_queue());
            NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
            for (NSString *n in @[
                @"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification"
            ]) {
                [nc addObserverForName:n object:nil queue:nil usingBlock:^(NSNotification *note) {
                    emit_now_playing();
                }];
            }
        }
        emit_now_playing();
        [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *t) {
            emit_now_playing();
        }];
        [[NSRunLoop mainRunLoop] run];
    }
}
