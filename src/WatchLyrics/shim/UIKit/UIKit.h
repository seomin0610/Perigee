// Perigee Lyrics' RL.h only names these UIKit types; the iOS SDK's UIKit marks them unavailable on watchOS
#import <Foundation/Foundation.h>
@interface UIView : NSObject
@end
@interface UIScrollView : UIView
@end
@class UIImage, UIColor, UIViewController, CALayer;
#define NSLinkAttributeName @"NSLink"
