#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Parses a Spotlight metadata query string. Returns nil instead of raising when the string is
/// not valid metadata query syntax (`+[NSPredicate predicateFromMetadataQueryString:]` throws an
/// NSInternalInconsistencyException on a syntax error, which Swift cannot catch).
NSPredicate * _Nullable AvionicsMetadataPredicateFromString(NSString *string);

/// Sets the predicate on `query` and starts it. Returns NO if the query refused to start or
/// raised an Objective-C exception while doing so.
BOOL AvionicsMetadataQueryStart(NSMetadataQuery *query, NSPredicate *predicate);

NS_ASSUME_NONNULL_END
