#import "NAHDTrap.h"
#import <CoreAudio/CoreAudio.h>

NSException *NAHDTrap(void (^block)(void)) {
    @try {
        block();
        return nil;
    } @catch (NSException *e) {
        return e;
    }
}

// The private methods, declared so ARC knows the init family's ownership.
@protocol NAHDAssessment
- (instancetype)initWithAllowedSystemItems:(NSArray *)systemItems allowedBundleIdentifiers:(NSArray *)bundleIDs;
- (void)activateWithConfiguration:(id)configuration completionHandler:(void (^)(NSError *))completion;
- (void)invalidate;
@end

NSArray *NAHDAssessment(NSArray *systemItems, NSArray *bundleIDs) {
    Class configuration = NSClassFromString(@"MBAssessmentModeConfiguration");
    Class assertion = NSClassFromString(@"MBAssessmentModeAssertion");
    if (![configuration instancesRespondToSelector:@selector(initWithAllowedSystemItems:allowedBundleIdentifiers:)]
        || ![assertion instancesRespondToSelector:@selector(activateWithConfiguration:completionHandler:)]
        || ![assertion instancesRespondToSelector:@selector(invalidate)]) {
        return nil;
    }
    @try {
        id made = [(id<NAHDAssessment>)[configuration alloc] initWithAllowedSystemItems:systemItems allowedBundleIdentifiers:bundleIDs];
        id instance = [assertion new];
        return made && instance ? @[made, instance] : nil;
    } @catch (NSException *e) {
        return nil;
    }
}

void NAHDActivate(id assertion, id configuration, void (^completion)(NSError *)) {
    [(id<NAHDAssessment>)assertion activateWithConfiguration:configuration completionHandler:completion];
}

int NAHDAudioListen(unsigned int object, BOOL listen, void (^changed)(void)) {
    static AudioObjectPropertyListenerBlock listener;
    if (!listener) {
        listener = ^(UInt32 count, const AudioObjectPropertyAddress *addresses) { changed(); };
    }
    // Every selector at global scope, as the 27.3 probe heard IsRunning change (2026-11-25).
    AudioObjectPropertyAddress any = {kAudioObjectPropertySelectorWildcard, kAudioObjectPropertyScopeGlobal,
                                      kAudioObjectPropertyElementMain};
    return listen ? AudioObjectAddPropertyListenerBlock(object, &any, dispatch_get_main_queue(), listener)
                  : AudioObjectRemovePropertyListenerBlock(object, &any, dispatch_get_main_queue(), listener);
}
