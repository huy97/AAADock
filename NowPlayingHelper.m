// Từ macOS 15.4, MediaRemote chỉ trả lời tiến trình của Apple nên thư viện này được nạp vào /usr/bin/perl.
// stdout: mỗi dòng một JSON khi có thay đổi. stdin: toggle | next | previous | seek <giây>.
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <unistd.h>

typedef void (*GetInfo)(dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*GetClient)(dispatch_queue_t, void (^)(id));
typedef Boolean (*SendCommand)(int, NSDictionary *);
typedef void (*SetElapsed)(double);

static NSData *lastLine, *lastArtwork;

static void emit(NSDictionary *info, NSString *bundle) {
    NSString *(^key)(NSString *) = ^(NSString *name) {
        return [@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:name];
    };
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    out[@"title"] = info[key(@"Title")] ?: @"";
    out[@"artist"] = info[key(@"Artist")] ?: @"";
    out[@"duration"] = info[key(@"Duration")] ?: @0;
    out[@"elapsed"] = info[key(@"ElapsedTime")] ?: @0;
    out[@"rate"] = info[key(@"PlaybackRate")] ?: @0;
    out[@"timestamp"] = @([info[key(@"Timestamp")] timeIntervalSince1970]);
    out[@"bundle"] = bundle ?: @"";

    NSData *artwork = info[key(@"ArtworkData")] ?: [NSData data];
    BOOL newArtwork = ![artwork isEqual:lastArtwork];
    NSData *line = [NSJSONSerialization dataWithJSONObject:out options:NSJSONWritingSortedKeys error:nil];
    if (!line || (!newArtwork && [line isEqual:lastLine])) return;
    lastLine = line;
    if (newArtwork) {
        lastArtwork = artwork;
        out[@"artwork"] = [artwork base64EncodedStringWithOptions:0];
        line = [NSJSONSerialization dataWithJSONObject:out options:0 error:nil];
    }
    fwrite(line.bytes, 1, line.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

__attribute__((visibility("default"))) void mydock_stream(void) {
    void *lib = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    GetInfo getInfo = lib ? (GetInfo)dlsym(lib, "MRMediaRemoteGetNowPlayingInfo") : NULL;
    if (!getInfo) exit(1);
    GetClient getClient = (GetClient)dlsym(lib, "MRMediaRemoteGetNowPlayingClient");
    SendCommand send = (SendCommand)dlsym(lib, "MRMediaRemoteSendCommand");
    SetElapsed setElapsed = (SetElapsed)dlsym(lib, "MRMediaRemoteSetElapsedTime");

    dispatch_queue_t queue = dispatch_queue_create("mydock.nowplaying", DISPATCH_QUEUE_SERIAL);
    void (^poll)(void) = ^{
        if (getppid() == 1) exit(0);
        getInfo(queue, ^(NSDictionary *info) {
            if (!getClient) { emit(info, nil); return; }
            getClient(queue, ^(id client) {
                NSString *bundle = nil;
                for (NSString *name in @[@"parentApplicationBundleIdentifier", @"bundleIdentifier"]) {
                    if (!bundle.length && [client respondsToSelector:NSSelectorFromString(name)])
                        bundle = [client valueForKey:name];
                }
                emit(info, bundle);
            });
        });
    };
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, NSEC_PER_SEC, NSEC_PER_SEC / 10);
    dispatch_source_set_event_handler(timer, poll);
    dispatch_resume(timer);

    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        char text[128];
        while (fgets(text, sizeof text, stdin)) {
            NSString *command = [@(text) stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
            if (send && [command isEqual:@"toggle"]) send(2, nil);
            else if (send && [command isEqual:@"next"]) send(4, nil);
            else if (send && [command isEqual:@"previous"]) send(5, nil);
            else if (setElapsed && [command hasPrefix:@"seek "]) setElapsed([command substringFromIndex:5].doubleValue);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5), queue, poll);
        }
        exit(0);
    });
    dispatch_main();
}
