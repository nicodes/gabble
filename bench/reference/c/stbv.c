/* stb_vorbis in its own translation unit: its internal names clash with dr_libs and minimp3. */
#define STB_VORBIS_NO_PUSHDATA_API
#include "stb_vorbis.c"

int stbv_decode(const unsigned char *bytes, int size, int *channels, int *rate, short **pcm) {
    return stb_vorbis_decode_memory(bytes, size, channels, rate, pcm);
}
