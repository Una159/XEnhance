#import <Foundation/Foundation.h>
#import "Core/BHTBundle.h"

// Supply a deterministic host language rather than changing the test machine's locale.
@interface BHTBundle (LocalizationTests)
- (instancetype)initWithBundlePath:(NSURL*)bundlePath preferredLanguage:(NSString*)language;
@end

static void Check(NSURL* url, NSString* language, NSString* key, NSString* expected) {
    BHTBundle* bundle = [[BHTBundle alloc] initWithBundlePath:url preferredLanguage:language];
    NSString* actual = [bundle localizedStringForKey:key];
    if (![actual isEqualToString:expected]) {
        NSLog(@"FAIL %@ %@: %@ (expected %@)", language, key, actual, expected);
        exit(1);
    }
}

static void CheckEnglishFallback(void) {
    NSFileManager* fm = [NSFileManager defaultManager];
    NSString* path = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.bundle", [NSUUID UUID].UUIDString]];
    NSString* en = [path stringByAppendingPathComponent:@"en.lproj"];
    NSString* zh = [path stringByAppendingPathComponent:@"zh_CN.lproj"];
    NSCAssert([fm createDirectoryAtPath:en withIntermediateDirectories:YES attributes:nil error:nil],
              @"Create English test resources");
    NSCAssert([fm createDirectoryAtPath:zh withIntermediateDirectories:YES attributes:nil error:nil],
              @"Create Chinese test resources");
    NSDictionary* info = @{
        @"CFBundleIdentifier": @"org.xenhance.localization-tests",
        @"CFBundlePackageType": @"BNDL",
        @"CFBundleDevelopmentRegion": @"en"
    };
    NSCAssert([info writeToFile:[path stringByAppendingPathComponent:@"Info.plist"] atomically:YES],
              @"Create fixture bundle metadata");
    NSCAssert([@"\"MISSING_TRANSLATION\" = \"English fallback\";"
        writeToFile:[en stringByAppendingPathComponent:@"Localizable.strings"]
        atomically:YES encoding:NSUTF8StringEncoding error:nil], @"Create English fallback");
    NSCAssert([@"\"SAMPLE\" = \"示例\";"
        writeToFile:[zh stringByAppendingPathComponent:@"Localizable.strings"]
        atomically:YES encoding:NSUTF8StringEncoding error:nil], @"Create Chinese fixture");
    NSURL* url = [NSURL fileURLWithPath:path isDirectory:YES];
    Check(url, @"zh-CN", @"SAMPLE", @"示例");
    Check(url, @"zh-CN", @"MISSING_TRANSLATION", @"English fallback");
    [fm removeItemAtPath:path error:nil];
}

int main(void) {
    @autoreleasepool {
        NSString* path = @"layout/Library/Application Support/BHT/BHTwitter.bundle";
        NSURL* url = [NSURL fileURLWithPath:path isDirectory:YES];
        Check(url, @"zh-Hans", @"DOWNLOAD_VIDEO_OPTION_TITLE", @"下载视频");
        Check(url, @"zh_CN", @"DOWNLOAD_VIDEO_OPTION_TITLE", @"下载视频");
        Check(url, @"zh-SG", @"DOWNLOAD_VIDEO_OPTION_TITLE", @"下载视频");
        Check(url, @"zh-Hant", @"DOWNLOAD_VIDEO_OPTION_TITLE", @"下載影片");
        Check(url, @"zh-TW", @"DOWNLOAD_VIDEO_OPTION_TITLE", @"下載影片");
        Check(url, @"zh-HK", @"DOWNLOAD_VIDEO_OPTION_TITLE", @"下載影片");
        Check(url, @"zh-Hans-TW", @"DOWNLOAD_VIDEO_OPTION_TITLE", @"下载视频");
        Check(url, @"zh-Hant-CN", @"DOWNLOAD_VIDEO_OPTION_TITLE", @"下載影片");
        Check(url, @"zh-Hans", @"ACCOUNT_CREATION_DATE_24H", @"24 小时制");
        Check(url, @"zh-Hans", @"NONEXISTENT_TEST_KEY", @"NONEXISTENT_TEST_KEY");
        CheckEnglishFallback();
        NSLog(@"Localization selection tests passed.");
    }
    return 0;
}
