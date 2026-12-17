// CodaAIStems — AI 本地伴奏双轨注入插件
// Version marker for the plugin shelf: CodaVer|AIStems|1.0.1
//
// Entry point. Only activates inside the Coda host app (main executable
// named CodaIOS, same convention as CodaTweak), so injecting this dylib
// into another app by mistake does nothing. All real work is in Swift;
// this file only checks the host and hands over once the app is up.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <string.h>

extern void CodaAIStemsPluginStart(void);

static BOOL CodaAIStemsIsCodaHost(void) {
    NSString *exePath = [NSBundle mainBundle].executablePath;
    NSString *exeName = exePath.lastPathComponent;
    return [exeName isEqualToString:@"CodaIOS"];
}

__attribute__((constructor))
static void CodaAIStemsBootstrap(void) {
    if (!CodaAIStemsIsCodaHost()) {
        return;
    }
    // Wait until the app has a window/scene before touching UIKit.
    __block id observer = [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationDidBecomeActiveNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
                    [[NSNotificationCenter defaultCenter] removeObserver:observer];
                    CodaAIStemsPluginStart();
                }];
}
