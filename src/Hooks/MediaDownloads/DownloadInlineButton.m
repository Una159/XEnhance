//
//  DownloadInlineButton.m
//  NeoFreeBird
//
//  Original author: BandarHelal at 09/04/2022
//  Modified by: actuallyaridan at 27/04/2025
//

#import "DownloadInlineButton.h"
#import <AVFoundation/AVFoundation.h>
#import <Photos/Photos.h>
#import <objc/runtime.h>
#import "Core/BHTBundle.h"
#import "Core/BHTSettings.h"
#import "MediaQualitySelection.h"

#pragma mark - Helpers
static UIWindow* KeyWindow(void) {
    for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState != UISceneActivationStateForegroundActive ||
            ![scene isKindOfClass:UIWindowScene.class])
            continue;
        for (UIWindow* window in ((UIWindowScene*)scene).windows) {
            if (window.isKeyWindow)
                return window;
        }
    }
    return UIApplication.sharedApplication.windows.firstObject;
}

static UIViewController* TopMostController(void) {
    UIViewController* top = KeyWindow().rootViewController;
    while (top.presentedViewController)
        top = top.presentedViewController;
    return top;
}

static NSArray<NSString*>* HLSPlaylistResolutions(NSString* playlist) {
    static NSRegularExpression* resolutionAttribute;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        resolutionAttribute = [NSRegularExpression
            regularExpressionWithPattern:@"^#EXT-X-STREAM-INF:(?:[A-Z0-9-]+=(?:\"[^\"]*\"|[^\",]+),)*"
                                         @"RESOLUTION=([1-9][0-9]*x[1-9][0-9]*)(?:,|$)"
                                 options:0
                                   error:NULL];
    });

    NSMutableArray<NSString*>* resolutions = [NSMutableArray new];
    NSArray<NSString*>* lines =
        [playlist componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    for (NSString* line in lines) {
        if (![line hasPrefix:@"#EXT-X-STREAM-INF:"])
            continue;

        NSTextCheckingResult* match = [resolutionAttribute firstMatchInString:line
                                                                      options:0
                                                                        range:NSMakeRange(0, line.length)];
        if (!match)
            return nil;

        [resolutions addObject:[line substringWithRange:[match rangeAtIndex:1]]];
    }
    return resolutions.count ? resolutions : nil;
}

static void LookupHLSResolutions(NSURL* url, BOOL hasMP4,
                                 void (^completion)(NSArray<NSString*>*, double)) {
    static NSURLSession* session;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURLSessionConfiguration* configuration =
            NSURLSessionConfiguration.ephemeralSessionConfiguration;
        configuration.timeoutIntervalForRequest = 5;
        configuration.timeoutIntervalForResource = 5;
        session = [NSURLSession sessionWithConfiguration:configuration];
    });

    void (^didLoadPlaylist)(NSData*, NSURLResponse*, NSError*) = ^(
        NSData* data, NSURLResponse* response, NSError* error) {
        NSString* playlist = nil;
        if (!error && [response isKindOfClass:NSHTTPURLResponse.class] &&
            ((NSHTTPURLResponse*)response).statusCode / 100 == 2 && data.length > 0) {
            playlist = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        }

        BOOL receivedPlaylist = [playlist hasPrefix:@"#EXTM3U"];
        NSArray<NSString*>* resolutions =
            receivedPlaylist ? HLSPlaylistResolutions(playlist) : nil;
        if (resolutions || (!receivedPlaylist && hasMP4)) {
            completion(resolutions ?: @[], 0);
            return;
        }

        // Media playlists and masters without RESOLUTION still need a probe.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            MediaInformation* info = [BHTManager getM3U8Information:url];
            NSMutableArray<NSString*>* probedResolutions = [NSMutableArray new];
            for (StreamInformation* stream in [info getStreams]) {
                NSNumber* width = [stream getWidth];
                NSNumber* height = [stream getHeight];
                if (width != nil && height != nil)
                    [probedResolutions addObject:
                                           [NSString stringWithFormat:@"%@x%@", width, height]];
            }
            completion(probedResolutions, [info getDuration].doubleValue * 1000.0);
        });
    };
    [[session dataTaskWithURL:url completionHandler:didLoadPlaylist] resume];
}

// Gather MP4 and HLS candidates before choosing; UI stays responsive.
static void NFBResolveSources(TFSTwitterEntityMedia* media, void (^completion)(NFBMediaCandidate*, NSArray<NFBMediaCandidate*>*)) {
    NSMutableArray<NFBMediaCandidate*>* candidates = [NSMutableArray new];
    NSMutableArray<NSURL*>* masters = [NSMutableArray new];
    for (TFSTwitterEntityMediaVideoVariant* variant in media.videoInfo.variants) {
        NSURL* url = variant.url.length ? [NSURL URLWithString:variant.url] : nil;
        if (!url)
            continue;
        if ([variant.contentType isEqualToString:@"video/mp4"]) {
            NFBMediaCandidate* candidate = NFBMP4Candidate(url);
            if (candidate)
                [candidates addObject:candidate];
        } else if ([variant.contentType.lowercaseString isEqualToString:@"application/x-mpegurl"] ||
                   [variant.contentType.lowercaseString isEqualToString:@"application/vnd.apple.mpegurl"]) {
            // Reuse the candidate URL validation; a master fallback is not an MP4.
            NFBMediaCandidate* validated = NFBMP4Candidate(url);
            if (validated && ![masters containsObject:url])
                [masters addObject:url];
        }
    }

    if (!masters.count) {
        completion(NFBBestMediaCandidate(candidates), candidates);
        return;
    }

    static NSURLSession* session;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURLSessionConfiguration* config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.timeoutIntervalForRequest = 5;
        config.timeoutIntervalForResource = 8;
        session = [NSURLSession sessionWithConfiguration:config];
    });
    dispatch_group_t requests = dispatch_group_create();
    for (NSURL* master in masters) {
        dispatch_group_enter(requests);
        [[session dataTaskWithURL:master
                completionHandler:^(NSData* data, NSURLResponse* response, NSError* error) {
                    NSString* playlist = nil;
                    if (!error && [response isKindOfClass:NSHTTPURLResponse.class] &&
                        ((NSHTTPURLResponse*)response).statusCode / 100 == 2 && data.length > 0) {
                        playlist = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                    }
                    NSArray* variants = NFBHLSCandidates(playlist, response.URL ?: master);
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [candidates addObjectsFromArray:variants];
                        dispatch_group_leave(requests);
                    });
                }] resume];
    }
    dispatch_group_notify(requests, dispatch_get_main_queue(), ^{
        NFBMediaCandidate* best = NFBBestMediaCandidate(candidates);
        if (!best && masters.count) {
            // A media playlist may not declare its resolution. Let FFmpeg
            // choose the native video stream if no known candidate exists.
            best = [NFBMediaCandidate new];
            best.url = masters.firstObject;
        }
        completion(best, candidates);
    });
}

// Compare audio track rates independently of the video pixel count.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
static void NFBResolveAudio(TFSTwitterEntityMedia* media, void (^done)(NSURL*)) {
    NFBResolveSources(media, ^(NFBMediaCandidate* best, NSArray<NFBMediaCandidate*>* sources) {
        NSMutableOrderedSet<NSURL*>* urls = [NSMutableOrderedSet new];
        for (NFBMediaCandidate* source in sources) {
            NSURL* url = source.audioURL ?: source.url;
            if (url) [urls addObject:url];
        }
        NSURL* fallback = best.audioURL ?: best.url;
        if (fallback) [urls addObject:fallback];
        dispatch_group_t group = dispatch_group_create();
        __block float maxRate = -1;
        __block NSURL* selected = nil;
        __block BOOL finished = NO;
        NSMutableArray<AVURLAsset*>* probes = [NSMutableArray new];
        for (NSURL* url in urls) {
            AVURLAsset* asset = [AVURLAsset URLAssetWithURL:url options:nil];
            [probes addObject:asset];
            dispatch_group_enter(group);
            [asset loadValuesAsynchronouslyForKeys:@[@"tracks"]
                                 completionHandler:^{
                                     AVAssetTrack* track = nil;
                                     if ([asset statusOfValueForKey:@"tracks" error:NULL] == AVKeyValueStatusLoaded)
                                         track = [asset tracksWithMediaType:AVMediaTypeAudio].firstObject;
                                     float rate = track ? track.estimatedDataRate : -1;
                                     dispatch_async(dispatch_get_main_queue(), ^{
                                         if (!finished && rate > maxRate) {
                                             selected = url;
                                             maxRate = rate;
                                         }
                                         dispatch_group_leave(group);
                                     });
                                 }];
        }
        void (^finish)(void) = ^{
            if (finished) return;
            finished = YES;
            for (AVURLAsset* asset in probes)
                [asset cancelLoading];
            [probes removeAllObjects];
            done(selected ?: fallback);
        };
        dispatch_group_notify(group, dispatch_get_main_queue(), finish);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), finish);
    });
}
#pragma clang diagnostic pop

#pragma mark - DownloadInlineButton
@interface DownloadInlineButton ()
@property (nonatomic, strong) NSUUID* optionsRequestID;
- (void)presentOptions:(NSArray*)mediaEntities inlineMenu:(BOOL)inlineMenu;
@end

@implementation DownloadInlineButton

#pragma mark - Download handler
- (void)presentDownloadOptionsForMediaEntities:(NSArray*)mediaEntities {
    [self presentOptions:mediaEntities inlineMenu:NO];
}

- (void)presentInlineOptions:(NSArray*)mediaEntities {
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    [self presentOptions:mediaEntities inlineMenu:YES];
}

- (void)presentOptions:(NSArray*)mediaEntities inlineMenu:(BOOL)inlineMenu {
    @try {
        self.optionsRequestID = [NSUUID UUID];
        NSString* fallbackTitle = [[BHTBundle sharedBundle]
            localizedStringForKey:@"DOWNLOAD_VIDEOS_TITLE"];
        NSString* stringsPath = [NSBundle.mainBundle pathForResource:@"T1Strings_T1Strings"
                                                              ofType:@"bundle"];
        NSBundle* strings = stringsPath ? [NSBundle bundleWithPath:stringsPath] : nil;
        NSString* downloadTitle = [strings localizedStringForKey:@"DOWNLOAD_ACTIVITY_VIEW_LABEL"
                                                           value:fallbackTitle
                                                           table:nil]
                                      ?: fallbackTitle;

        // Downloads and direct photo saves run asynchronously; no progress HUD
        // is presented over the timeline or the media viewer.
        void (^finishDownload)(BOOL, void (^)(void)) = ^(BOOL success, void (^completion)(void)) {
            UINotificationFeedbackGenerator* feedback = [UINotificationFeedbackGenerator new];
            [feedback notificationOccurred:success ? UINotificationFeedbackTypeSuccess : UINotificationFeedbackTypeError];
            if (!success) {
                UIAlertController* alert = [UIAlertController
                    alertControllerWithTitle:[[BHTBundle sharedBundle] localizedTwitterStringForKey:@"ERROR_ALERT_TITLE"]
                                     message:[[BHTBundle sharedBundle] localizedStringForKey:@"UNKNOWN_ERROR"]
                              preferredStyle:UIAlertControllerStyleAlert];
                [alert addAction:[UIAlertAction
                                     actionWithTitle:[[BHTBundle sharedBundle] localizedTwitterStringForKey:@"OK_ACTION_LABEL"]
                                               style:UIAlertActionStyleDefault
                                             handler:nil]];
                [TopMostController() presentViewController:alert animated:YES completion:nil];
            }
            if (completion)
                completion();
        };

        void (^ffmpegDownload)(NSString*, NSString*, double, void (^)(void)) = ^(
            NSString* args, NSString* ext, __unused double durationMs, void (^completion)(void)) {
            NSURL* outFile = [[NSURL fileURLWithPath:NSTemporaryDirectory()]
                URLByAppendingPathComponent:[NSString stringWithFormat:@"%@.%@", NSUUID.UUID.UUIDString, ext]];
            [FFmpegKit
                          executeAsync:[NSString stringWithFormat:@"%@ %@", args, outFile.path]
                  withCompleteCallback:^(FFmpegSession* session) {
                      ReturnCode* returnCode = [session getReturnCode];
                      dispatch_async(dispatch_get_main_queue(), ^{
                          if (![ReturnCode isSuccess:returnCode]) {
                              [[NSFileManager defaultManager] removeItemAtURL:outFile error:nil];
                              finishDownload(NO, completion);
                              return;
                          }

                          // Preserve the user's existing save preference and audio share sheet.
                          if ([ext isEqualToString:@"m4a"] || ![BHTSettings boolForKey:@"direct_save"]) {
                              [BHTManager showSaveVC:outFile];
                              if (completion)
                                  completion();
                              return;
                          }

                          // Photos performs the file import asynchronously. Do not block
                          // the main thread or signal success before the import finishes.
                          [[PHPhotoLibrary sharedPhotoLibrary]
                              performChanges:^{
                                  if ([ext isEqualToString:@"gif"]) {
                                      [PHAssetChangeRequest creationRequestForAssetFromImageAtFileURL:outFile];
                                  } else {
                                      [PHAssetChangeRequest creationRequestForAssetFromVideoAtFileURL:outFile];
                                  }
                              }
                              completionHandler:^(BOOL success, NSError* error) {
                                  if (error)
                                      NSLog(@"[XEnhance] Photo import failed: %@", error.localizedDescription);
                                  [[NSFileManager defaultManager] removeItemAtURL:outFile error:nil];
                                  dispatch_async(dispatch_get_main_queue(), ^{
                                      finishDownload(success, completion);
                                  });
                              }];
                      });
                  }
                       withLogCallback:nil
                withStatisticsCallback:nil];
        };

        // Variant builders
        TFNActionItem* (^makeMP4Item)(NSURL*, double, NSString*) =
            ^TFNActionItem*(NSURL* url, double durationMs, NSString* itemTitle) {
                return [objc_getClass("TFNActionItem")
                    actionItemWithTitle:itemTitle
                              imageName:@"arrow_down_circle_stroke"
                                 action:^{
                                     ffmpegDownload(
                                         [NSString stringWithFormat:@"-i %@ -c copy",
                                                                    url.absoluteString],
                                         @"mp4", durationMs, nil);
                                 }];
            };

        TFNActionItem* (^makeAudioItem)(NSURL*, double) = ^TFNActionItem*(
            NSURL* url, double durationMs) {
            return [objc_getClass("TFNActionItem")
                actionItemWithTitle:
                    [[BHTBundle sharedBundle]
                        localizedStringForKey:@"DOWNLOAD_AUDIO_OPTION_TITLE"]
                          imageName:@"arrow_down_circle_stroke"
                             action:^{
                                 ffmpegDownload(
                                     [NSString stringWithFormat:
                                                   @"-i \"%@\" -map 0:a:0 -vn -c:a copy -f mp4",
                                                   url.absoluteString],
                                     @"m4a", durationMs, nil);
                             }];
        };

        TFNActionItem* (^makeGIFItem)(NSURL*, double) = ^TFNActionItem*(
            NSURL* url, double durationMs) {
            return [objc_getClass("TFNActionItem")
                actionItemWithTitle:
                    [[BHTBundle sharedBundle]
                        localizedStringForKey:@"DOWNLOAD_AS_GIF_OPTION_TITLE"]
                          imageName:@"arrow_down_circle_stroke"
                             action:^{
                                 ffmpegDownload(
                                     [NSString
                                         stringWithFormat:@"-i %@ -an -vf "
                                                          @"split[a][b];[a]palettegen["
                                                          @"p];[b][p]paletteuse",
                                                          url.absoluteString],
                                     @"gif", durationMs, nil);
                             }];
        };

        TFNActionItem* (^makeHLSItem)(NSURL*, NSString*, double) = ^TFNActionItem*(
            NSURL* url, NSString* resolution, double durationMs) {
            return [objc_getClass("TFNActionItem")
                actionItemWithTitle:resolution
                          imageName:@"arrow_down_circle_stroke"
                             action:^{
                                 ffmpegDownload(
                                     [NSString
                                         stringWithFormat:
                                             @"-i %@ -vf scale=%@:flags=lanczos -c:v "
                                             @"h264_videotoolbox -b:v 2M -c:a copy",
                                             url.absoluteString, resolution],
                                     @"mp4", durationMs, nil);
                             }];
        };

        // Picks the mp4 variant with the most pixels, or nil if there is none.
        NSURL* (^bestMP4URL)(TFSTwitterEntityMedia*) = ^NSURL*(
            TFSTwitterEntityMedia* media) {
            NSURL* bestURL = nil;
            NSInteger bestPixels = -1;
            for (TFSTwitterEntityMediaVideoVariant* variant in media.videoInfo
                     .variants) {
                NSURL* url =
                    variant.url.length ? [NSURL URLWithString:variant.url] : nil;
                if (!url || ![variant.contentType isEqualToString:@"video/mp4"])
                    continue;

                NSArray<NSString*>* dims =
                    [[BHTManager getVideoQuality:url.absoluteString]
                        componentsSeparatedByString:@"x"];
                NSInteger pixels =
                    dims.count == 2 ? dims[0].integerValue * dims[1].integerValue : 0;
                if (pixels > bestPixels) {
                    bestPixels = pixels;
                    bestURL = url;
                }
            }
            return bestURL;
        };

        // The automatic path downloads immediately, without quality menus.
        void (^downloadBestVideo)(TFSTwitterEntityMedia*, void (^)(void)) = ^(
            TFSTwitterEntityMedia* media, void (^completion)(void)) {
            NFBResolveSources(media, ^(NFBMediaCandidate* candidate, __unused NSArray* sources) {
                NSString* args = NFBMediaCopyArguments(candidate);
                if (!args.length) {
                    finishDownload(NO, completion);
                    return;
                }
                ffmpegDownload(args, @"mp4", 0, completion);
            });
        };

        // MP4 resolutions come from the tweet. The HLS master playlist can
        // supply the remaining resolutions without opening any media segments.
        void (^buildVariantItems)(TFSTwitterEntityMedia*, void (^)(NSArray*)) = ^(
            TFSTwitterEntityMedia* media, void (^done)(NSArray*)) {
            NSUUID* requestID = [NSUUID UUID];
            self.optionsRequestID = requestID;
            if (inlineMenu) {
                TFNActionItem* video = [objc_getClass("TFNActionItem") actionItemWithTitle:@"下载视频"
                                                                                 imageName:@"arrow_down_circle_stroke"
                                                                                    action:^{
                                                                                        downloadBestVideo(media, nil);
                                                                                    }];
                if (media.mediaType != 3) {
                    done(@[video]);
                    return;
                }
                TFNActionItem* audio = [objc_getClass("TFNActionItem") actionItemWithTitle:@"下载音频"
                                                                                 imageName:@"arrow_down_circle_stroke"
                                                                                    action:^{
                                                                                        NFBResolveAudio(media, ^(NSURL* url) {
                                                                                            if (!url) {
                                                                                                finishDownload(NO, nil);
                                                                                                return;
                                                                                            }
                                                                                            NFBMediaCandidate* input = NFBMP4Candidate(url);
                                                                                            if (!input) {
                                                                                                finishDownload(NO, nil);
                                                                                                return;
                                                                                            }
                                                                                            NSString* args = [NFBMediaCopyArguments(input) stringByAppendingString:@" -map 0:a:0 -vn -f mp4"];
                                                                                            ffmpegDownload(args, @"m4a", 0, nil);
                                                                                        });
                                                                                    }];
                done(@[video, audio]);
                return;
            }
            if ([BHTSettings boolForKey:@"download_highest_quality"] && media.mediaType == 3) {
                downloadBestVideo(media, nil);
                return;
            }

            TFSTwitterEntityMediaVideoInfo* videoInfo = media.videoInfo;
            double durationMs = [videoInfo respondsToSelector:@selector(duration)]
                                    ? videoInfo.duration * 1000.0
                                    : 0.0;
            NSMutableArray<NSURL*>* mp4URLs = [NSMutableArray new];
            NSURL* m3u8URL = nil;
            for (TFSTwitterEntityMediaVideoVariant* variant in videoInfo.variants) {
                NSURL* url =
                    variant.url.length ? [NSURL URLWithString:variant.url] : nil;
                if (!url)
                    continue;

                if ([variant.contentType isEqualToString:@"video/mp4"])
                    [mp4URLs addObject:url];
                else if ([variant.contentType
                             isEqualToString:@"application/x-mpegURL"] &&
                         !m3u8URL)
                    m3u8URL = url;
            }

            void (^presentVariants)(NSArray<NSString*>*, double) = ^(
                NSArray<NSString*>* hlsResolutions, double videoDurationMs) {
                NSMutableArray* items = [NSMutableArray new];
                NSMutableSet<NSString*>* offered = [NSMutableSet new];
                BOOL isGIF = media.mediaType == 2;
                for (NSURL* url in mp4URLs) {
                    NSString* quality = [BHTManager getVideoQuality:url.absoluteString];
                    NSString* itemTitle =
                        isGIF ? [[BHTBundle sharedBundle]
                                    localizedStringForKey:@"DOWNLOAD_AS_MP4_OPTION_TITLE"]
                              : quality;
                    [offered addObject:quality];
                    [items addObject:makeMP4Item(url, videoDurationMs, itemTitle)];
                    if (isGIF)
                        [items addObject:makeGIFItem(url, videoDurationMs)];
                }
                // GIFs are also delivered as MP4, but have no audio track.
                if (!isGIF && mp4URLs.count > 0)
                    [items addObject:makeAudioItem(bestMP4URL(media), videoDurationMs)];
                for (NSString* resolution in hlsResolutions) {
                    if ([offered containsObject:resolution])
                        continue;

                    [offered addObject:resolution];
                    [items addObject:makeHLSItem(m3u8URL, resolution, videoDurationMs)];
                }
                done(items);
            };

            if (!m3u8URL) {
                presentVariants(@[], durationMs);
                return;
            }

            // Resolve HLS variants without a loading modal. A newer request
            // invalidates a late result, rather than reopening the old sheet.
            void (^finishLookup)(NSArray<NSString*>*, double) = ^(
                NSArray<NSString*>* resolutions, double probedDurationMs) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if ([self.optionsRequestID isEqual:requestID])
                        presentVariants(resolutions,
                                        probedDurationMs > 0 ? probedDurationMs : durationMs);
                });
            };
            LookupHLSResolutions(m3u8URL, mp4URLs.count > 0, finishLookup);
        };

        // Filter to video/GIF so grouping keys off the real video count, not the
        // raw media count.
        NSMutableArray<TFSTwitterEntityMedia*>* videoEntities =
            [NSMutableArray new];
        for (TFSTwitterEntityMedia* media in mediaEntities) {
            if ((media.mediaType == 2 || media.mediaType == 3) &&
                media.videoInfo.variants.count > 0) {
                [videoEntities addObject:media];
            }
        }

        void (^presentSheet)(NSString*, NSArray*) = ^(NSString* title, NSArray* items) {
            TFNMenuSheetViewController* sheet =
                [[objc_getClass("TFNMenuSheetViewController") alloc]
                    initWithTitle:title
                      actionItems:items];
            [sheet tfn_presentFromViewController:TopMostController() animated:YES];
        };
        NSString* qualityTitle = [[[BHTBundle sharedBundle]
            localizedStringForKey:@"DOWNLOAD_MENU_TITLE"]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        void (^presentQualitySheet)(NSArray*) = ^(NSArray* items) {
            presentSheet(inlineMenu ? @"下载" : qualityTitle, items);
        };

        if (!videoEntities.count) {
            finishDownload(NO, nil);
            return;
        }
        if (videoEntities.count > 1) {
            NSMutableArray* groups = [NSMutableArray new];
            [videoEntities enumerateObjectsUsingBlock:^(TFSTwitterEntityMedia* media,
                                                        NSUInteger idx, BOOL* stop) {
                [groups
                    addObject:[objc_getClass("TFNActionItem")
                                  actionItemWithTitle:
                                      [NSString
                                          stringWithFormat:
                                              [[BHTBundle sharedBundle]
                                                  localizedStringForKey:
                                                      @"DOWNLOAD_VIDEO_NUMBER_TITLE"],
                                              (unsigned long)idx + 1]
                                            imageName:@"arrow_down_circle_stroke"
                                               action:^{
                                                   buildVariantItems(media, presentQualitySheet);
                                               }]];
            }];
            // Offer a single item that grabs the best source of every video. Downloads
            // run one after another, including completion of direct photo saves.
            BOOL allVideos = YES;
            for (TFSTwitterEntityMedia* media in videoEntities) {
                if (media.mediaType != 3) {
                    allVideos = NO;
                    break;
                }
            }
            if (allVideos && [BHTSettings boolForKey:@"download_all_videos"]) {
                NSArray<TFSTwitterEntityMedia*>* queue = videoEntities.copy;
                [groups
                    insertObject:[objc_getClass("TFNActionItem")
                                     actionItemWithTitle:
                                         [[BHTBundle sharedBundle]
                                             localizedStringForKey:
                                                 @"DOWNLOAD_ALL_VIDEOS_OPTION_TITLE"]
                                               imageName:@"arrow_down_circle_stroke"
                                                  action:^{
                                                      __block void (^downloadNext)(NSUInteger);
                                                      downloadNext = ^(NSUInteger idx) {
                                                          if (idx >= queue.count) {
                                                              downloadNext = nil;
                                                              return;
                                                          }
                                                          if (inlineMenu || [BHTSettings boolForKey:@"download_highest_quality"]) {
                                                              downloadBestVideo(queue[idx], ^{
                                                                  downloadNext(idx + 1);
                                                              });
                                                              return;
                                                          }
                                                          NSURL* url = bestMP4URL(queue[idx]);
                                                          if (!url) {
                                                              downloadNext(idx + 1);
                                                              return;
                                                          }
                                                          ffmpegDownload(
                                                              [NSString
                                                                  stringWithFormat:@"-i %@ -c copy",
                                                                                   url.absoluteString],
                                                              @"mp4", 0, ^{
                                                                  downloadNext(idx + 1);
                                                              });
                                                      };
                                                      downloadNext(0);
                                                  }]
                         atIndex:0];
            }
            presentSheet(downloadTitle, groups);
        } else {
            buildVariantItems(videoEntities.firstObject, presentQualitySheet);
        }
    } @catch (__unused NSException* ex) {
        UIAlertController* alert = [UIAlertController
            alertControllerWithTitle:
                [[BHTBundle sharedBundle]
                    localizedTwitterStringForKey:@"ERROR_ALERT_TITLE"]
                             message:[[BHTBundle sharedBundle]
                                         localizedStringForKey:@"UNKNOWN_ERROR"]
                      preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction
                             actionWithTitle:[[BHTBundle sharedBundle]
                                                 localizedTwitterStringForKey:
                                                     @"OK_ACTION_LABEL"]
                                       style:UIAlertActionStyleDefault
                                     handler:nil]];
        [TopMostController() presentViewController:alert
                                          animated:YES
                                        completion:nil];
    }
}

@end
