#import "WAPrefix.h"

@interface WASettingsUI : NSObject
+ (void)injectEntryIntoSettingsController:(id)settingsVC;
+ (void)showFloatingButtonIfNeeded;
+ (void)openSettingsFromController:(UIViewController *)vc;
@end
