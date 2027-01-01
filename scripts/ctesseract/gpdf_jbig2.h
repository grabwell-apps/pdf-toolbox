// Our own small C interface to jbig2enc (Apache-2.0), so Swift can call it without C++ or Leptonica types.
// Bitmaps are 1 bit per pixel, rows packed most-significant bit first, 1 = black (as JBIG2 in PDF expects).
// Every returned buffer is malloc'ed: free it with gpdf_jbig2_free.
#ifndef GPDF_JBIG2_H
#define GPDF_JBIG2_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// One page as a lossless generic region (embedded stream, no file header): the /JBIG2Decode stream data.
uint8_t *gpdf_jbig2_generic(const uint8_t *bits, int width, int height, int bytesPerRow,
                            int xres, int yres, int *length);

// Several pages sharing one symbol dictionary (smaller, but look-alike characters may be merged).
// Add every page, then call gpdf_jbig2_globals once (the /JBIG2Globals stream), then gpdf_jbig2_page in order.
void *gpdf_jbig2_begin(float threshold, float weight, int xres, int yres);
void gpdf_jbig2_add(void *context, const uint8_t *bits, int width, int height, int bytesPerRow);
uint8_t *gpdf_jbig2_globals(void *context, int *length);
uint8_t *gpdf_jbig2_page(void *context, int page, int *length);
void gpdf_jbig2_end(void *context);

void gpdf_jbig2_free(void *buffer);

#ifdef __cplusplus
}
#endif
#endif
