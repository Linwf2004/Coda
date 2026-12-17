// CodaAIStems — AI 本地伴奏双轨注入插件
// Version marker for the plugin shelf: CodaVer|AIStems|1.0.2
//
// Entry point. Only activates inside the Coda host app (main executable
// named CodaIOS, same convention as CodaTweak), so injecting this dylib
// into another app by mistake does nothing. All real work is in Swift;
// this file checks the host, installs the stream-URL capture hooks
// immediately (before any playback, so the current song's stream URL
// is seen), and hands over to Swift once the app is up.
//
// Capture hooks: AVURLAsset initWithURL:options: (host builds the
// playing asset from the remote stream URL) and NSURLSession
// dataTaskWithRequest: variants carrying a Range header (host caching
// loader fetching audio bytes). Records live only in memory in Swift,
// nothing is recorded while the plugin switch is off, and the hooks
// otherwise pass through untouched.

#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <string.h>

extern void CodaAIStemsPluginStart(void);
extern BOOL CodaAIStemsCaptureEnabled(void);
extern void CodaAIStemsCaptureStreamURL(NSString *urlString,
                                        NSDictionary *headers,
                                        int32_t sourcePriority);

static BOOL CodaAIStemsIsCodaHost(void) {
    NSString *exePath = [NSBundle mainBundle].executablePath;
    NSString *exeName = exePath.lastPathComponent;
    return [exeName isEqualToString:@"CodaIOS"];
}

static BOOL CodaAIStemsIsHTTPURL(NSURL *url) {
    NSString *scheme = url.scheme.lowercaseString;
    return [scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"];
}

static void CodaAIStemsSwizzle(Class cls, SEL original, SEL swizzled) {
    Method originalMethod = class_getInstanceMethod(cls, original);
    Method swizzledMethod = class_getInstanceMethod(cls, swizzled);
    if (!originalMethod || !swizzledMethod) {
        return;
    }
    BOOL added = class_addMethod(cls, original,
                                 method_getImplementation(swizzledMethod),
                                 method_getTypeEncoding(swizzledMethod));
    if (added) {
        class_replaceMethod(cls, swizzled,
                            method_getImplementation(originalMethod),
                            method_getTypeEncoding(originalMethod));
    } else {
        method_exchangeImplementations(originalMethod, swizzledMethod);
    }
}

@interface AVURLAsset (CodaAIStemsCapture)
- (instancetype)codaAIStems_initWithURL:(NSURL *)URL
                                options:(NSDictionary<NSString *, id> *)options;
@end

@implementation AVURLAsset (CodaAIStemsCapture)
- (instancetype)codaAIStems_initWithURL:(NSURL *)URL
                                options:(NSDictionary<NSString *, id> *)options {
    if (URL && CodaAIStemsIsHTTPURL(URL) && CodaAIStemsCaptureEnabled()) {
        id headerFields = options[@"AVURLAssetHTTPHeaderFieldsKey"];
        NSDictionary *headers = [headerFields isKindOfClass:[NSDictionary class]]
            ? headerFields : nil;
        CodaAIStemsCaptureStreamURL(URL.absoluteString, headers, 0);
    }
    return [self codaAIStems_initWithURL:URL options:options];
}
@end

@interface NSURLSession (CodaAIStemsCapture)
- (NSURLSessionDataTask *)codaAIStems_dataTaskWithRequest:(NSURLRequest *)request;
- (NSURLSessionDataTask *)codaAIStems_dataTaskWithRequest:(NSURLRequest *)request
                                        completionHandler:(void (^)(NSData *_Nullable data,
                                                                    NSURLResponse *_Nullable response,
                                                                    NSError *_Nullable error))completionHandler;
@end

@implementation NSURLSession (CodaAIStemsCapture)

static void CodaAIStemsCaptureRequestIfAudioRange(NSURLRequest *request) {
    NSURL *url = request.URL;
    if (!url || !CodaAIStemsIsHTTPURL(url)) {
        return;
    }
    // Cheap filters first: only Range requests for audio-looking URLs,
    // never our own downloads. API traffic does not match.
    if (![request valueForHTTPHeaderField:@"Range"]) {
        return;
    }
    if ([request valueForHTTPHeaderField:@"X-CodaAIStems-Download"]) {
        return;
    }
    static NSSet<NSString *> *audioExtensions;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        audioExtensions = [NSSet setWithArray:@[
            @"mp3", @"m4a", @"flac", @"wav", @"aac", @"ogg", @"opus",
            @"caf", @"aiff", @"aif", @"mp4", @"mflac", @"qmc", @"ncm",
            @"kgm", @"mgg",
        ]];
    });
    if (![audioExtensions containsObject:url.pathExtension.lowercaseString]) {
        return;
    }
    if (!CodaAIStemsCaptureEnabled()) {
        return;
    }
    CodaAIStemsCaptureStreamURL(url.absoluteString,
                                request.allHTTPHeaderFields, 1);
}

- (NSURLSessionDataTask *)codaAIStems_dataTaskWithRequest:(NSURLRequest *)request {
    CodaAIStemsCaptureRequestIfAudioRange(request);
    return [self codaAIStems_dataTaskWithRequest:request];
}

- (NSURLSessionDataTask *)codaAIStems_dataTaskWithRequest:(NSURLRequest *)request
                                        completionHandler:(void (^)(NSData *_Nullable data,
                                                                    NSURLResponse *_Nullable response,
                                                                    NSError *_Nullable error))completionHandler {
    CodaAIStemsCaptureRequestIfAudioRange(request);
    return [self codaAIStems_dataTaskWithRequest:request
                               completionHandler:completionHandler];
}
@end

static void CodaAIStemsInstallCaptureHooks(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        CodaAIStemsSwizzle([AVURLAsset class],
                           @selector(initWithURL:options:),
                           @selector(codaAIStems_initWithURL:options:));
        CodaAIStemsSwizzle([NSURLSession class],
                           @selector(dataTaskWithRequest:),
                           @selector(codaAIStems_dataTaskWithRequest:));
        CodaAIStemsSwizzle([NSURLSession class],
                           @selector(dataTaskWithRequest:completionHandler:),
                           @selector(codaAIStems_dataTaskWithRequest:completionHandler:));
    });
}

__attribute__((constructor))
static void CodaAIStemsBootstrap(void) {
    if (!CodaAIStemsIsCodaHost()) {
        return;
    }
    // Hooks first, before the app can start playback.
    CodaAIStemsInstallCaptureHooks();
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
