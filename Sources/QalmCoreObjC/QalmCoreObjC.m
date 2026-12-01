#import "QalmCoreObjC.h"

NSPredicate * _Nullable QalmMetadataPredicateFromString(NSString *string) {
    if (string.length == 0) { return nil; }
    @try {
        return [NSPredicate predicateFromMetadataQueryString:string];
    } @catch (NSException *exception) {
        return nil;
    }
}

BOOL QalmMetadataQueryStart(NSMetadataQuery *query, NSPredicate *predicate) {
    @try {
        query.predicate = predicate;
        return [query startQuery];
    } @catch (NSException *exception) {
        return NO;
    }
}
