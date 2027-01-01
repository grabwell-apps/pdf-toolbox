// Our own glue between Swift and jbig2enc; see gpdf_jbig2.h.
#include "gpdf_jbig2.h"
#include <stdlib.h>
#include <string.h>
#include <leptonica/allheaders.h>
#include "jbig2enc.h"

// Copies MSB-first packed rows into a 1 bpp Pix. Leptonica keeps pixels in 32-bit words whose first pixel is the
// word's top bit, so after a byte copy the words are swapped into the machine's order.
static PIX *make_pix(const uint8_t *bits, int width, int height, int bytesPerRow) {
  if (!bits || width <= 0 || height <= 0 || bytesPerRow < (width + 7) / 8) return NULL;
  PIX *pix = pixCreate(width, height, 1);
  if (!pix) return NULL;
  l_uint32 *data = pixGetData(pix);
  int wpl = pixGetWpl(pix);
  int rowBytes = (width + 7) / 8;
  for (int y = 0; y < height; y++) {
    uint8_t *row = (uint8_t *)(data + (size_t)y * wpl);
    memcpy(row, bits + (size_t)y * bytesPerRow, rowBytes);
    // Clear the padding bits past the last pixel so they never encode as black.
    if (width % 8) row[rowBytes - 1] &= (uint8_t)(0xFF << (8 - width % 8));
  }
  pixEndianByteSwap(pix);
  return pix;
}

extern "C" uint8_t *gpdf_jbig2_generic(const uint8_t *bits, int width, int height, int bytesPerRow,
                                       int xres, int yres, int *length) {
  *length = 0;
  PIX *pix = make_pix(bits, width, height, bytesPerRow);
  if (!pix) return NULL;
  uint8_t *out = jbig2_encode_generic(pix, false, xres, yres, false, length);
  pixDestroy(&pix);
  return out;
}

extern "C" void *gpdf_jbig2_begin(float threshold, float weight, int xres, int yres) {
  return jbig2_init(threshold, weight, xres, yres, false, -1);
}

extern "C" void gpdf_jbig2_add(void *context, const uint8_t *bits, int width, int height, int bytesPerRow) {
  PIX *pix = make_pix(bits, width, height, bytesPerRow);
  if (!pix) pix = pixCreate(1, 1, 1);   // keeps page numbers in step; a blank page
  jbig2_add_page((struct jbig2ctx *)context, pix);
  pixDestroy(&pix);
}

extern "C" uint8_t *gpdf_jbig2_globals(void *context, int *length) {
  *length = 0;
  return jbig2_pages_complete((struct jbig2ctx *)context, length);
}

extern "C" uint8_t *gpdf_jbig2_page(void *context, int page, int *length) {
  *length = 0;
  return jbig2_produce_page((struct jbig2ctx *)context, page, -1, -1, length);
}

extern "C" void gpdf_jbig2_end(void *context) {
  if (context) jbig2_destroy((struct jbig2ctx *)context);
}

extern "C" void gpdf_jbig2_free(void *buffer) { free(buffer); }
