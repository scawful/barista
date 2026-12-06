// Open Oracle.app: Finder's default opener for .yazeproj bundles.
//
// Finder delivers double-clicked documents as Apple Events, not argv, so this
// is a minimal NSApplication. Each opened bundle goes to
// `oracle_yaze_hub.py open-path`; a plain launch (Dock, Spotlight) runs
// `oracle_yaze_hub.py open-yaze`. The hub returns once the editor is spawned
// and posts a notification itself when a launch fails, so this app quits
// right away. Build and install: scripts/install_open_oracle_app.sh.
#import <Cocoa/Cocoa.h>

static NSString *HubScript(void) {
  NSString *path = [NSBundle.mainBundle objectForInfoDictionaryKey:@"OracleHubScript"];
  return path.stringByExpandingTildeInPath;
}

static void RunHub(NSArray<NSString *> *args) {
  NSTask *task = [NSTask new];
  task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
  task.arguments = [@[ HubScript() ] arrayByAddingObjectsFromArray:args];
  NSError *error = nil;
  if (![task launchAndReturnError:&error]) {
    NSLog(@"Open Oracle: could not run %@: %@", HubScript(), error);
    return;
  }
  [task waitUntilExit];
}

@interface OpenOracleDelegate : NSObject <NSApplicationDelegate>
@property(nonatomic) BOOL handledDocuments;
@end

@implementation OpenOracleDelegate

- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls {
  self.handledDocuments = YES;
  NSMutableArray<NSString *> *args = [NSMutableArray arrayWithObject:@"open-path"];
  for (NSURL *url in urls) {
    if (url.isFileURL) [args addObject:url.path];
  }
  if (args.count > 1) RunHub(args);
  [app terminate:nil];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
  // Documents can arrive just after launch finishes; wait briefly for them.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(400 * NSEC_PER_MSEC)),
                 dispatch_get_main_queue(), ^{
                   if (self.handledDocuments) return;
                   RunHub(@[ @"open-yaze" ]);
                   [NSApp terminate:nil];
                 });
}

@end

int main(void) {
  @autoreleasepool {
    NSApplication *app = NSApplication.sharedApplication;
    OpenOracleDelegate *delegate = [OpenOracleDelegate new];
    app.delegate = delegate;
    [app run];
  }
  return 0;
}
