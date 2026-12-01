#import "AvionicsCoreObjC.h"

NSPredicate * _Nullable AvionicsMetadataPredicateFromString(NSString *string) {
    if (string.length == 0) { return nil; }
    @try {
        return [NSPredicate predicateFromMetadataQueryString:string];
    } @catch (NSException *exception) {
        return nil;
    }
}

BOOL AvionicsMetadataQueryStart(NSMetadataQuery *query, NSPredicate *predicate) {
    @try {
        query.predicate = predicate;
        return [query startQuery];
    } @catch (NSException *exception) {
        return NO;
    }
}
