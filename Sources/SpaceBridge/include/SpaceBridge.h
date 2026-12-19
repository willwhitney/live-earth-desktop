#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// The bridge is optional. A missing or incompatible system service returns nil.
@interface LESpaceClient : NSObject
+ (nullable LESpaceClient *)connect;
@property(nonatomic, readonly) NSArray *managedDisplays;
- (nullable NSURL *)imageForSpace:(NSString *)space displayID:(uint32_t)displayID
    NS_SWIFT_NAME(image(for:displayID:));
- (BOOL)applyImage:(NSURL *)image toSpace:(NSString *)space displayID:(uint32_t)displayID
    NS_SWIFT_NAME(apply(_:to:displayID:));
@end

NS_ASSUME_NONNULL_END
