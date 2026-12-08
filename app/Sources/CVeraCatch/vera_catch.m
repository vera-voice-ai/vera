#import "vera_catch.h"

NSString *_Nullable vera_catch(NS_NOESCAPE void (^block)(void)) {
  @try {
    block();
    return nil;
  } @catch (NSException *e) {
    return [NSString stringWithFormat:@"%@: %@", e.name, e.reason ?: @""];
  }
}
