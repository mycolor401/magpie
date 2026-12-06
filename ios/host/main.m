// magpie iOS 前端壳
//
// 这是个纯前端：不 spawn 任何东西。后端（magpie 网关 + bun）由 launchd 的
// daemon 提供，壳只等 127.0.0.1:3430 起来，然后把页面全屏装进 WKWebView。
//
// 为什么不再 spawn：Dopamine 环境下 app 进程（即使带 no-sandbox）exec 二进制
// 一律 EPERM，三次对照实验都失败；只有 launchd 启动的进程能 exec。
//
// 编译：xcrun -sdk iphoneos clang -arch arm64 -target arm64-apple-ios15.0 -fobjc-arc

#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>

static NSString *const kMagpieHost = @"127.0.0.1";
static NSString *const kMagpiePort = @"3430";
static NSString *const kMagpieKey = @"magpie-ios-gateway";

@interface MagpieAppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic) BOOL ready;
@end

@implementation MagpieAppDelegate

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
  self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
  self.window.backgroundColor = [UIColor blackColor];

  UIViewController *root = [[UIViewController alloc] init];
  root.view.backgroundColor = [UIColor colorWithRed:0.05f green:0.05f blue:0.06f alpha:1.0f];
  root.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  self.window.rootViewController = root;

  WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
  cfg.allowsInlineMediaPlayback = YES;
  self.webView = [[WKWebView alloc] initWithFrame:root.view.bounds configuration:cfg];
  self.webView.autoresizingMask =
      UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  self.webView.hidden = YES;
  self.webView.opaque = YES;
  self.webView.backgroundColor = root.view.backgroundColor;
  // 默认 automatic 会按安全区加内容 inset，底部会露出背景（看起来是黑条）
  self.webView.scrollView.contentInsetAdjustmentBehavior =
      UIScrollViewContentInsetAdjustmentNever;
  [root.view addSubview:self.webView];

  self.statusLabel = [[UILabel alloc] initWithFrame:CGRectInset(root.view.bounds, 32, 32)];
  self.statusLabel.autoresizingMask =
      UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  self.statusLabel.numberOfLines = 0;
  self.statusLabel.textAlignment = NSTextAlignmentCenter;
  self.statusLabel.textColor = [UIColor colorWithWhite:0.85f alpha:1.0f];
  self.statusLabel.font = [UIFont monospacedSystemFontOfSize:12
                                                      weight:UIFontWeightRegular];
  self.statusLabel.text = @"magpie\n正在连接本地网关…";
  [root.view addSubview:self.statusLabel];

  self.spinner = [[UIActivityIndicatorView alloc]
      initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
  self.spinner.center = CGPointMake(root.view.bounds.size.width / 2.0f,
                                    root.view.bounds.size.height / 2.0f + 60.0f);
  self.spinner.autoresizingMask = UIViewAutoresizingFlexibleTopMargin |
                                  UIViewAutoresizingFlexibleBottomMargin |
                                  UIViewAutoresizingFlexibleLeftMargin |
                                  UIViewAutoresizingFlexibleRightMargin;
  self.spinner.color = [UIColor colorWithWhite:0.7f alpha:1.0f];
  [self.spinner startAnimating];
  [root.view addSubview:self.spinner];

  [self.window makeKeyAndVisible];
  [UIApplication sharedApplication].idleTimerDisabled = YES;

  [self waitForServer:0];
  return YES;
}

- (void)applicationDidBecomeActive:(UIApplication *)application {
  self.window.frame = UIScreen.mainScreen.bounds;
  UIViewController *root = self.window.rootViewController;
  root.view.frame = self.window.bounds;
  self.webView.frame = root.view.bounds;
  self.statusLabel.frame = CGRectInset(root.view.bounds, 32, 32);
  self.spinner.center = CGPointMake(root.view.bounds.size.width / 2.0f,
                                    root.view.bounds.size.height / 2.0f + 60.0f);
  if (!self.ready) {
    [self waitForServer:0];
  }
}

#pragma mark - 等 daemon

- (void)waitForServer:(NSInteger)attempt {
  if (self.ready) {
    return;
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
            if (attempt >= 20) { // 约 20 秒
              dispatch_async(dispatch_get_main_queue(), ^{
                [owner.spinner stopAnimating];
                owner.statusLabel.text =
                    @"连不上本地网关 127.0.0.1:3430。\n\n"
                     "后端 daemon 没在跑。可以先重新安装本插件（Sileo 里重装即可\n"
                     "自动拉起），或在终端里看日志：\n"
                     "/var/mobile/Documents/magpie.log";
              });
              return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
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
  self.webView.frame = self.window.rootViewController.view.bounds;

  NSString *url =
      [NSString stringWithFormat:@"http://%@:%@/?k=%@", kMagpieHost, kMagpiePort, kMagpieKey];
  [self.webView loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:url]]];
}

@end

int main(int argc, char *argv[]) {
  @autoreleasepool {
    return UIApplicationMain(argc, argv, NULL, NSStringFromClass([MagpieAppDelegate class]));
  }
}
