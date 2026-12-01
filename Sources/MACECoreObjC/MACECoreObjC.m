#import "MACECoreObjC.h"

NSPredicate * _Nullable MACEMetadataPredicateFromString(NSString *string) {
    if (string.length == 0) { return nil; }
    @try {
        return [NSPredicate predicateFromMetadataQueryString:string];
    } @catch (NSException *exception) {
        return nil;
    }
}

BOOL MACEMetadataQueryStart(NSMetadataQuery *query, NSPredicate *predicate) {
    @try {
        query.predicate = predicate;
        return [query startQuery];
    } @catch (NSException *exception) {
        return NO;
    }
}
