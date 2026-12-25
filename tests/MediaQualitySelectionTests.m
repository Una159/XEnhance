#import <Foundation/Foundation.h>
#import "Hooks/MediaDownloads/MediaQualitySelection.h"

static void Require(BOOL condition, NSString* description) {
    if (!condition) {
        NSLog(@"FAIL: %@", description);
        exit(1);
    }
}

int main(void) {
    @autoreleasepool {
        NSURL* base = [NSURL URLWithString:@"https://media.example.com/master/index.m3u8"];
        NSString* playlist = @"#EXTM3U\n"
                              @"#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",DEFAULT=YES,URI=\"audio/main.m3u8\"\n"
                              @"#EXT-X-STREAM-INF:BANDWIDTH=900000,RESOLUTION=640x360,CODECS=\"avc1.4d401e,mp4a.40.2\"\n"
                              @"low.m3u8\n"
                              @"#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x1080,AUDIO=\"a\"\n"
                              @"high.m3u8\n"
                              @"#EXT-X-STREAM-INF:BANDWIDTH=6000000,RESOLUTION=1920x1080,AUDIO=\"a\"\n"
                              @"higher-bitrate.m3u8\n"
                              @"#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=9000000,RESOLUTION=3840x2160,URI=\"iframe.m3u8\"\n";
        NSArray* hls = NFBHLSCandidates(playlist, base);
        Require(hls.count == 3, @"ignore iframe-only rendition");
        NFBMediaCandidate* best = NFBBestMediaCandidate(hls);
        Require(best.pixels == 1920LL * 1080LL, @"highest native dimensions");
        Require(best.bandwidth == 6000000, @"highest bitrate when dimensions tie");
        Require([best.url.absoluteString isEqualToString:@"https://media.example.com/master/higher-bitrate.m3u8"], @"resolve relative video URI");
        Require([best.audioURL.absoluteString isEqualToString:@"https://media.example.com/master/audio/main.m3u8"], @"resolve external audio group");
        NSString* args = NFBMediaCopyArguments(best);
        Require([args containsString:@"-map 1:a:0"] && [args containsString:@"-c copy"] && ![args containsString:@"scale"], @"preserve original video and audio");

        NFBMediaCandidate* mp4 = NFBMP4Candidate([NSURL URLWithString:@"https://media.example.com/vid/720x1280/source.mp4"]);
        Require(mp4.pixels == 720LL * 1280LL, @"portrait MP4 dimensions");
        Require(NFBBestMediaCandidate([hls arrayByAddingObject:mp4]) == best, @"better HLS beats lower MP4");
        NFBMediaCandidate* equalMP4 = NFBMP4Candidate([NSURL URLWithString:@"https://media.example.com/vid/1920x1080/source.mp4"]);
        Require(NFBBestMediaCandidate([hls arrayByAddingObject:equalMP4]) == equalMP4, @"prefer direct MP4 when quality ties and its bitrate is unknown");
        Require(NFBMP4Candidate([NSURL URLWithString:@"file:///tmp/video.mp4"]) == nil, @"reject non-HTTP URL");
        Require(NFBBestMediaCandidate(@[]) == nil, @"no candidates");
        Require(NFBHLSCandidates(@"#EXTM3U\n#EXTINF:4,\nsegment.ts\n", base).count == 0, @"media playlist has no declared variant");
        NSLog(@"Media quality selection tests passed.");
    }
    return 0;
}
