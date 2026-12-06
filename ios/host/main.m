// magpie iOS host
//
// 一个极小的壳：启动时 posix_spawn 内置的 magpie 二进制，跑
//   magpie web --addr 127.0.0.1:3430 --no-open
// 然后用 WKWebView 加载它的页面。界面完全来自 magpie 自己的 web UI。
//
// 编译：xcrun -sdk iphoneos clang -arch arm64 -target arm64-apple-ios15.0 -fobjc-arc

#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <AVFoundation/AVFoundation.h>

#import <spawn.h>
#import <fcntl.h>
#import <stdlib.h>
#import <string.h>
#import <sys/stat.h>
#import <sys/wait.h>
#import <unistd.h>

static NSString *const kMagpieHost = @"127.0.0.1";
static NSString *const kMagpiePort = @"3430";
// 固定下来，壳自己拼页面链接就不用去解析子进程的 stdout
static NSString *const kMagpieKey = @"magpie-ios";

@interface MagpieAppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) AVAudioPlayer *silentPlayer;
@property (nonatomic) pid_t childPid;
@property (nonatomic) BOOL ready;
@end

@implementation MagpieAppDelegate

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
  self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
  UIViewController *root = [[UIViewController alloc] init];
  root.view.backgroundColor = [UIColor colorWithRed:0.05f green:0.05f blue:0.06f alpha:1.0f];
  self.window.rootViewController = root;

  WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
  cfg.allowsInlineMediaPlayback = YES;
  self.webView = [[WKWebView alloc] initWithFrame:root.view.bounds configuration:cfg];
  self.webView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  self.webView.hidden = YES;
  self.webView.backgroundColor = root.view.backgroundColor;
  self.webView.opaque = NO;
  [root.view addSubview:self.webView];

  self.statusLabel = [[UILabel alloc] initWithFrame:CGRectInset(root.view.bounds, 32, 32)];
  self.statusLabel.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  self.statusLabel.numberOfLines = 0;
  self.statusLabel.textAlignment = NSTextAlignmentCenter;
  self.statusLabel.textColor = [UIColor colorWithWhite:0.85f alpha:1.0f];
  self.statusLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
  self.statusLabel.text = @"magpie\n正在启动网关…";
  [root.view addSubview:self.statusLabel];

  self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
  self.spinner.center = CGPointMake(root.view.bounds.size.width / 2.0f,
                                    root.view.bounds.size.height / 2.0f + 60.0f);
  self.spinner.autoresizingMask = UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin |
                                  UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
  self.spinner.color = [UIColor colorWithWhite:0.7f alpha:1.0f];
  [self.spinner startAnimating];
  [root.view addSubview:self.spinner];

  [self.window makeKeyAndVisible];

  // 当网关用，别让屏幕自己睡
  [UIApplication sharedApplication].idleTimerDisabled = YES;

  // 后台保活：静音音频（Info.plist 里 UIBackgroundModes = audio）
  [self startSilentAudio];

  [self startMagpie];
  return YES;
}

- (void)applicationDidEnterBackground:(UIApplication *)application {
  // 后台被系统回收后回来，子进程可能已经没了：重新拉起来
  if (!self.ready || (self.childPid > 0 && waitpid(self.childPid, NULL, WNOHANG) == self.childPid)) {
    self.childPid = 0;
    self.ready = NO;
    [self startMagpie];
  }
}

#pragma mark - spawn

- (void)startMagpie {
  if (self.childPid > 0) {
    return;
  }

  NSString *exe = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"magpie"];
  if (![NSFileManager.defaultManager fileExistsAtPath:exe]) {
    self.statusLabel.text = @"app 包里没有 magpie 二进制";
    [self.spinner stopAnimating];
    return;
  }
  chmod(exe.fileSystemRepresentation, 0755);

  NSString *support = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                           NSUserDomainMask, YES) firstObject];
  [NSFileManager.defaultManager createDirectoryAtPath:support
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:NULL];
  NSString *logPath = [support stringByAppendingPathComponent:@"magpie.log"];

  posix_spawn_file_actions_t actions;
  posix_spawn_file_actions_init(&actions);
  posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0);
  posix_spawn_file_actions_addopen(&actions, 1, logPath.fileSystemRepresentation,
                                   O_WRONLY | O_CREAT | O_APPEND, 0644);
  posix_spawn_file_actions_addopen(&actions, 2, logPath.fileSystemRepresentation,
                                   O_WRONLY | O_CREAT | O_APPEND, 0644);

  NSMutableDictionary<NSString *, NSString *> *env =
      [NSProcessInfo.processInfo.environment mutableCopy];
  env[@"MAGPIE_WEB_KEY"] = kMagpieKey;
  env[@"HOME"] = NSHomeDirectory();
  env[@"TMPDIR"] = NSTemporaryDirectory();
  env[@"PATH"] = @"/usr/bin:/bin:/usr/sbin:/sbin:/var/jb/usr/bin:/var/jb/bin:/var/mobile/bin";
  env[@"NO_COLOR"] = @"1";

  NSMutableArray<NSString *> *pairs = [NSMutableArray arrayWithCapacity:env.count];
  [env enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSString *v, BOOL *stop) {
    [pairs addObject:[NSString stringWithFormat:@"%@=%@", k, v]];
  }];
  char **envp = calloc(pairs.count + 1, sizeof(char *));
  for (NSUInteger i = 0; i < pairs.count; i++) {
    envp[i] = strdup(pairs[i].UTF8String);
  }
  envp[pairs.count] = NULL;

  char *argv[] = {(char *)"magpie", (char *)"web",       (char *)"--addr",
                  (char *)"127.0.0.1:3430", (char *)"--no-open", NULL};

  pid_t pid = 0;
  int rc = posix_spawn(&pid, exe.fileSystemRepresentation, &actions, NULL, argv, envp);
  posix_spawn_file_actions_destroy(&actions);
  for (NSUInteger i = 0; i < pairs.count; i++) {
    free(envp[i]);
  }
  free(envp);

  if (rc != 0) {
    self.statusLabel.text = [NSString stringWithFormat:@"posix_spawn 失败：%d\n日志：%@", rc, logPath];
    [self.spinner stopAnimating];
    return;
  }

  self.childPid = pid;
  self.statusLabel.text = [NSString stringWithFormat:@"magpie 已启动（pid %d）\n正在等 127.0.0.1:%@ …",
                                                     (int)pid, kMagpiePort];
  [self waitForServer:0];
}

#pragma mark - readiness

- (void)waitForServer:(NSInteger)attempt {
  if (self.ready) {
    return;
  }
  if (self.childPid > 0) {
    int st = 0;
    pid_t r = waitpid(self.childPid, &st, WNOHANG);
    if (r == self.childPid) {
      self.childPid = 0;
      self.statusLabel.text =
          [NSString stringWithFormat:@"magpie 退出了（status %d）。\n日志：\n%@", st,
                                     [self tailOfLog]];
      [self.spinner stopAnimating];
      return;
    }
  }

  NSString *url = [NSString stringWithFormat:@"http://%@:%@/", kMagpieHost, kMagpiePort];
  NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
  req.timeoutInterval = 1.0;
  req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;

  __weak typeof(self) weakSelf = self;
  [[NSURLSession.sharedSession dataTaskWithRequest:req
                                completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
                                  __strong typeof(weakSelf) self = weakSelf;
                                  if (!self) {
                                    return;
                                  }
                                  if (resp != nil) {
                                    dispatch_async(dispatch_get_main_queue(), ^{ [self showWebUI]; });
                                    return;
                                  }
                                  if (attempt >= 300) { // 约 2.5 分钟
                                    dispatch_async(dispatch_get_main_queue(), ^{
                                      [self.spinner stopAnimating];
                                      self.statusLabel.text = [NSString
                                          stringWithFormat:@"等不到页面：%@\n日志：\n%@",
                                                           err.localizedDescription, [self tailOfLog]];
                                    });
                                    return;
                                  }
                                  dispatch_after(
                                      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                                      dispatch_get_main_queue(),
                                      ^{ [self waitForServer:attempt + 1]; });
                                }] resume];
}

- (void)showWebUI {
  if (self.ready) {
    return;
  }
  self.ready = YES;
  [self.spinner stopAnimating];
  self.statusLabel.hidden = YES;
  self.webView.hidden = NO;

  NSString *url = [NSString stringWithFormat:@"http://%@:%@/?k=%@", kMagpieHost, kMagpiePort,
                                             kMagpieKey];
  [self.webView loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:url]]];
}

- (NSString *)tailOfLog {
  NSString *support = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                           NSUserDomainMask, YES) firstObject];
  NSString *log = [NSString stringWithContentsOfFile:[support stringByAppendingPathComponent:@"magpie.log"]
                                            encoding:NSUTF8StringEncoding
                                               error:NULL];
  if (log.length == 0) {
    return @"（空）";
  }
  NSArray<NSString *> *lines = [log componentsSeparatedByString:@"\n"];
  NSUInteger from = lines.count > 12 ? lines.count - 12 : 0;
  return [[lines subarrayWithRange:NSMakeRange(from, lines.count - from)]
      componentsJoinedByString:@"\n"];
}

#pragma mark - keep alive

- (void)startSilentAudio {
  NSError *err = nil;
  AVAudioSession *session = AVAudioSession.sharedInstance;
  [session setCategory:AVAudioSessionCategoryPlayback error:&err];
  [session setActive:YES error:&err];

  // 1 秒 8kHz 8bit 单声道静音 WAV
  const uint32_t rate = 8000;
  const uint32_t dataLen = rate;
  const uint16_t channels = 1;
  const uint16_t bits = 8;
  const uint32_t byteRate = rate * channels * bits / 8;
  const uint16_t align = channels * bits / 8;

  NSMutableData *wav = [NSMutableData data];
  uint32_t u32;
  uint16_t u16;
  [wav appendBytes:"RIFF" length:4];
  u32 = 36 + dataLen;
  [wav appendBytes:&u32 length:4];
  [wav appendBytes:"WAVEfmt " length:8];
  u32 = 16;
  [wav appendBytes:&u32 length:4];
  u16 = 1;
  [wav appendBytes:&u16 length:2];
  [wav appendBytes:&channels length:2];
  [wav appendBytes:&rate length:4];
  [wav appendBytes:&byteRate length:4];
  [wav appendBytes:&align length:2];
  [wav appendBytes:&bits length:2];
  [wav appendBytes:"data" length:4];
  [wav appendBytes:&dataLen length:4];
  unsigned char silence = 128; // 8-bit 无符号的静音是 0x80
  for (uint32_t i = 0; i < dataLen; i++) {
    [wav appendBytes:&silence length:1];
  }

  NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"magpie-silent.wav"];
  if (![wav writeToFile:path atomically:YES]) {
    return;
  }
  self.silentPlayer = [[AVAudioPlayer alloc] initWithContentsOfURL:[NSURL fileURLWithPath:path]
                                                            error:&err];
  self.silentPlayer.numberOfLoops = -1;
  self.silentPlayer.volume = 0.0f;
  [self.silentPlayer play];
}

@end

int main(int argc, char *argv[]) {
  @autoreleasepool {
    return UIApplicationMain(argc, argv, nil, NSStringFromClass([MagpieAppDelegate class]));
  }
}
