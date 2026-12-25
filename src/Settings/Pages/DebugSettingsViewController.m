//
//  DebugSettingsViewController.m
//  NeoFreeBird
//
//  Created by nyaathea
//

#import "Settings/Pages/DebugSettingsViewController.h"
#import "Headers/TWHeaders.h"
#import "Hooks/MediaDownloads/InlineVideoDownload.h"

@implementation DebugSettingsViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:@"下载诊断 / Download diagnostics"
                style:UIBarButtonItemStylePlain
               target:self
               action:@selector(showDownloadEntryDiagnostics)];
}

- (void)showDownloadEntryDiagnostics {
    NSString* report = NFBDownloadEntryDiagnostics();
    UIActivityViewController* sheet = [[UIActivityViewController alloc] initWithActivityItems:@[report]
                                                                        applicationActivities:nil];
    sheet.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItem;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (NSString*)pageKey {
    return @"debug";
}

- (void)switchChanged:(UISwitch*)sender {
    [super switchChanged:sender];
    NSString* key = objc_getAssociatedObject(sender, @"prefKey");
    if ([key isEqualToString:@"flex_twitter"]) {
        if (sender.isOn) {
            [[objc_getClass("FLEXManager") sharedManager] showExplorer];
        } else {
            [[objc_getClass("FLEXManager") sharedManager] hideExplorer];
        }
    }
}

@end
