#pragma once
#import <UIKit/UIKit.h>

// The small part of the iOS 15 sheet API used by both React Native Screens hosts.
@interface RelaySheet : NSObject <UIViewControllerTransitioningDelegate>
+ (instancetype)attachTo:(UIViewController *)controller
                delegate:(id<UIAdaptivePresentationControllerDelegate>)delegate;
+ (instancetype)forController:(UIViewController *)controller;
@property(nonatomic, copy) void (^onChange)(NSInteger index);
@property(nonatomic) CGFloat contentHeight;
@property(nonatomic) BOOL expandsOnScroll;
@property(nonatomic, readonly) NSInteger selectedIndex;
- (void)configure:(NSArray<NSNumber *> *)fractions
          initial:(NSInteger)initial
            reset:(BOOL)reset
          grabber:(BOOL)grabber
           radius:(CGFloat)radius
         undimmed:(NSInteger)undimmed;
- (void)select:(NSInteger)index;
@end
