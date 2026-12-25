//
//  BHTBundle.m
//  NeoFreeBird
//
//  Created by BandarHelal on 07/08/2022.
//

#import "BHTBundle.h"

@interface BHTBundle ()
@property (nonatomic, strong) NSBundle* mainBundle;
@property (nonatomic, strong) NSBundle* preferredChineseBundle;
@property (nonatomic, strong) NSBundle* englishBundle;
- (instancetype)initWithBundlePath:(NSURL*)bundlePath preferredLanguage:(NSString*)language;
@end

// The upstream Simplified Chinese resource uses a legacy zh_CN directory.
static NSString* BHTChineseLocalization(NSString* language) {
    NSString* normalized = [[language stringByReplacingOccurrencesOfString:@"_" withString:@"-"] lowercaseString];
    NSArray<NSString*>* parts = [normalized componentsSeparatedByString:@"-"];
    if (![parts.firstObject isEqualToString:@"zh"]) {
        return nil;
    }
    if ([parts containsObject:@"hant"]) {
        return @"zh-Hant";
    }
    if ([parts containsObject:@"hans"]) {
        return @"zh_CN";
    }
    if ([parts containsObject:@"tw"] || [parts containsObject:@"hk"] || [parts containsObject:@"mo"]) {
        return @"zh-Hant";
    }
    return @"zh_CN";
}

static NSBundle* BHTLanguageBundle(NSBundle* bundle, NSString* language) {
    if (!bundle.bundlePath.length || !language.length) {
        return nil;
    }
    NSString* path = [bundle.bundlePath stringByAppendingPathComponent:[language stringByAppendingPathExtension:@"lproj"]];
    return path.length ? [NSBundle bundleWithPath:path] : nil;
}

@implementation BHTBundle
+ (instancetype)sharedBundle {
    static BHTBundle* sharedBundle = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSFileManager* fileManager = [NSFileManager defaultManager];
        NSURL* bundlePath = nil;
        if ([fileManager
                fileExistsAtPath:
                    @"/Library/Application Support/BHT/BHTwitter.bundle"]) {
            bundlePath = [NSURL
                fileURLWithPath:@"/Library/Application Support/BHT/BHTwitter.bundle"];
        } else if ([fileManager fileExistsAtPath:@"/var/jb/Library/Application "
                                                 @"Support/BHT/BHTwitter.bundle"]) {
            bundlePath = [NSURL
                fileURLWithPath:
                    @"/var/jb/Library/Application Support/BHT/BHTwitter.bundle"];
        } else {
            bundlePath = [[NSBundle mainBundle] URLForResource:@"BHTwitter"
                                                 withExtension:@"bundle"];
        }

        NSString* language = [NSBundle mainBundle].preferredLocalizations.firstObject ?: [NSLocale preferredLanguages].firstObject;
        sharedBundle = [[self alloc] initWithBundlePath:bundlePath preferredLanguage:language];
    });
    return sharedBundle;
}
- (instancetype)initWithBundlePath:(NSURL*)bundlePath preferredLanguage:(NSString*)language {
    if (self = [super init]) {
        self.mainBundle = bundlePath.path.length ? [NSBundle bundleWithPath:bundlePath.path] : nil;
        self.preferredChineseBundle = BHTLanguageBundle(self.mainBundle, BHTChineseLocalization(language));
        self.englishBundle = BHTLanguageBundle(self.mainBundle, @"en");
    }
    return self;
}

- (NSString*)localizedStringForKey:(NSString*)key {
    NSBundle* preferred = self.preferredChineseBundle ?: self.mainBundle;
    NSString* localized = [preferred localizedStringForKey:key value:key table:nil];
    // Fall back for every missing key, not only the profile-date settings.
    if (!localized.length || [localized isEqualToString:key]) {
        localized = [self.englishBundle localizedStringForKey:key value:key table:nil];
    }
    return localized.length ? localized : key;
}

// Fetches one of Twitter's own strings, reusing the app's translations for
// every language. These flow through the terminology rename hook like any app
// string.
- (NSString*)localizedTwitterStringForKey:(NSString*)key {
    static NSBundle* twitterBundle = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString* path =
            [[NSBundle mainBundle] pathForResource:@"Localization_Localization"
                                            ofType:@"bundle"];
        twitterBundle =
            path ? [NSBundle bundleWithPath:path] : [NSBundle mainBundle];
    });
    return [twitterBundle localizedStringForKey:key value:key table:nil];
}
- (NSURL*)pathForFile:(NSString*)fileName {
    return [self.mainBundle URLForResource:fileName withExtension:nil];
}
@end
