// AVFoundation reports some misuse by raising an Objective-C exception (for example installTap on an input whose
// format changed under it); Swift cannot catch those and the app aborts. This runs a block and hands such an
// exception back as text, nil when the block finished.
#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
NSString *_Nullable vera_catch(NS_NOESCAPE void (^block)(void));
NS_ASSUME_NONNULL_END
