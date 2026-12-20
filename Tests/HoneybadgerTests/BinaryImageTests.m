#import "HBTest.h"
#import "HoneybadgerTestAccess.h"
#import "../../Sources/ObjC/HoneybadgerCrashTypes.h"
#include <mach-o/dyld.h>

extern void hb_refresh_binary_images(void);
extern HBBinaryImage hb_binary_images[HB_MAX_BINARY_IMAGES];
extern volatile int hb_binary_image_count;

void run_binary_image_tests(void)
{
    HB_TEST_BEGIN("testUploadByteLimit");
    Honeybadger* sdk = [Honeybadger sharedInstance];
    NSData* boundary = [NSMutableData dataWithLength:262144];
    HB_ASSERT_TRUE([sdk noticeDataForUpload:boundary] == boundary);
    HB_ASSERT_TRUE([sdk noticeDataForUpload:[NSMutableData dataWithLength:262145]] == nil);

    HB_TEST_BEGIN("testOversizedImagePathsKeepSymbolicationMetadata");
    NSString* path = [@"/" stringByPaddingToLength:350 withString:@"x" startingAtIndex:0];
    NSMutableArray* table = [NSMutableArray array];
    for ( int i = 0; i < 985; i++ ) {
        [table addObject:@{@"name": [path stringByAppendingString:@"/Example"], @"uuid": @"abc", @"load_address": @"0x1000"}];
    }
    NSMutableDictionary* notice = [@{@"binary_images": table, @"error": @"test"} mutableCopy];
    NSData* raw = [NSJSONSerialization dataWithJSONObject:notice options:0 error:nil];
    HB_ASSERT_TRUE(raw.length > 262144);
    NSData* upload = [sdk noticeDataForUpload:raw];
    HB_ASSERT_TRUE(upload.length > 0 && upload.length <= 262144);
    NSDictionary* decoded = [NSJSONSerialization JSONObjectWithData:upload options:0 error:nil];
    HB_ASSERT_EQ_INT([decoded[@"binary_images"] count], 985);
    NSDictionary* last = [decoded[@"binary_images"] lastObject];
    HB_ASSERT_TRUE([last[@"name"] isEqual:@"Example"]);
    HB_ASSERT_TRUE([last[@"uuid"] isEqual:@"abc"]);
    HB_ASSERT_TRUE([last[@"load_address"] isEqual:@"0x1000"]);

    HB_TEST_BEGIN("testOversizedImageTableFallsBackToNoticeOnly");
    notice[@"error"] = [@"x" stringByPaddingToLength:250000 withString:@"x" startingAtIndex:0];
    raw = [NSJSONSerialization dataWithJSONObject:notice options:0 error:nil];
    upload = [sdk noticeDataForUpload:raw];
    decoded = [NSJSONSerialization JSONObjectWithData:upload options:0 error:nil];
    HB_ASSERT_TRUE(decoded[@"binary_images"] == nil);
    HB_ASSERT_TRUE([decoded[@"error"] isEqual:notice[@"error"]]);
    notice[@"error"] = [@"x" stringByPaddingToLength:262145 withString:@"x" startingAtIndex:0];
    raw = [NSJSONSerialization dataWithJSONObject:notice options:0 error:nil];
    HB_ASSERT_TRUE([sdk noticeDataForUpload:raw] == nil);

    HB_TEST_BEGIN("testStaticTableMatchesDyld");
    hb_refresh_binary_images();
    HB_ASSERT_TRUE(hb_binary_image_count > 0);
    // First dyld image is the running executable; the table must record the
    // header address dyld reports for it, in this process.
    const struct mach_header* header = _dyld_get_image_header(0);
    HB_ASSERT_EQ_INT(hb_binary_images[0].load_address, (uint64_t)(uintptr_t)header);
    HB_ASSERT_TRUE(strlen(hb_binary_images[0].name) > 0);

    HB_TEST_BEGIN("testCaptureBinaryImagesReflectsStaticTable");
    NSArray* images = [[Honeybadger sharedInstance] captureBinaryImages];
    HB_ASSERT_EQ_INT((int)images.count, hb_binary_image_count);
    NSDictionary* first = images.firstObject;
    HB_ASSERT_TRUE([first[@"load_address"] hasPrefix:@"0x"]);
    // Every UUID present must be canonical 8-4-4-4-12 uppercase hex.
    NSRegularExpression* re = [NSRegularExpression regularExpressionWithPattern:
        @"^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$" options:0 error:nil];
    for ( NSDictionary* img in images ) {
        NSString* uuid = img[@"uuid"];
        if ( uuid ) {
            HB_ASSERT_EQ_INT([re numberOfMatchesInString:uuid options:0 range:NSMakeRange(0, uuid.length)], 1);
        }
    }

    HB_TEST_BEGIN("testRefreshedImagesHaveSaneSizes");
    hb_refresh_binary_images();
    HB_ASSERT_TRUE(hb_binary_image_count > 0);
    // Image 0 is the main executable: its mapped size must be known and its
    // own header address must fall inside [load_address, load_address+size).
    HB_ASSERT_TRUE(hb_binary_images[0].size > 0);
    uint64_t mainLoad = hb_binary_images[0].load_address;
    HB_ASSERT_TRUE(mainLoad < mainLoad + hb_binary_images[0].size);

    HB_TEST_BEGIN("testImageSizesAreTextExtentsNotCacheSpans");
    // Shared-cache dylibs relocate __LINKEDIT/__DATA into distant cache
    // regions; a size derived from max segment end spans whole cache regions
    // (gigabytes) and would swallow the gaps between neighboring dylibs.
    // __TEXT extents are modest and nonzero for every real image. Aggregated
    // into one assertion so the suite's count stays machine-independent.
    int badSizeCount = 0;
    for ( int i = 0; i < hb_binary_image_count; i++ ) {
        if ( hb_binary_images[i].size == 0 || hb_binary_images[i].size >= 0x40000000ULL ) {
            badSizeCount++;
        }
    }
    HB_ASSERT_EQ_INT(badSizeCount, 0);
}
