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
// magpie 要求 MAGPIE_WEB_KEY 至少 16 个字符，短了它会直接退出：
//   magpie: MAGPIE_WEB_KEY is N characters; it needs at least 16
static NSString *const kMagpieKey = @"magpie-ios-gateway";

#pragma mark - 容器 view

// root.view 用它：每次 bounds 变化都在 layoutSubviews 里重新摆，
// 避免在 didFinishLaunching 那一刻算出的 frame 不跟窗口走（启动时底部黑条的根源）。
@interface MagpieContainerView : UIView
@property (nonatomic, weak) UIView *fillView;   // 铺满：webView
@property (nonatomic, weak) UIView *insetView;  // 留边：状态文字
@property (nonatomic, weak) UIView *centerView; // 居中：转圈
@property (nonatomic) CGFloat centerOffset;
@end

@implementation MagpieContainerView

- (void)layoutSubviews {
  [super layoutSubviews];
  CGRect bounds = self.bounds;
  if (self.fillView) {
    self.fillView.frame = bounds;
  }
  if (self.insetView) {
    self.insetView.frame = CGRectInset(bounds, 32, 32);
  }
  if (self.centerView) {
    self.centerView.center = CGPointMake(CGRectGetMidX(bounds),
                                         CGRectGetMidY(bounds) + self.centerOffset);
  }
}

@end

#pragma mark - app

@interface MagpieAppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) MagpieContainerView *container;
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
  // 窗口先按屏幕尺寸建好，避免用 launch 瞬间的旧尺寸
  self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
  self.window.backgroundColor = [UIColor blackColor];

  self.container = [[MagpieContainerView alloc] initWithFrame:self.window.bounds];
  self.container.autoresizingMask =
      UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  self.container.backgroundColor = [UIColor colorWithRed:0.05f green:0.05f blue:0.06f alpha:1.0f];

  UIViewController *root = [[UIViewController alloc] init];
  root.view = self.container;
  self.window.rootViewController = root;

  WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
  cfg.allowsInlineMediaPlayback = YES;
  self.webView = [[WKWebView alloc] initWithFrame:self.container.bounds configuration:cfg];
  self.webView.autoresizingMask =
      UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  self.webView.hidden = YES;
  self.webView.opaque = YES;
  self.webView.backgroundColor = self.container.backgroundColor;
  // 关键：默认的 automatic 会按安全区调整内容 inset，底部会露出背景（看起来是黑条）
  self.webView.scrollView.contentInsetAdjustmentBehavior =
      UIScrollViewContentInsetAdjustmentNever;

  self.statusLabel = [[UILabel alloc] initWithFrame:CGRectInset(self.container.bounds, 32, 32)];
  self.statusLabel.autoresizingMask =
      UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  self.statusLabel.numberOfLines = 0;
  self.statusLabel.textAlignment = NSTextAlignmentCenter;
  self.statusLabel.textColor = [UIColor colorWithWhite:0.85f alpha:1.0f];
  self.statusLabel.font = [UIFont monospacedSystemFontOfSize:12
                                                      weight:UIFontWeightRegular];
  self.statusLabel.text = @"magpie\n正在启动网关…";

  self.spinner = [[UIActivityIndicatorView alloc]
      initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
  self.spinner.color = [UIColor colorWithWhite:0.7f alpha:1.0f];
  self.spinner.center = CGPointMake(CGRectGetMidX(self.container.bounds),
                                    CGRectGetMidY(self.container.bounds) + 60.0f);
  [self.spinner startAnimating];

  [self.container addSubview:self.webView];
  [self.container addSubview:self.statusLabel];
  [self.container addSubview:self.spinner];
  self.container.fillView = self.webView;
  self.container.insetView = self.statusLabel;
  self.container.centerView = self.spinner;
  self.container.centerOffset = 60.0f;

  [self.window makeKeyAndVisible];
  [self.container setNeedsLayout];
  [self.container layoutIfNeeded];

  // 当网关用，别让屏幕自己睡
  [UIApplication sharedApplication].idleTimerDisabled = YES;

  // 后台保活：静音音频（Info.plist 里 UIBackgroundModes = audio）
  [self startSilentAudio];

  [self startMagpie];
  return YES;
}

- (void)applicationDidBecomeActive:(UIApplication *)application {
  // 回前台重新摆一次（分屏/旋转/系统改过尺寸都吃这一步）
  self.window.frame = UIScreen.mainScreen.bounds;
  self.container.frame = self.window.bounds;
  [self.container setNeedsLayout];
  [self.container layoutIfNeeded];
}

- (void)applicationDidEnterBackground:(UIApplication *)application {
  if (self.childPid > 0) {
    int status = 0;
    if (waitpid(self.childPid, &status, WNOHANG) == self.childPid) {
      self.childPid = 0;
      self.ready = NO;
    }
  }
}

- (void)applicationWillEnterForeground:(UIApplication *)application {
  if (self.childPid == 0) {
    self.ready = NO;
    self.webView.hidden = YES;
    self.statusLabel.hidden = NO;
    [self.spinner startAnimating];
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
  [env enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
    [pairs addObject:[NSString stringWithFormat:@"%@=%@", key, value]];
  }];

  char **envp = (char **)calloc(pairs.count + 1, sizeof(char *));
  for (NSUInteger i = 0; i < pairs.count; i++) {
    envp[i] = strdup(pairs[i].UTF8String);
  }
  envp[pairs.count] = NULL;

  char *argv[] = {(char *)"magpie",   (char *)"web",        (char *)"--addr",
                  (char *)"127.0.0.1:3430", (char *)"--no-open", NULL};

  pid_t pid = 0;
  int rc = posix_spawn(&pid, exe.fileSystemRepresentation, &actions, NULL, argv, envp);
  posix_spawn_file_actions_destroy(&actions);
  for (NSUInteger i = 0; i < pairs.count; i++) {
    free(envp[i]);
  }
  free(envp);

  if (rc != 0) {
    self.statusLabel.text =
        [NSString stringWithFormat:@"posix_spawn 失败：%d\n日志：%@", rc, logPath];
    [self.spinner stopAnimating];
    return;
  }

  self.childPid = pid;
  self.statusLabel.text =
      [NSString stringWithFormat:@"magpie 已启动（pid %d）\n正在等 127.0.0.1:%@ …", (int)pid,
                                 kMagpiePort];
  [self waitForServer:0];
}

#pragma mark - readiness

- (void)waitForServer:(NSInteger)attempt {
  if (self.ready) {
    return;
  }
  if (self.childPid > 0) {
    int status = 0;
    if (waitpid(self.childPid, &status, WNOHANG) == self.childPid) {
      self.childPid = 0;
      self.statusLabel.text = [NSString
          stringWithFormat:@"magpie 退出了（status %d）。\n日志：\n%@", status, [self tailOfLog]];
      [self.spinner stopAnimating];
      return;
    }
  }

  NSString *url = [NSString stringWithFormat:@"http://%@:%@/", kMagpieHost, kMagpiePort];
  NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
  req.timeoutInterval = 1.0;
  req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;

  __weak MagpieAppDelegate *weakSelf = self;
  [[NSURLSession.sharedSession
        dataTaskWithRequest:req
          completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            MagpieAppDelegate *owner = weakSelf;
            if (owner == nil) {
              return;
            }
            if (response != nil) {
              dispatch_async(dispatch_get_main_queue(), ^{ [owner showWebUI]; });
              return;
            }
            if (attempt >= 300) { // 约 2.5 分钟
              NSString *reason = error.localizedDescription ?: @"timeout";
              dispatch_async(dispatch_get_main_queue(), ^{
                [owner.spinner stopAnimating];
                owner.statusLabel.text = [NSString
                    stringWithFormat:@"等不到页面：%@\n日志：\n%@", reason, [owner tailOfLog]];
              });
              return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                             [owner waitForServer:attempt + 1];
                           });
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

  // 再摆一次，确保页面是在满屏尺寸下渲染的
  self.webView.frame = self.container.bounds;

  NSString *url =
      [NSString stringWithFormat:@"http://%@:%@/?k=%@", kMagpieHost, kMagpiePort, kMagpieKey];
  [self.webView loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:url]]];
}

- (NSString *)tailOfLog {
  NSString *support = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                           NSUserDomainMask, YES) firstObject];
  NSString *path = [support stringByAppendingPathComponent:@"magpie.log"];
  NSString *log = [NSString stringWithContentsOfFile:path
                                            encoding:NSUTF8StringEncoding
                                               error:NULL];
  if (log.length == 0) {
    return @"（空）";
  }
  NSArray<NSString *> *lines = [log componentsSeparatedByString:@"\n"];
  NSUInteger from = lines.count > 12 ? lines.count - 12 : 0;
  NSArray<NSString *> *tail = [lines subarrayWithRange:NSMakeRange(from, lines.count - from)];
  return [tail componentsJoinedByString:@"\n"];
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
  uint32_t u32 = 0;
  uint16_t u16 = 0;

  [wav appendBytes:"RIFF" length:4];
  u32 = 36 + dataLen;
  [wav appendBytes:&u32 length:4];
  [wav appendBytes:"WAVEfmt " length:8];
  u32 = 16;
  [wav appendBytes:&u32 length:4];
  u16 = 1; // PCM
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
    return UIApplicationMain(argc, argv, NULL, NSStringFromClass([MagpieAppDelegate class]));
  }
}
