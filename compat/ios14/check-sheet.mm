#import "RelaySheet.h"

// Drive the actual presentation and pan handler with reproducible input.
// The simulator doesn't expose UIKit's touch injection APIs.
@interface RelaySheetPresentation : UIPresentationController
- (void)drag:(UIPanGestureRecognizer *)pan;
@end

@interface ProbePan : UIPanGestureRecognizer
@property(nonatomic) UIGestureRecognizerState phase;
@property(nonatomic) CGFloat delta;
@end
@implementation ProbePan
- (UIGestureRecognizerState)state { return self.phase; }
- (CGPoint)velocityInView:(UIView *)view { return CGPointZero; }
- (CGPoint)translationInView:(UIView *)view { return CGPointMake(0, self.delta); }
@end

@interface ProbeDelegate : NSObject <UIAdaptivePresentationControllerDelegate>
@property(nonatomic) BOOL locked;
@property(nonatomic) NSInteger denied;
@property(nonatomic) NSInteger dismissals;
@property(nonatomic, copy) void (^closed)(void);
@end
@implementation ProbeDelegate
- (BOOL)presentationControllerShouldDismiss:(UIPresentationController *)controller { return !self.locked; }
- (void)presentationControllerDidAttemptToDismiss:(UIPresentationController *)controller { self.denied++; }
- (void)presentationControllerDidDismiss:(UIPresentationController *)controller {
  self.dismissals++;
  if (self.closed) self.closed();
}
@end

static void panBy(RelaySheetPresentation *presentation, CGFloat change) {
  ProbePan *pan = [ProbePan new];
  pan.delta = change;
  pan.phase = UIGestureRecognizerStateBegan;
  [presentation drag:pan];
  pan.phase = UIGestureRecognizerStateChanged;
  [presentation drag:pan];
  pan.phase = UIGestureRecognizerStateEnded;
  [presentation drag:pan];
}

static BOOL sourceReceivesTouches(UIViewController *source) {
  UIWindow *window = source.view.window;
  CGPoint center = CGPointMake(CGRectGetMidX(window.bounds), CGRectGetMidY(window.bounds));
  UIView *hit = [window hitTest:center withEvent:nil];
  return !source.presentedViewController && [hit isDescendantOfView:source.view];
}

static void exerciseCloseButton(UIViewController *source, ProbeDelegate *delegate, void (^complete)(NSString *)) {
  UIViewController *content = [UIViewController new];
  UINavigationController *sheet = [[UINavigationController alloc] initWithRootViewController:content];
  RelaySheet *adapter = [RelaySheet attachTo:sheet delegate:delegate];
  [adapter configure:@[@1] initial:0 reset:YES grabber:YES radius:16 undimmed:-1];
  [source presentViewController:sheet animated:YES completion:^{
    if (source.presentedViewController != sheet || !sheet.view.window) return complete(@"FAIL reopen");
    // The stack dismisses from the presenter after React has already removed the content.
    [content.view removeFromSuperview];
    [source dismissViewControllerAnimated:YES completion:^{
      if (sheet.view.window || !sourceReceivesTouches(source) || delegate.dismissals != 1) {
        return complete(@"FAIL programmatic close or blocked presenter");
      }
      complete(@"PASS sheet drag, resize, fit, index, lock, dismissal, reopen, close button and hit testing");
    }];
  }];
}

extern "C" void exerciseRelaySheet(UIViewController *source, void (^complete)(NSString *)) {
  ProbeDelegate *delegate = [ProbeDelegate new];
  UIViewController *controller = [UIViewController new];
  controller.view.backgroundColor = UIColor.systemBackgroundColor;
  RelaySheet *adapter = [RelaySheet attachTo:controller delegate:delegate];
  if (![adapter respondsToSelector:@selector(animationControllerForPresentedController:presentingController:sourceController:)] ||
      ![adapter respondsToSelector:@selector(animationControllerForDismissedController:)]) {
    return complete(@"FAIL custom sheet relies on UIKit's default transition");
  }
  NSMutableArray<NSNumber *> *changes = [NSMutableArray array];
  adapter.onChange = ^(NSInteger index) { [changes addObject:@(index)]; };
  [adapter configure:@[@0.5, @1] initial:0 reset:YES grabber:YES radius:20 undimmed:-1];
  [source presentViewController:controller animated:YES completion:^{
    if (![controller.presentationController isKindOfClass:RelaySheetPresentation.class]) {
      return complete(@"FAIL custom presentation");
    }
    RelaySheetPresentation *sheet = (RelaySheetPresentation *)controller.presentationController;
    CGFloat maxHeight = sheet.containerView.bounds.size.height - sheet.containerView.safeAreaInsets.top - 8;
    CGFloat half = sheet.presentedView.frame.size.height;
    if (half < 100 || fabs(half - maxHeight * 0.5) > 2) {
      return complete([NSString stringWithFormat:@"FAIL initial height %.1f of %.1f", half, maxHeight]);
    }
    panBy(sheet, -half);
    if (adapter.selectedIndex != 1 || fabs(sheet.presentedView.frame.size.height - maxHeight) > 2) {
      return complete(@"FAIL expansion");
    }
    [adapter configure:@[@0.6, @1] initial:0 reset:NO grabber:YES radius:20 undimmed:-1];
    if (adapter.selectedIndex != 1) return complete(@"FAIL state lost on layout");
    panBy(sheet, maxHeight * 0.4);
    if (![changes isEqualToArray:@[@1, @0]] || fabs(sheet.presentedView.frame.size.height - maxHeight * 0.6) > 2) {
      return complete(@"FAIL inspector height or JS event order");
    }
    [adapter configure:@[@(-1)] initial:0 reset:YES grabber:YES radius:20 undimmed:-1];
    if (fabs(sheet.presentedView.frame.size.height - maxHeight) > 2) return complete(@"FAIL unmeasured content");
    adapter.contentHeight = 213;
    if (fabs(sheet.presentedView.frame.size.height - 213) > 2) return complete(@"FAIL fit to contents");
    adapter.contentHeight = maxHeight + 100;
    if (fabs(sheet.presentedView.frame.size.height - maxHeight) > 2) return complete(@"FAIL maximum content height");
    [adapter configure:@[@0.6, @1] initial:-1 reset:YES grabber:YES radius:20 undimmed:-2];
    if (adapter.selectedIndex != 1) return complete(@"FAIL last detent");
    [adapter configure:@[@0.6, @1] initial:2 reset:YES grabber:YES radius:20 undimmed:-1];
    if (adapter.selectedIndex != 0 || changes.count != 2) return complete(@"FAIL invalid index fallback");
    delegate.locked = YES;
    panBy(sheet, maxHeight);
    if (delegate.denied != 1 || !controller.presentingViewController || adapter.selectedIndex != 0 ||
        fabs(sheet.presentedView.frame.size.height - maxHeight * 0.6) > 2) {
      return complete(@"FAIL locked sheet dismissal");
    }
    delegate.locked = NO;
    __weak ProbeDelegate *weakDelegate = delegate;
    delegate.closed = ^{
      ProbeDelegate *owner = weakDelegate;
      owner.closed = nil;
      if (controller.view.window || !sourceReceivesTouches(source) || owner.dismissals != 1) {
        return complete(@"FAIL gesture dismissal or blocked presenter");
      }
      exerciseCloseButton(source, owner, complete);
    };
    panBy(sheet, maxHeight);
  }];
}
