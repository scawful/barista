#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <errno.h>
#import <fcntl.h>
#import <math.h>
#import <poll.h>
#import <spawn.h>
#import <stdlib.h>
#import <signal.h>
#import <string.h>
#import <sys/stat.h>
#import <sys/wait.h>
#import <time.h>
#import <unistd.h>
#include "barista_core.h"

extern char **environ;

static const NSUInteger kMaxTaskOutputBytes = 4 * 1024 * 1024;
static volatile sig_atomic_t keep_running = 1;
static const NSTimeInterval kDefaultSafetyRefreshSeconds = 5.0;
static const NSTimeInterval kEventRefreshDebounceSeconds = 0.05;
static const NSTimeInterval kEventRefreshMaximumDeferralSeconds = 0.25;
static const NSTimeInterval kRunLoopMaximumSleepSeconds = 0.25;
static const NSTimeInterval kTaskFastPollWindowSeconds = 0.02;
static const NSTimeInterval kTaskFastPollIntervalSeconds = 0.001;
static const NSTimeInterval kTaskSettledPollIntervalSeconds = 0.01;

static void handle_signal(int signum) {
  (void)signum;
  keep_running = 0;
}

static NSTimeInterval monotonic_seconds(void) {
  struct timespec timestamp = {0};
  if (clock_gettime(CLOCK_MONOTONIC, &timestamp) == 0) {
    return (NSTimeInterval)timestamp.tv_sec +
        ((NSTimeInterval)timestamp.tv_nsec / 1000000000.0);
  }
  return NSProcessInfo.processInfo.systemUptime;
}

static NSTimeInterval task_poll_interval_seconds(NSTimeInterval elapsedSeconds) {
  return elapsedSeconds >= 0.0 && elapsedSeconds < kTaskFastPollWindowSeconds
      ? kTaskFastPollIntervalSeconds
      : kTaskSettledPollIntervalSeconds;
}

static NSString *sanitize_value(NSString *value) {
  if (value == nil) {
    return @"";
  }
  return [[[value stringByReplacingOccurrencesOfString:@"\t" withString:@" "]
      stringByReplacingOccurrencesOfString:@"\n" withString:@" "]
      stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
}

static NSString *env_value(NSString *key) {
  NSString *value = NSProcessInfo.processInfo.environment[key];
  return value.length > 0 ? value : nil;
}

static NSString *default_config_dir(void) {
  NSString *configDir = env_value(@"BARISTA_CONFIG_DIR");
  if (configDir.length > 0) {
    return configDir;
  }
  configDir = env_value(@"CONFIG_DIR");
  if (configDir.length > 0) {
    return configDir;
  }
  NSString *home = NSHomeDirectory();
  return [home stringByAppendingPathComponent:@".config/sketchybar"];
}

static NSString *state_dir(void) {
  NSString *custom = env_value(@"BARISTA_RUNTIME_CONTEXT_DIR");
  if (custom.length > 0) {
    return custom;
  }
  return [[default_config_dir() stringByAppendingPathComponent:@"cache"] stringByAppendingPathComponent:@"runtime_context"];
}

static NSString *front_app_file(void) {
  return [state_dir() stringByAppendingPathComponent:@"front_app.tsv"];
}

static NSString *yabai_bin(void) {
  NSString *value = env_value(@"BARISTA_YABAI_BIN");
  if (value.length > 0) {
    return value;
  }
  return @"yabai";
}

static NSTimeInterval task_timeout_seconds(void) {
  NSString *value = env_value(@"BARISTA_RUNTIME_CONTEXT_QUERY_TIMEOUT");
  double seconds = value.length > 0 ? value.doubleValue : 1.0;
  if (!isfinite(seconds) || seconds <= 0.0) {
    seconds = 1.0;
  }
  return seconds;
}

static NSTimeInterval safety_refresh_seconds(void) {
  NSString *value = env_value(@"BARISTA_RUNTIME_CONTEXT_FRONT_APP_SAFETY_INTERVAL");
  double seconds = value.length > 0 ? value.doubleValue : kDefaultSafetyRefreshSeconds;
  if (seconds <= 0.0) {
    seconds = kDefaultSafetyRefreshSeconds;
  }
  return seconds;
}

static BOOL task_process_group_exists(pid_t child) {
  return kill(-child, 0) == 0 || errno == EPERM;
}

static void stop_task_process_group(pid_t child, BOOL childNeedsReap,
                                    int *status) {
  if (child <= 0) {
    return;
  }
  if (kill(-child, SIGTERM) != 0 && errno == ESRCH && childNeedsReap) {
    kill(child, SIGTERM);
  }
  BOOL childReaped = !childNeedsReap;
  NSTimeInterval graceStart = monotonic_seconds();
  while (monotonic_seconds() - graceStart < 0.05) {
    if (!childReaped) {
      pid_t waited = waitpid(child, status, WNOHANG);
      if (waited == child || (waited < 0 && errno == ECHILD)) {
        childReaped = YES;
      } else if (waited < 0 && errno != EINTR) {
        break;
      }
    }
    if (childReaped && !task_process_group_exists(child)) {
      return;
    }
    usleep(1000);
  }
  if (kill(-child, SIGKILL) != 0 && errno == ESRCH && !childReaped) {
    kill(child, SIGKILL);
  }
  if (!childReaped) {
    while (waitpid(child, status, 0) < 0 && errno == EINTR) {
    }
  }
}

static NSString *run_task(NSString *launchPath, NSArray<NSString *> *arguments) {
  if (launchPath.length == 0 || arguments.count > 32) {
    return nil;
  }
  const char *path = launchPath.fileSystemRepresentation;
  if (path == NULL || path[0] == '\0') {
    return nil;
  }
  char **argv = calloc(arguments.count + 2, sizeof(char *));
  if (argv == NULL) {
    return nil;
  }
  argv[0] = (char *)path;
  for (NSUInteger i = 0; i < arguments.count; i++) {
    argv[i + 1] = (char *)arguments[i].UTF8String;
    if (argv[i + 1] == NULL) {
      free(argv);
      return nil;
    }
  }

  int pipeFDs[2];
  if (pipe(pipeFDs) != 0) {
    free(argv);
    return nil;
  }
  int readFlags = fcntl(pipeFDs[0], F_GETFL, 0);
  if (readFlags < 0 ||
      fcntl(pipeFDs[0], F_SETFL, readFlags | O_NONBLOCK) != 0 ||
      fcntl(pipeFDs[0], F_SETFD, FD_CLOEXEC) != 0 ||
      fcntl(pipeFDs[1], F_SETFD, FD_CLOEXEC) != 0) {
    close(pipeFDs[0]);
    close(pipeFDs[1]);
    free(argv);
    return nil;
  }

  posix_spawn_file_actions_t actions;
  posix_spawnattr_t attributes;
  BOOL actionsReady = posix_spawn_file_actions_init(&actions) == 0;
  BOOL attributesReady = posix_spawnattr_init(&attributes) == 0;
  int spawnError = EINVAL;
  pid_t child = -1;
  if (actionsReady && attributesReady) {
    int error = posix_spawn_file_actions_addclose(&actions, pipeFDs[0]);
    error |= posix_spawn_file_actions_adddup2(&actions, pipeFDs[1], STDOUT_FILENO);
    error |= posix_spawn_file_actions_addclose(&actions, pipeFDs[1]);
    error |= posix_spawn_file_actions_addopen(&actions, STDERR_FILENO,
                                             "/dev/null", O_WRONLY, 0);
    error |= posix_spawnattr_setpgroup(&attributes, 0);
    error |= posix_spawnattr_setflags(&attributes,
        POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP);
    if (error == 0) {
      spawnError = posix_spawnp(&child, path, &actions, &attributes, argv, environ);
    }
  }
  if (actionsReady) {
    posix_spawn_file_actions_destroy(&actions);
  }
  if (attributesReady) {
    posix_spawnattr_destroy(&attributes);
  }
  close(pipeFDs[1]);
  free(argv);
  if (spawnError != 0) {
    close(pipeFDs[0]);
    return nil;
  }

  NSMutableData *data = [NSMutableData data];
  NSTimeInterval started = monotonic_seconds();
  NSTimeInterval timeout = task_timeout_seconds();
  BOOL childDone = NO;
  BOOL eof = NO;
  BOOL failed = NO;
  int childStatus = 0;
  while (!childDone || !eof) {
    NSTimeInterval elapsed = monotonic_seconds() - started;
    if (elapsed >= timeout) {
      failed = YES;
      break;
    }
    int waitMilliseconds = (int)ceil(fmin(timeout - elapsed,
        task_poll_interval_seconds(elapsed)) * 1000.0);
    // Once stdout closes, sleep until the next reap check instead of spinning
    // on POLLHUP while a wrapper finishes its remaining work.
    struct pollfd descriptor = {
      .fd = eof ? -1 : pipeFDs[0],
      .events = POLLIN | POLLHUP,
      .revents = 0,
    };
    int pollResult = poll(&descriptor, 1, waitMilliseconds);
    if (pollResult < 0 && errno != EINTR) {
      failed = YES;
      break;
    }
    if (pollResult > 0 && (descriptor.revents & (POLLIN | POLLHUP))) {
      while (YES) {
        unsigned char buffer[8192];
        ssize_t count = read(pipeFDs[0], buffer, sizeof(buffer));
        if (count > 0) {
          if (data.length + (NSUInteger)count > kMaxTaskOutputBytes) {
            failed = YES;
            break;
          }
          [data appendBytes:buffer length:(NSUInteger)count];
          continue;
        }
        if (count == 0) {
          eof = YES;
        } else if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
          failed = YES;
        }
        break;
      }
    }
    if (pollResult > 0 && (descriptor.revents & (POLLERR | POLLNVAL))) {
      failed = YES;
    }
    if (!childDone) {
      pid_t waited = waitpid(child, &childStatus, WNOHANG);
      if (waited == child) {
        childDone = YES;
      } else if (waited < 0 && errno != EINTR) {
        failed = YES;
        childDone = YES;
      }
    }
    if (failed) {
      break;
    }
  }
  close(pipeFDs[0]);
  // The spawned child is its own group leader. Cleanup also covers wrappers
  // whose descendants hold stdout open or survive after the wrapper exits.
  stop_task_process_group(child, !childDone, &childStatus);
  if (failed || data.length == 0 || !WIFEXITED(childStatus) ||
      WEXITSTATUS(childStatus) != 0) {
    return nil;
  }
  NSString *output = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
  return [output stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static id parse_json(NSString *json) {
  if (json.length == 0) {
    return nil;
  }
  NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
  if (data.length == 0) {
    return nil;
  }
  return [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
}

static NSDictionary *query_object(NSArray<NSString *> *arguments) {
  id value = parse_json(run_task(yabai_bin(), arguments));
  return [value isKindOfClass:[NSDictionary class]] ? value : nil;
}

static NSArray *query_array(NSArray<NSString *> *arguments) {
  id value = parse_json(run_task(yabai_bin(), arguments));
  return [value isKindOfClass:[NSArray class]] ? value : nil;
}

static BOOL bool_value(id value);

static NSNumber *number_value(id value) {
  return [value isKindOfClass:[NSNumber class]] ? value : nil;
}

static BOOL bool_value(id value) {
  return [value respondsToSelector:@selector(boolValue)] ? [value boolValue] : NO;
}

static NSString *string_value(id value) {
  if ([value isKindOfClass:[NSString class]]) {
    return value;
  }
  if ([value respondsToSelector:@selector(stringValue)]) {
    return [value stringValue];
  }
  return nil;
}

static NSArray *all_space_records(void) {
  return query_array(@[@"-m", @"query", @"--spaces"]);
}

static NSDictionary *current_space_record_from_array(NSArray *spaces) {
  NSDictionary *firstVisible = nil;

  for (id candidate in spaces) {
    if (![candidate isKindOfClass:[NSDictionary class]]) {
      continue;
    }
    NSDictionary *space = (NSDictionary *)candidate;
    if (bool_value(space[@"has-focus"])) {
      return space;
    }
    if (firstVisible == nil && bool_value(space[@"is-visible"])) {
      firstVisible = space;
    }
  }

  return firstVisible;
}

static NSDictionary *space_record_for_index(NSArray *spaces, NSNumber *index) {
  if (index == nil) {
    return nil;
  }

  for (id candidate in spaces) {
    if (![candidate isKindOfClass:[NSDictionary class]]) {
      continue;
    }
    NSDictionary *space = (NSDictionary *)candidate;
    NSNumber *candidateIndex = number_value(space[@"index"]);
    if (candidateIndex != nil && [candidateIndex isEqualToNumber:index]) {
      return space;
    }
  }

  return nil;
}

static NSString *frontmost_app_name(NSDictionary *focusedWindow) {
  NSString *override = env_value(@"BARISTA_RUNTIME_CONTEXT_FRONT_APP_NAME");
  if (override.length > 0) {
    return override;
  }

  NSRunningApplication *frontmost = NSWorkspace.sharedWorkspace.frontmostApplication;
  NSString *workspaceName = frontmost.localizedName;
  NSString *focusedApp = string_value(focusedWindow[@"app"]);
  if (focusedApp.length > 0 && !bool_value(focusedWindow[@"is-minimized"])) {
    if (workspaceName.length > 0 && [focusedApp caseInsensitiveCompare:workspaceName] == NSOrderedSame) {
      return workspaceName;
    }
    return focusedApp;
  }
  if (workspaceName.length > 0) {
    return workspaceName;
  }
  return @"";
}

static NSInteger window_rank(NSDictionary *window, NSString *appName, NSNumber *spaceIndex, NSNumber *displayIndex) {
  NSInteger rank = 0;
  NSString *windowApp = string_value(window[@"app"]);
  if (windowApp.length == 0 || [windowApp caseInsensitiveCompare:appName] != NSOrderedSame) {
    rank += 1000;
  }
  if (bool_value(window[@"is-minimized"])) {
    rank += 100;
  }
  if (!bool_value(window[@"has-focus"])) {
    rank += 10;
  }
  if (spaceIndex && ![number_value(window[@"space"]) isEqualToNumber:spaceIndex]) {
    rank += 2;
  }
  if (displayIndex && ![number_value(window[@"display"]) isEqualToNumber:displayIndex]) {
    rank += 1;
  }
  rank += [number_value(window[@"id"]) integerValue];
  return rank;
}

static BOOL is_app_match(NSString *windowApp, NSString *windowTitle, NSString *appName) {
  if (windowApp.length == 0 || appName.length == 0) return NO;
  if ([windowApp caseInsensitiveCompare:appName] == NSOrderedSame) return YES;
  if ([windowApp isEqualToString:@"barista-agent"]) {
    if ([appName isEqualToString:@"Barista Files"] && ([windowTitle containsString:@"Barista Files"] || [windowTitle hasSuffix:@"- Barista Files"])) return YES;
    if ([appName isEqualToString:@"Barista View"] && ([windowTitle containsString:@"Barista View"] || [windowTitle hasSuffix:@"- Barista View"])) return YES;
  }
  return NO;
}

static NSDictionary *select_matching_window(NSString *appName, NSNumber *spaceIndex, NSNumber *displayIndex, NSDictionary *focusedWindow) {
  if (appName.length == 0) {
    return nil;
  }

  NSString *focusedApp = string_value(focusedWindow[@"app"]);
  NSString *focusedTitle = string_value(focusedWindow[@"title"]);
  if (focusedWindow && focusedApp.length > 0 && is_app_match(focusedApp, focusedTitle, appName) && !bool_value(focusedWindow[@"is-minimized"])) {
    return focusedWindow;
  }

  NSArray *windows = query_array(@[@"-m", @"query", @"--windows"]);
  NSDictionary *best = nil;
  NSInteger bestRank = NSIntegerMax;
  for (id candidate in windows) {
    if (![candidate isKindOfClass:[NSDictionary class]]) {
      continue;
    }
    NSDictionary *window = (NSDictionary *)candidate;
    NSString *windowApp = string_value(window[@"app"]);
    NSString *windowTitle = string_value(window[@"title"]);
    if (windowApp.length == 0 || !is_app_match(windowApp, windowTitle, appName) || bool_value(window[@"is-minimized"])) {
      continue;
    }
    NSInteger rank = window_rank(window, appName, spaceIndex, displayIndex);
    if (best == nil || rank < bestRank) {
      best = window;
      bestRank = rank;
    }
  }
  return best;
}

static NSDictionary<NSString *, NSString *> *build_front_app_record(void) {
  NSDictionary *focusedWindow = query_object(@[@"-m", @"query", @"--windows", @"--window"]);
  NSString *appName = frontmost_app_name(focusedWindow);
  NSArray *spaces = all_space_records();
  NSDictionary *currentSpace = current_space_record_from_array(spaces);
  NSNumber *spaceIndex = number_value(currentSpace[@"index"]);
  NSNumber *displayIndex = number_value(currentSpace[@"display"]);
  BOOL spaceVisible = bool_value(currentSpace[@"is-visible"]);

  NSString *stateIcon = @"󰋽";
  NSString *stateLabel = @"No managed window";
  NSString *locationLabel = [NSString stringWithFormat:@"Space %@ · Display %@",
                             spaceIndex ? spaceIndex.stringValue : @"?",
                             displayIndex ? displayIndex.stringValue : @"?"];
  BOOL windowAvailable = NO;
  NSString *windowID = @"";
  NSString *windowSpaceType = @"";

  NSDictionary *window = select_matching_window(appName, spaceIndex, displayIndex, focusedWindow);
  if (window != nil) {
    windowAvailable = YES;
    windowID = number_value(window[@"id"]).stringValue ?: @"";
    NSString *windowApp = string_value(window[@"app"]);
    if (windowApp.length > 0 && [windowApp caseInsensitiveCompare:appName] == NSOrderedSame) {
      appName = windowApp;
    }
    NSString *windowTitle = string_value(window[@"title"]);
    if ([appName isEqualToString:@"barista-agent"]) {
      if ([windowTitle containsString:@"Barista Files"] || [windowTitle hasSuffix:@"- Barista Files"]) {
        appName = @"Barista Files";
      } else if ([windowTitle containsString:@"Barista View"] || [windowTitle hasSuffix:@"- Barista View"]) {
        appName = @"Barista View";
      }
    }

    BOOL floating = bool_value(window[@"is-floating"]);
    BOOL sticky = bool_value(window[@"is-sticky"]);
    BOOL fullscreen = bool_value(window[@"has-fullscreen-zoom"]) || bool_value(window[@"is-native-fullscreen"]);
    NSString *layer = string_value(window[@"layer"]) ?: @"normal";
    NSString *subLayer = string_value(window[@"sub-layer"]) ?: @"";

    if (fullscreen) {
      stateIcon = @"󰊓";
      stateLabel = @"Fullscreen";
    } else if (floating) {
      stateIcon = @"󰒄";
      stateLabel = @"Floating";
    } else {
      stateIcon = @"󰆾";
      stateLabel = @"Tiled";
    }

    NSNumber *windowSpace = number_value(window[@"space"]);
    NSNumber *windowDisplay = number_value(window[@"display"]);
    NSDictionary *windowSpaceRecord = space_record_for_index(spaces, windowSpace ?: spaceIndex);
    NSString *spaceType = string_value(windowSpaceRecord[@"type"]) ?: string_value(currentSpace[@"type"]);
    windowSpaceType = spaceType ?: @"";

    if (sticky) {
      stateLabel = [stateLabel stringByAppendingString:@" · Sticky"];
    }
    if ([subLayer isEqualToString:@"above"] || [layer isEqualToString:@"above"]) {
      stateLabel = [stateLabel stringByAppendingString:@" · Above"];
    } else if ([layer isEqualToString:@"below"]) {
      stateLabel = [stateLabel stringByAppendingString:@" · Below"];
    }
    if ([spaceType isEqualToString:@"float"]) {
      stateLabel = [stateLabel stringByAppendingString:@" · Float Space"];
    } else if (floating && ([spaceType isEqualToString:@"bsp"] || [spaceType isEqualToString:@"stack"])) {
      stateLabel = [stateLabel stringByAppendingString:@" · Managed Space"];
    }

    if (spaceIndex == nil && windowSpace != nil) {
      spaceIndex = windowSpace;
    }
    if (displayIndex == nil && windowDisplay != nil) {
      displayIndex = windowDisplay;
    }
    if (!spaceVisible && bool_value(window[@"has-focus"])) {
      spaceVisible = YES;
    }
    locationLabel = [NSString stringWithFormat:@"Space %@ · Display %@",
                     windowSpace ? windowSpace.stringValue : (spaceIndex ? spaceIndex.stringValue : @"?"),
                     windowDisplay ? windowDisplay.stringValue : (displayIndex ? displayIndex.stringValue : @"?")];
  }

  return @{
    @"app_name": sanitize_value(appName),
    @"window_available": windowAvailable ? @"true" : @"false",
    @"window_id": sanitize_value(windowID),
    @"window_space_type": sanitize_value(windowSpaceType),
    @"state_icon": sanitize_value(stateIcon),
    @"state_label": sanitize_value(stateLabel),
    @"location_label": sanitize_value(locationLabel),
    @"space_index": sanitize_value(spaceIndex ? spaceIndex.stringValue : @""),
    @"display_index": sanitize_value(displayIndex ? displayIndex.stringValue : @""),
    @"space_visible": spaceVisible ? @"true" : @"false"
  };
}

static NSString *record_to_tsv(NSDictionary<NSString *, NSString *> *record) {
  NSArray<NSString *> *order = @[
    @"app_name",
    @"window_available",
    @"window_id",
    @"window_space_type",
    @"state_icon",
    @"state_label",
    @"location_label",
    @"space_index",
    @"display_index",
    @"space_visible"
  ];
  NSMutableString *content = [NSMutableString string];
  for (NSString *key in order) {
    [content appendFormat:@"%@\t%@\n", key, sanitize_value(record[key] ?: @"")];
  }
  return content;
}

static BOOL ensure_state_dir(void) {
  NSError *error = nil;
  return [[NSFileManager defaultManager] createDirectoryAtPath:state_dir()
                                   withIntermediateDirectories:YES
                                                    attributes:nil
                                                         error:&error];
}

static BOOL regular_file_matches_data(NSString *path, NSData *expected) {
  if (path.length == 0 || expected == nil) {
    return NO;
  }

  const char *filePath = path.fileSystemRepresentation;
  if (filePath == NULL) {
    return NO;
  }

  int descriptor;
  do {
    descriptor = open(filePath, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
  } while (descriptor < 0 && errno == EINTR);
  if (descriptor < 0) {
    return NO;
  }

  BOOL matches = NO;
  struct stat metadata;
  if (fstat(descriptor, &metadata) == 0 &&
      S_ISREG(metadata.st_mode) &&
      metadata.st_size >= 0 &&
      (unsigned long long)metadata.st_size == (unsigned long long)expected.length) {
    const unsigned char *expectedBytes = expected.bytes;
    unsigned char buffer[4096];
    NSUInteger offset = 0;
    BOOL contentMatches = YES;

    while (offset < expected.length) {
      NSUInteger remaining = expected.length - offset;
      size_t requested = remaining < sizeof(buffer) ? (size_t)remaining : sizeof(buffer);
      ssize_t bytesRead;
      do {
        bytesRead = read(descriptor, buffer, requested);
      } while (bytesRead < 0 && errno == EINTR);

      if (bytesRead <= 0 ||
          memcmp(buffer, expectedBytes + offset, (size_t)bytesRead) != 0) {
        contentMatches = NO;
        break;
      }
      offset += (NSUInteger)bytesRead;
    }

    if (contentMatches && offset == expected.length) {
      unsigned char extraByte;
      ssize_t extraRead;
      do {
        extraRead = read(descriptor, &extraByte, sizeof(extraByte));
      } while (extraRead < 0 && errno == EINTR);
      matches = extraRead == 0;
    }
  }

  close(descriptor);
  return matches;
}

static BOOL path_targets_directory(NSString *path) {
  const char *filePath = path.fileSystemRepresentation;
  if (filePath == NULL) {
    return NO;
  }

  struct stat metadata;
  return stat(filePath, &metadata) == 0 && S_ISDIR(metadata.st_mode);
}

static BOOL publish_front_app_content(NSString *content) {
  NSData *data = [content dataUsingEncoding:NSUTF8StringEncoding];
  NSString *path = front_app_file();
  if (data == nil || path.length == 0) {
    return NO;
  }
  if (regular_file_matches_data(path, data)) {
    return YES;
  }
  if (path_targets_directory(path)) {
    return NO;
  }

  NSError *error = nil;
  return [data writeToFile:path options:NSDataWritingAtomic error:&error];
}

static int refresh_front_app_cache_with_output(BOOL printContent) {
  if (!ensure_state_dir()) {
    return 1;
  }

  NSString *content = record_to_tsv(build_front_app_record());
  if (!publish_front_app_content(content)) {
    return 1;
  }
  if (printContent) {
    printf("%s", content.UTF8String);
  }
  return 0;
}

static int refresh_front_app_cache(void) {
  return refresh_front_app_cache_with_output(NO);
}

static int print_front_app_cache(void) {
  NSString *path = front_app_file();
  NSData *data = [NSData dataWithContentsOfFile:path];
  if (data.length == 0 && refresh_front_app_cache() != 0) {
    return 1;
  }

  NSString *content = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  if (content.length == 0) {
    return 1;
  }
  printf("%s", content.UTF8String);
  return 0;
}

static int daemon_loop_with_notification_center(NSNotificationCenter *notificationCenter) {
  signal(SIGINT, handle_signal);
  signal(SIGTERM, handle_signal);

  __block BOOL eventRefreshPending = NO;
  __block NSTimeInterval eventRefreshDeadline = 0.0;
  __block NSTimeInterval eventRefreshLatestDeadline = 0.0;
  void (^scheduleEventRefresh)(NSNotification *) = ^(__unused NSNotification *notification) {
    NSTimeInterval now = monotonic_seconds();
    if (!eventRefreshPending) {
      eventRefreshLatestDeadline = now + kEventRefreshMaximumDeferralSeconds;
    }
    eventRefreshPending = YES;
    eventRefreshDeadline = MIN(now + kEventRefreshDebounceSeconds,
                               eventRefreshLatestDeadline);
  };

  NSOperationQueue *mainQueue = NSOperationQueue.mainQueue;
  id activationObserver = [notificationCenter
      addObserverForName:NSWorkspaceDidActivateApplicationNotification
                  object:nil
                   queue:mainQueue
              usingBlock:scheduleEventRefresh];
  id spaceObserver = [notificationCenter
      addObserverForName:NSWorkspaceActiveSpaceDidChangeNotification
                  object:nil
                   queue:mainQueue
              usingBlock:scheduleEventRefresh];
  id wakeObserver = [notificationCenter
      addObserverForName:NSWorkspaceDidWakeNotification
                  object:nil
                   queue:mainQueue
              usingBlock:scheduleEventRefresh];

  NSTimeInterval safetySeconds = safety_refresh_seconds();
  @autoreleasepool {
    refresh_front_app_cache();
  }
  NSTimeInterval nextSafetyRefresh = monotonic_seconds() + safetySeconds;

  while (keep_running) {
    NSTimeInterval now = monotonic_seconds();
    BOOL eventRefreshDue = eventRefreshPending && now >= eventRefreshDeadline;
    if (eventRefreshDue || now >= nextSafetyRefresh) {
      eventRefreshPending = NO;
      eventRefreshLatestDeadline = 0.0;
      @autoreleasepool {
        refresh_front_app_cache();
      }
      nextSafetyRefresh = monotonic_seconds() + safetySeconds;
      continue;
    }

    NSTimeInterval nextWake = nextSafetyRefresh;
    if (eventRefreshPending && eventRefreshDeadline < nextWake) {
      nextWake = eventRefreshDeadline;
    }
    NSTimeInterval sleepSeconds = nextWake - now;
    if (sleepSeconds > kRunLoopMaximumSleepSeconds) {
      sleepSeconds = kRunLoopMaximumSleepSeconds;
    }
    if (sleepSeconds <= 0.0) {
      continue;
    }
    @autoreleasepool {
      [[NSRunLoop currentRunLoop]
          runMode:NSDefaultRunLoopMode
       beforeDate:[NSDate dateWithTimeIntervalSinceNow:sleepSeconds]];
    }
  }

  if (activationObserver != nil) {
    [notificationCenter removeObserver:activationObserver];
  }
  if (spaceObserver != nil) {
    [notificationCenter removeObserver:spaceObserver];
  }
  if (wakeObserver != nil) {
    [notificationCenter removeObserver:wakeObserver];
  }

  return 0;
}

static int daemon_loop(void) {
  return daemon_loop_with_notification_center(NSWorkspace.sharedWorkspace.notificationCenter);
}

int BARISTA_CORE_ENTRY(runtime_context_helper)(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc < 2) {
      fprintf(stderr, "Usage: %s <refresh-front-app|fresh-front-app|front-app|focused-space|daemon>\n", argv[0]);
      return 1;
    }

    NSString *command = [NSString stringWithUTF8String:argv[1]];
    if ([command isEqualToString:@"refresh-front-app"]) {
      return refresh_front_app_cache();
    }
    if ([command isEqualToString:@"fresh-front-app"]) {
      return refresh_front_app_cache_with_output(YES);
    }
    if ([command isEqualToString:@"front-app"]) {
      return print_front_app_cache();
    }
    if ([command isEqualToString:@"focused-space"]) {
      if (refresh_front_app_cache() != 0) {
        return 1;
      }
      return print_front_app_cache();
    }
    if ([command isEqualToString:@"daemon"]) {
      return daemon_loop();
    }

    fprintf(stderr, "Unknown command: %s\n", argv[1]);
    return 1;
  }
}
