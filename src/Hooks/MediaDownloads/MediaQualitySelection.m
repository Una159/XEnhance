#import "MediaQualitySelection.h"

@implementation NFBMediaCandidate
@end

static long long NFBPixels(NSString* resolution) {
    NSArray<NSString*>* dimensions = [resolution.lowercaseString componentsSeparatedByString:@"x"];
    if (dimensions.count != 2)
        return 0;
    long long width = dimensions[0].longLongValue;
    long long height = dimensions[1].longLongValue;
    if (width <= 0 || width > 32768 || height <= 0 || height > 32768)
        return 0;
    return width * height;
}

static NSURL* NFBHTTPURL(NSString* value, NSURL* baseURL) {
    if (!value.length)
        return nil;
    NSURL* url = [[NSURL URLWithString:value relativeToURL:baseURL] absoluteURL];
    NSString* scheme = url.scheme.lowercaseString;
    return ([scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"]) && url.host.length ? url : nil;
}

NFBMediaCandidate* NFBMP4Candidate(NSURL* url) {
    if (!NFBHTTPURL(url.absoluteString, nil))
        return nil;
    NFBMediaCandidate* candidate = [NFBMediaCandidate new];
    candidate.url = url;
    candidate.directMP4 = YES;
    static NSRegularExpression* sizePattern;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sizePattern = [NSRegularExpression regularExpressionWithPattern:@"(?:^|/)([0-9]{1,5}x[0-9]{1,5})(?:/|$)" options:NSRegularExpressionCaseInsensitive error:nil];
    });
    NSString* path = url.path ?: @"";
    NSTextCheckingResult* match = [sizePattern firstMatchInString:path options:0 range:NSMakeRange(0, path.length)];
    if (match)
        candidate.pixels = NFBPixels([path substringWithRange:[match rangeAtIndex:1]]);
    return candidate;
}

static NSDictionary<NSString*, NSString*>* NFBAttributes(NSString* line) {
    static NSRegularExpression* pattern;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        pattern = [NSRegularExpression regularExpressionWithPattern:@"(?:^|,)([A-Z0-9-]+)=(?:\"([^\"]*)\"|([^,]*))" options:0 error:nil];
    });
    NSMutableDictionary* result = [NSMutableDictionary new];
    for (NSTextCheckingResult* match in [pattern matchesInString:line options:0 range:NSMakeRange(0, line.length)]) {
        NSRange quoted = [match rangeAtIndex:2];
        NSRange value = quoted.location != NSNotFound ? quoted : [match rangeAtIndex:3];
        if (value.location != NSNotFound)
            result[[line substringWithRange:[match rangeAtIndex:1]]] = [line substringWithRange:value];
    }
    return result;
}

NSArray<NFBMediaCandidate*>* NFBHLSCandidates(NSString* playlist, NSURL* baseURL) {
    if (![playlist hasPrefix:@"#EXTM3U"] || !baseURL)
        return @[];
    NSArray* lines = [playlist componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    NSMutableDictionary<NSString*, NSDictionary*>* audioGroups = [NSMutableDictionary new];
    for (NSString* raw in lines) {
        NSString* line = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (![line hasPrefix:@"#EXT-X-MEDIA:"])
            continue;
        NSDictionary* attrs = NFBAttributes([line substringFromIndex:@"#EXT-X-MEDIA:".length]);
        NSString* group = attrs[@"GROUP-ID"];
        if (![attrs[@"TYPE"] isEqualToString:@"AUDIO"] || !group.length)
            continue;
        if (!audioGroups[group] || [attrs[@"DEFAULT"] isEqualToString:@"YES"])
            audioGroups[group] = attrs;
    }

    NSMutableArray<NFBMediaCandidate*>* candidates = [NSMutableArray new];
    NSDictionary* attrs = nil;
    for (NSString* raw in lines) {
        NSString* line = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if ([line hasPrefix:@"#EXT-X-STREAM-INF:"]) {
            attrs = NFBAttributes([line substringFromIndex:@"#EXT-X-STREAM-INF:".length]);
            continue;
        }
        if (!line.length || [line hasPrefix:@"#"] || !attrs)
            continue;
        NSURL* url = NFBHTTPURL(line, baseURL);
        long long pixels = NFBPixels(attrs[@"RESOLUTION"]);
        if (url && pixels > 0) {
            NFBMediaCandidate* candidate = [NFBMediaCandidate new];
            candidate.url = url;
            candidate.pixels = pixels;
            candidate.bandwidth = [attrs[@"BANDWIDTH"] longLongValue];
            NSString* group = attrs[@"AUDIO"];
            if (group.length) {
                NSDictionary* audio = audioGroups[group];
                candidate.audioURL = NFBHTTPURL(audio[@"URI"], baseURL);
                // An unresolved external audio reference must not silently
                // become a video-only child; keep the master for FFmpeg.
                if (!audio || ([(NSString*)audio[@"URI"] length] && !candidate.audioURL))
                    candidate.url = baseURL;
            }
            [candidates addObject:candidate];
        }
        attrs = nil;
    }
    return candidates;
}

NFBMediaCandidate* NFBBestMediaCandidate(NSArray<NFBMediaCandidate*>* candidates) {
    NFBMediaCandidate* best = nil;
    for (NFBMediaCandidate* candidate in candidates) {
        if (!candidate.url)
            continue;
        if (!best || candidate.pixels > best.pixels ||
            (candidate.pixels == best.pixels && candidate.bandwidth > 0 && best.bandwidth > 0 && candidate.bandwidth > best.bandwidth) ||
            (candidate.pixels == best.pixels && (candidate.bandwidth == 0 || best.bandwidth == 0 || candidate.bandwidth == best.bandwidth) && candidate.directMP4 && !best.directMP4)) {
            best = candidate;
        }
    }
    return best;
}

static NSString* NFBQuotedURL(NSURL* url) {
    NSString* value = [url.absoluteString stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
    value = [value stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
    return [NSString stringWithFormat:@"\"%@\"", value];
}

NSString* NFBMediaCopyArguments(NFBMediaCandidate* candidate) {
    if (!candidate.url)
        return nil;
    if (candidate.audioURL)
        return [NSString stringWithFormat:@"-i %@ -i %@ -map 0:v:0 -map 1:a:0 -c copy -movflags +faststart", NFBQuotedURL(candidate.url), NFBQuotedURL(candidate.audioURL)];
    // FFmpeg selects the largest video stream by default if the URL is a
    // master playlist or a media playlist without resolution metadata.
    return [NSString stringWithFormat:@"-i %@ -c copy -movflags +faststart", NFBQuotedURL(candidate.url)];
}
