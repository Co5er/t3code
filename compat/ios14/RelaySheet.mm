#import "RelaySheet.h"
#import <objc/runtime.h>

@interface RelaySheetPresentation : UIPresentationController <UIGestureRecognizerDelegate>
@property(nonatomic, strong) RelaySheet *sheet;
@property(nonatomic, strong) UIView *backdrop;
@property(nonatomic, strong) CALayer *handle;
@property(nonatomic, strong) UIPanGestureRecognizer *pan;
@property(nonatomic, weak) UIScrollView *scroll;
@property(nonatomic) CGFloat dragStart;
@property(nonatomic) CGFloat dragHeight;
@property(nonatomic) BOOL relayClosing;
- (void)refresh;
@end

@interface RelaySheet ()
@property(nonatomic, weak) id<UIAdaptivePresentationControllerDelegate> delegate;
@property(nonatomic, weak) RelaySheetPresentation *presentation;
@property(nonatomic, copy) NSArray<NSNumber *> *heights;
@property(nonatomic) NSInteger selectedIndex;
@property(nonatomic) NSInteger undimmed;
@property(nonatomic) CGFloat radius;
@property(nonatomic) BOOL grabber;
@end

// UIKit's default transition for a custom presentation is not a sheet animator.
// Own completion even when a stack update unmounts the React content mid-flight.
@interface RelaySheetTransition : NSObject <UIViewControllerAnimatedTransitioning>
@property(nonatomic) BOOL opening;
@end

@implementation RelaySheetTransition
- (NSTimeInterval)transitionDuration:(id<UIViewControllerContextTransitioning>)context {
  if (!context.isAnimated || UIAccessibilityIsReduceMotionEnabled()) return 0;
  return self.opening ? 0.28 : 0.22;
}

- (void)animateTransition:(id<UIViewControllerContextTransitioning>)context {
  UIView *view = [context viewForKey:self.opening ? UITransitionContextToViewKey : UITransitionContextFromViewKey];
  UIView *container = context.containerView;
  if (self.opening) {
    UIViewController *controller = [context viewControllerForKey:UITransitionContextToViewControllerKey];
    view.frame = controller.presentationController.frameOfPresentedViewInContainerView;
    [container addSubview:view];
  }
  CGPoint visible = view.center;
  CGPoint hidden = CGPointMake(visible.x, CGRectGetMaxY(container.bounds) + CGRectGetHeight(view.bounds) / 2);
  if (self.opening) view.center = hidden;
  [UIView animateWithDuration:[self transitionDuration:context] delay:0
                      options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut
                   animations:^{ view.center = self.opening ? visible : hidden; }
                   completion:^(BOOL finished) {
    BOOL cancelled = context.transitionWasCancelled;
    BOOL removed = self.opening ? cancelled : !cancelled;
    if (removed) [view removeFromSuperview];
    view.center = visible;
    [context completeTransition:!cancelled];
  }];
}
@end

@implementation RelaySheet

static char relaySheetKey;

+ (instancetype)forController:(UIViewController *)controller {
  return objc_getAssociatedObject(controller, &relaySheetKey);
}

+ (instancetype)attachTo:(UIViewController *)controller
                delegate:(id<UIAdaptivePresentationControllerDelegate>)delegate {
  RelaySheet *sheet = [self forController:controller];
  if (!sheet) {
    sheet = [RelaySheet new];
    sheet.heights = @[@1];
    sheet.undimmed = -1;
    sheet.radius = 16;
    sheet.selectedIndex = -1;
    objc_setAssociatedObject(controller, &relaySheetKey, sheet, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  sheet.delegate = delegate;
  controller.transitioningDelegate = sheet;
  controller.modalPresentationStyle = UIModalPresentationCustom;
  return sheet;
}

- (id<UIViewControllerAnimatedTransitioning>)animationControllerForPresentedController:(UIViewController *)presented
                                                                  presentingController:(UIViewController *)presenting
                                                                      sourceController:(UIViewController *)source {
  RelaySheetTransition *transition = [RelaySheetTransition new];
  transition.opening = YES;
  return transition;
}

- (id<UIViewControllerAnimatedTransitioning>)animationControllerForDismissedController:(UIViewController *)dismissed {
  return [RelaySheetTransition new];
}

- (UIPresentationController *)presentationControllerForPresentedViewController:(UIViewController *)presented
                                                    presentingViewController:(UIViewController *)presenting
                                                        sourceViewController:(UIViewController *)source {
  RelaySheetPresentation *presentation = [[RelaySheetPresentation alloc]
      initWithPresentedViewController:presented presentingViewController:presenting];
  presentation.sheet = self;
  presentation.delegate = self.delegate;
  self.presentation = presentation;
  return presentation;
}

- (void)configure:(NSArray<NSNumber *> *)fractions
          initial:(NSInteger)initial
            reset:(BOOL)reset
          grabber:(BOOL)grabber
           radius:(CGFloat)radius
         undimmed:(NSInteger)undimmed {
  CGFloat previous = -1;
  for (NSNumber *fraction in fractions) {
    if (fractions.count == 1 && fraction.doubleValue == -1) break;
    if (!(fraction.doubleValue >= 0 && fraction.doubleValue > previous && fraction.doubleValue <= 1)) {
      fractions = nil;
      break;
    }
    previous = fraction.doubleValue;
  }
  self.heights = fractions.count ? fractions : @[@1];
  NSInteger last = (NSInteger)self.heights.count - 1;
  if (reset || self.selectedIndex < 0) {
    self.selectedIndex = initial == -1 ? last : (initial >= 0 && initial <= last ? initial : 0);
  }
  self.selectedIndex = MIN(self.selectedIndex, last);
  self.undimmed = undimmed == -2 ? last : (undimmed >= 0 && undimmed <= last ? undimmed : -1);
  self.radius = radius < 0 ? 16 : radius;
  self.grabber = grabber;
  [self.presentation refresh];
}

- (void)setContentHeight:(CGFloat)height {
  if (_contentHeight == height) return;
  _contentHeight = height;
  [self.presentation refresh];
}

- (void)select:(NSInteger)index {
  if (index < 0 || index >= (NSInteger)self.heights.count) return;
  BOOL changed = self.selectedIndex != index;
  self.selectedIndex = index;
  self.presentation.dragHeight = 0;
  [UIView animateWithDuration:UIAccessibilityIsReduceMotionEnabled() ? 0 : 0.24
                        delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut
                   animations:^{ [self.presentation refresh]; } completion:nil];
  if (changed && self.onChange) self.onChange(index);
}
@end

@implementation RelaySheetPresentation

- (CGFloat)heightForIndex:(NSInteger)index {
  UIView *container = self.containerView;
  CGFloat limit = MAX(0, CGRectGetHeight(container.bounds) - container.safeAreaInsets.top - 8);
  CGFloat fraction = self.sheet.heights[MAX(0, index)].doubleValue;
  if (fraction < 0) return self.sheet.contentHeight > 0 ? MIN(self.sheet.contentHeight, limit) : limit;
  return round(limit * fraction);
}

- (CGRect)frameOfPresentedViewInContainerView {
  CGRect bounds = self.containerView.bounds;
  CGFloat height = self.dragHeight > 0 ? self.dragHeight : [self heightForIndex:self.sheet.selectedIndex];
  CGFloat width = MIN(CGRectGetWidth(bounds), 640);
  return CGRectMake(CGRectGetMidX(bounds) - width / 2, CGRectGetMaxY(bounds) - height, width, height);
}

- (void)refresh {
  if (!self.containerView || self.relayClosing) return;
  self.presentedView.frame = self.frameOfPresentedViewInContainerView;
  self.presentedView.layer.cornerRadius = self.sheet.radius;
  self.presentedView.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
  self.presentedView.clipsToBounds = YES;
  self.backdrop.frame = self.containerView.bounds;
  self.backdrop.alpha = self.sheet.selectedIndex > self.sheet.undimmed ? 1 : 0;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  self.handle.hidden = !self.sheet.grabber;
  self.handle.backgroundColor = [UIColor.tertiaryLabelColor resolvedColorWithTraitCollection:self.presentedView.traitCollection].CGColor;
  self.handle.frame = CGRectMake(CGRectGetMidX(self.presentedView.bounds) - 18, 6, 36, 5);
  [CATransaction commit];
}

- (void)containerViewWillLayoutSubviews {
  [super containerViewWillLayoutSubviews];
  [self refresh];
}

- (void)presentationTransitionWillBegin {
  [super presentationTransitionWillBegin];
  self.relayClosing = NO;
  self.backdrop = [UIView new];
  self.backdrop.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
  [self.backdrop addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(requestDismiss)]];
  [self.containerView insertSubview:self.backdrop atIndex:0];
  self.handle = [CALayer layer];
  self.handle.zPosition = 100;
  self.handle.cornerRadius = 2.5;
  [self.presentedView.layer addSublayer:self.handle];
  self.pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)];
  self.pan.delegate = self;
  [self.presentedView addGestureRecognizer:self.pan];
  [self refresh];
}

- (void)removeSheetChrome {
  [self.pan.view removeGestureRecognizer:self.pan];
  [self.handle removeFromSuperlayer];
  [self.backdrop removeFromSuperview];
  self.pan = nil;
  self.handle = nil;
  self.backdrop = nil;
  self.scroll = nil;
  self.dragHeight = 0;
}

- (void)presentationTransitionDidEnd:(BOOL)completed {
  [super presentationTransitionDidEnd:completed];
  if (!completed) [self removeSheetChrome];
}

- (void)dismissalTransitionWillBegin {
  self.relayClosing = YES;
  [super dismissalTransitionWillBegin];
  self.backdrop.userInteractionEnabled = NO;
  if (![self.presentedViewController.transitionCoordinator animateAlongsideTransition:
      ^(id<UIViewControllerTransitionCoordinatorContext> context) { self.backdrop.alpha = 0; } completion:nil]) {
    self.backdrop.alpha = 0;
  }
}

- (void)dismissalTransitionDidEnd:(BOOL)completed {
  [super dismissalTransitionDidEnd:completed];
  if (completed) {
    [self removeSheetChrome];
  } else {
    self.relayClosing = NO;
    self.backdrop.userInteractionEnabled = YES;
    self.dragHeight = 0;
    [self refresh];
  }
}

- (void)requestDismiss {
  UIViewController *controller = self.presentedViewController;
  if (self.relayClosing || controller.isBeingDismissed || controller.isBeingPresented ||
      !controller.presentingViewController || controller.presentedViewController) return;
  id<UIAdaptivePresentationControllerDelegate> delegate = self.delegate;
  if (self.presentedViewController.modalInPresentation ||
      ([delegate respondsToSelector:@selector(presentationControllerShouldDismiss:)] &&
       ![delegate presentationControllerShouldDismiss:self])) {
    [self.sheet select:self.sheet.selectedIndex];
    if ([delegate respondsToSelector:@selector(presentationControllerDidAttemptToDismiss:)])
      [delegate presentationControllerDidAttemptToDismiss:self];
    return;
  }
  self.relayClosing = YES;
  if ([delegate respondsToSelector:@selector(presentationControllerWillDismiss:)])
    [delegate presentationControllerWillDismiss:self];
  [controller dismissViewControllerAnimated:YES completion:^{
    if (!controller.presentingViewController && [delegate respondsToSelector:@selector(presentationControllerDidDismiss:)])
      [delegate presentationControllerDidDismiss:self];
  }];
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer {
  if (self.relayClosing || self.presentedViewController.isBeingPresented) return NO;
  CGPoint velocity = [(UIPanGestureRecognizer *)recognizer velocityInView:self.containerView];
  if (fabs(velocity.y) <= fabs(velocity.x)) return NO;
  CGPoint position = [recognizer locationInView:self.presentedView];
  self.scroll = nil;
  if (position.y > 40) {
    UIView *hit = [self.presentedView hitTest:position withEvent:nil];
    for (UIView *view = hit; view && view != self.presentedView; view = view.superview) {
      if (![view isKindOfClass:UIScrollView.class]) continue;
      UIScrollView *scroll = (UIScrollView *)view;
      if (scroll.contentOffset.y > -scroll.adjustedContentInset.top + 1) return NO;
      if (velocity.y < 0 && (!self.sheet.expandsOnScroll ||
          self.sheet.selectedIndex + 1 >= (NSInteger)self.sheet.heights.count)) return NO;
      self.scroll = scroll;
      break;
    }
  }
  return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
  return self.scroll && other == self.scroll.panGestureRecognizer;
}

- (void)drag:(UIPanGestureRecognizer *)gesture {
  if (self.relayClosing) return;
  if (gesture.state == UIGestureRecognizerStateBegan) {
    self.dragStart = CGRectGetHeight(self.presentedView.frame);
  }
  if (gesture.state == UIGestureRecognizerStateChanged) {
    if (self.scroll) self.scroll.contentOffset = CGPointMake(self.scroll.contentOffset.x, -self.scroll.adjustedContentInset.top);
    CGFloat desired = self.dragStart - [gesture translationInView:self.containerView].y;
    self.dragHeight = MAX(1, MIN([self heightForIndex:(NSInteger)self.sheet.heights.count - 1], desired));
    [self refresh];
  } else if (gesture.state == UIGestureRecognizerStateEnded) {
    CGFloat projected = CGRectGetHeight(self.presentedView.frame) - [gesture velocityInView:self.containerView].y * 0.14;
    if (projected < [self heightForIndex:0] * 0.65) {
      [self requestDismiss];
      return;
    }
    NSInteger closest = 0;
    for (NSInteger i = 1; i < (NSInteger)self.sheet.heights.count; i++) {
      if (fabs(projected - [self heightForIndex:i]) < fabs(projected - [self heightForIndex:closest])) closest = i;
    }
    [self.sheet select:closest];
  } else if (gesture.state == UIGestureRecognizerStateCancelled || gesture.state == UIGestureRecognizerStateFailed) {
    [self.sheet select:self.sheet.selectedIndex];
  }
}
@end
