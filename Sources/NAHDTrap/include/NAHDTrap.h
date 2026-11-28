#import <Foundation/Foundation.h>

// Not NS_NOESCAPE: Swift's escape verification aborted the app here on macOS 27.
NSException * _Nullable NAHDTrap(void (^ _Nonnull block)(void));

/// MenuBarClientCore's assessment configuration and assertion, as [configuration, assertion], owned under ARC's
/// rules: built from Swift with perform(alloc/init), neither was ever freed (the audit, 2026-11-25). nil when a
/// class or method is missing, or building throws, so a changed macOS leaves icons shown instead of crashing.
NSArray * _Nullable NAHDAssessment(NSArray * _Nonnull systemItems, NSArray * _Nonnull bundleIDs);

/// Sends activateWithConfiguration:completionHandler:. Call it inside NAHDTrap.
void NAHDActivate(id _Nonnull assertion, id _Nonnull configuration, void (^ _Nonnull completion)(NSError * _Nullable));

/// Listens to every property of a CoreAudio object (`listen`), or stops (`!listen`), on the main queue, calling
/// `changed`. One block made here serves every object: CoreAudio removes a listener by its block, Swift passed a new
/// copy each call, and a removed listener kept firing (the review, 2026-11-25). The first `changed` given is kept.
int NAHDAudioListen(unsigned int object, BOOL listen, void (^ _Nonnull changed)(void));
