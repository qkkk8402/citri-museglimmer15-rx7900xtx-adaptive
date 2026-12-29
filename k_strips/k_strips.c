// Standalone Ruby C extension for lossless 16-row K-quant strip packing
// (Q4_K / Q5_K / Q6_K). Keeps all native K-strip code outside upstream Citri.
#include <ruby.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

enum {
    K_TYPE_Q4_K = 12,
    K_TYPE_Q5_K = 13,
    K_TYPE_Q6_K = 14
};

static inline uint32_t read_u32(const uint8_t *p) {
    uint32_t v;
    memcpy(&v, p, sizeof v);
    return v;
}

// General Q4_K / Q5_K / Q6_K as 16-row strips (exact same byte size as GGUF,
// 16-byte aligned per group of 256 columns, lossless layout transform).
// Group layout (16 rows x 256 cols):
//   Q4_K (576 words): qs[8*16*4], meta[16*4]
//   Q5_K (704 words): qs[8*16*4], qh[2*16*4], meta[16*4]
//   Q6_K (840 words): ql[8*16*4], qh[4*16*4], scales[16*4], d[8]
static int pack_k_strips(int type, const uint8_t *src, uint32_t *dst, int cols, int rows) {
    if (cols <= 0 || rows < 0 || cols % 256 || rows % 16) return -1;
    int groups = cols / 256;
    size_t block_bytes;
    size_t group_words;
    if (type == K_TYPE_Q4_K) { block_bytes = 144; group_words = 576; }
    else if (type == K_TYPE_Q5_K) { block_bytes = 176; group_words = 704; }
    else if (type == K_TYPE_Q6_K) { block_bytes = 210; group_words = 840; }
    else return -1;

    size_t row_bytes = (size_t)groups * block_bytes;
    size_t strip_words = (size_t)groups * group_words;
    #pragma omp parallel for num_threads(4) if(rows >= 32) schedule(static)
    for (int strip = 0; strip < rows / 16; strip++) {
        const uint8_t *in = src + (size_t)strip * 16 * row_bytes;
        uint32_t *out_strip = dst + (size_t)strip * strip_words;
        for (int g = 0; g < groups; g++) {
            uint32_t *gdst = out_strip + (size_t)g * group_words;
            if (type == K_TYPE_Q4_K || type == K_TYPE_Q5_K) {
                int five = (type == K_TYPE_Q5_K);
                uint32_t qs[512], qh[128], meta[64];
                for (int r = 0; r < 16; r++) {
                    const uint8_t *b = in + (size_t)r * row_bytes + (size_t)g * block_bytes;
                    const uint8_t *qsrc = b + (five ? 48 : 16);
                    for (int c = 0; c < 8; c += 2) for (int m = 0; m < 4; m++) {
                        uint64_t pair, low;
                        memcpy(&pair, qsrc + 16 * c + 8 * m, 8);
                        low = pair & 0x0f0f0f0f0f0f0f0full;
                        qs[64 * c + 4 * r + m] = (uint32_t)(low | (low >> 28));
                        low = (pair >> 4) & 0x0f0f0f0f0f0f0f0full;
                        qs[64 * (c + 1) + 4 * r + m] = (uint32_t)(low | (low >> 28));
                    }
                    if (five) {
                        for (int h = 0; h < 2; h++) for (int i = 0; i < 4; i++) {
                            int c = 4 * h + i;
                            uint32_t hw = 0;
                            for (int m = 0; m < 4; m++) {
                                hw |= ((read_u32(b + 16 + 8 * m) >> c) & 0x01010101u) << (2 * m);
                                hw |= ((read_u32(b + 16 + 8 * m + 4) >> c) & 0x01010101u) << (2 * m + 1);
                            }
                            qh[64 * h + 4 * r + i] = hw;
                        }
                    }
                    memcpy(meta + 4 * r, b, 16);
                }
                memcpy(gdst, qs, sizeof qs);
                if (five) {
                    memcpy(gdst + 512, qh, sizeof qh);
                    memcpy(gdst + 640, meta, sizeof meta);
                } else {
                    memcpy(gdst + 512, meta, sizeof meta);
                }
            } else {
                uint32_t ql[512], qh[256], scales[64], d[8] = {0};
                for (int r = 0; r < 16; r++) {
                    const uint8_t *b = in + (size_t)r * row_bytes + (size_t)g * block_bytes;
                    for (int c = 0; c < 8; c++) {
                        const uint8_t *ql_src = b + 64 * (c / 4) + 32 * (c % 2);
                        int ql_sh = 4 * ((c / 2) % 2);
                        for (int m = 0; m < 4; m++) {
                            uint32_t lo = (read_u32(ql_src + 8 * m) >> ql_sh) & 0x0f0f0f0fu;
                            uint32_t hi = (read_u32(ql_src + 8 * m + 4) >> ql_sh) & 0x0f0f0f0fu;
                            ql[64 * c + 4 * r + m] = lo | (hi << 4);
                        }
                        const uint8_t *qh_src = b + 128 + 32 * (c / 4);
                        int qh_sh = 2 * (c % 4);
                        uint32_t hlo = 0, hhi = 0;
                        for (int m = 0; m < 4; m++) {
                            hlo |= ((read_u32(qh_src + 8 * m) >> qh_sh) & 0x03030303u) << (2 * m);
                            hhi |= ((read_u32(qh_src + 8 * m + 4) >> qh_sh) & 0x03030303u) << (2 * m);
                        }
                        int pair = c / 2, slot = 2 * (c % 2);
                        qh[64 * pair + 4 * r + slot] = hlo;
                        qh[64 * pair + 4 * r + slot + 1] = hhi;
                    }
                    memcpy(scales + 4 * r, b + 192, 16);
                    uint16_t dh;
                    memcpy(&dh, b + 208, 2);
                    d[r / 2] |= (uint32_t)dh << (16 * (r % 2));
                }
                memcpy(gdst, ql, sizeof ql);
                memcpy(gdst + 512, qh, sizeof qh);
                memcpy(gdst + 768, scales, sizeof scales);
                memcpy(gdst + 832, d, sizeof d);
            }
        }
    }
    return 0;
}

static size_t block_size_for(int type) {
    if (type == K_TYPE_Q4_K) return 144;
    if (type == K_TYPE_Q5_K) return 176;
    if (type == K_TYPE_Q6_K) return 210;
    rb_raise(rb_eArgError, "unsupported k_strips type %d", type);
}

static VALUE rb_pack(VALUE self, VALUE format, VALUE input, VALUE output, VALUE cols, VALUE rows) {
    (void)self;
    int type = NUM2INT(format);
    int c = NUM2INT(cols), r = NUM2INT(rows);
    if (r < 0 || c <= 0 || c % 256 || r % 16)
        rb_raise(rb_eArgError, "invalid strip dimensions");
    size_t block = block_size_for(type);
    size_t groups = (size_t)c / 256;
    if (groups > SIZE_MAX / block || (size_t)r > SIZE_MAX / (groups * block))
        rb_raise(rb_eRangeError, "strip size overflow");
    size_t bytes = groups * block * (size_t)r;
    StringValue(input);
    StringValue(output);
    if ((size_t)RSTRING_LEN(input) < bytes || (size_t)RSTRING_LEN(output) < bytes)
        rb_raise(rb_eRangeError, "buffer smaller than strip bytes");
    rb_str_modify(output);
    int status = pack_k_strips(type, (const uint8_t *)RSTRING_PTR(input),
                               (uint32_t *)RSTRING_PTR(output), c, r);
    return INT2NUM(status);
}

void Init_k_strips(void) {
    VALUE citri = rb_path2class("Citri::Engine::MuseGlimmer15::RX7900XTX");
    VALUE mod = rb_define_module_under(citri, "KStripsNative");
    rb_define_singleton_method(mod, "pack", rb_pack, 5);
}
