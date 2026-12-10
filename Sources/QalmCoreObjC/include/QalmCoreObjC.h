#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Parses a Spotlight metadata query string. Returns nil instead of raising when the string is
/// not valid metadata query syntax (`+[NSPredicate predicateFromMetadataQueryString:]` throws an
/// NSInternalInconsistencyException on a syntax error, which Swift cannot catch).
NSPredicate * _Nullable QalmMetadataPredicateFromString(NSString *string);

/// Sets the predicate on `query` and starts it. Returns NO if the query refused to start or
/// raised an Objective-C exception while doing so.
BOOL QalmMetadataQueryStart(NSMetadataQuery *query, NSPredicate *predicate);

/// True when this process is a test run (QALM_HEADLESS set, or a test runner such as xctest or
/// swiftpm-testing-helper). Decided once, when the image loads; then every NSWindow is kept off
/// the real screen (alpha 0 and click-through in the window server, its AppKit state intact) and
/// the app never activates. Always NO in the app.
BOOL QalmHeadlessIsActive(void);

NS_ASSUME_NONNULL_END
