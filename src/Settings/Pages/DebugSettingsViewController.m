//
//  DebugSettingsViewController.m
//  NeoFreeBird
//
//  Created by nyaathea
//

#import "Settings/Pages/DebugSettingsViewController.h"
#import "../NFBVisualDebug.h"
#import "Headers/TWHeaders.h"

@implementation DebugSettingsViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    UIBarButtonItem* visual = [[UIBarButtonItem alloc] initWithTitle:@"可视化调试" style:UIBarButtonItemStylePlain target:self action:@selector(openVisualDebug)];
    self.navigationItem.rightBarButtonItems = [@[visual] arrayByAddingObjectsFromArray:self.navigationItem.rightBarButtonItems ?: @[]];
}
- (void)openVisualDebug {
    NFBOpenVisualDebug(self.view.window);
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
