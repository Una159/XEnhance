#import <Foundation/Foundation.h>

@interface NFBMediaCandidate : NSObject
@property (nonatomic, strong) NSURL* url;
@property (nonatomic, strong) NSURL* audioURL;
@property (nonatomic) long long pixels;
@property (nonatomic) long long bandwidth;
@property (nonatomic) BOOL directMP4;
@end

NFBMediaCandidate* NFBMP4Candidate(NSURL* url);
NSArray<NFBMediaCandidate*>* NFBHLSCandidates(NSString* playlist, NSURL* baseURL);
NFBMediaCandidate* NFBBestMediaCandidate(NSArray<NFBMediaCandidate*>* candidates);
NSString* NFBMediaCopyArguments(NFBMediaCandidate* candidate);
